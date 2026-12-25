#!/usr/bin/env python3
"""Preview, install or roll back one verified offline macOS build."""

import argparse
import ctypes
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import stat
import subprocess
import tempfile
from zipfile import ZIP_DEFLATED, ZipFile


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as stream:
        for block in iter(lambda: stream.read(1024 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def inventory(root):
    files = {}
    for path in root.rglob("*"):
        info = path.lstat()
        mode = stat.S_IMODE(info.st_mode)
        if path.is_symlink():
            value = ["link", os.readlink(path)]
        elif path.is_file():
            value = ["file", digest(path), mode]
        else:
            require(path.is_dir(), "Unexpected object in application")
            value = ["dir", mode]
        files[path.relative_to(root).as_posix()] = value
    return files


def backup(old, before, after, archive):
    # Preserve only replaced bytes. Shared files come from the verified build.
    with ZipFile(archive, "x", compression=ZIP_DEFLATED, compresslevel=2) as z:
        z.writestr("manifest.json", json.dumps({"old": before, "new": after}))
        for name, entry in before.items():
            if entry[0] == "file" and after.get(name) != entry:
                z.write(old / name, "files/" + name)
    with archive.open("rb") as f:
        os.fsync(f.fileno())


def restore(current, archive, output):
    with ZipFile(archive) as z:
        manifest = json.loads(z.read("manifest.json"))
        before, after = manifest["old"], manifest["new"]
        require(inventory(current) == after, "Installed files differ from this rollback set")
        output.mkdir()
        for name, entry in sorted(before.items()):
            path = output / name
            require(not Path(name).is_absolute() and ".." not in Path(name).parts
                    and os.path.commonpath([path.parent.resolve(), output.resolve()]) == str(output.resolve()),
                    "Unsafe rollback entry")
            if entry[0] == "dir":
                path.mkdir(mode=0o700)
            elif entry[0] == "link":
                os.symlink(entry[1], path)
            else:
                if after.get(name) == entry:
                    shutil.copyfile(current / name, path)
                else:
                    with z.open("files/" + name) as source, path.open("xb") as out:
                        shutil.copyfileobj(source, out)
                path.chmod(entry[2])
        for name, entry in before.items():
            if entry[0] == "dir":
                (output / name).chmod(entry[1])
        require(inventory(output) == before, "Reconstructed application failed hash verification")


def exchange(a, b):
    # Darwin RENAME_SWAP changes both names in one filesystem transaction.
    swap = ctypes.CDLL(None, use_errno=True).renamex_np
    swap.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    if swap(os.fsencode(a), os.fsencode(b), 2):
        err = ctypes.get_errno()
        raise OSError(err, os.strerror(err))


def verify(app):
    require(not app.is_symlink() and app.is_dir(), "Expected a local application bundle")
    contents = app / "Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    require(info["CFBundleIdentifier"] == "io.github.walkerkiller.coursive", "Wrong bundle ID")
    for item in ("MacOS/Coursive", "MacOS/coursive-daemon", "MacOS/coursive-study-pdf"):
        require(os.access(contents / item, os.X_OK), "Missing executable " + item)
    for item in ("Resources/agent/src/host.mjs", "Frameworks/App.framework/App"):
        require((contents / item).is_file(), "Missing component " + item)
    subprocess.run(["/usr/bin/codesign", "--verify", "--deep", "--strict", app], check=True)


def require_idle(target):
    names = subprocess.check_output(["/bin/ps", "-ax", "-o", "comm="], text=True)
    for name in names.splitlines():
        name = name.strip()
        require(not name.startswith(str(target) + "/") and
                Path(name).name not in ("Coursive", "coursive-daemon"),
                "Quit Coursive and wait for its jobs to finish first")


def unpack(archive, sha, folder):
    require(digest(archive) == sha, "Offline package checksum mismatch")
    subprocess.run(["/usr/bin/ditto", "-x", "-k", archive, folder], check=True)
    app = folder / "Coursive.app"
    verify(app)
    return app


def update(action, target, vault, archive, sha):
    verify(target)
    require_idle(target)
    # A failed reverse exchange leaves the only intact original in this directory.
    # TemporaryDirectory would remove it on exception or garbage collection.
    folder = Path(tempfile.mkdtemp(dir=target.parent, prefix=".coursive-stage-"))
    cleanup = True
    try:
        stage = folder / "Coursive.app"
        rollback = vault / "rollback.zip"
        pending = vault / "pending.zip"
        before = inventory(target)
        if pending.exists():
            with ZipFile(pending) as z:
                saved = json.loads(z.read("manifest.json"))
            if saved["new"] == before:
                pending.replace(rollback)
            else:
                require(saved["old"] == before, "Unresolved offline upgrade, preserve both archives")
                pending.unlink()
        if action == "rollback":
            restore(target, rollback, stage)
            verify(stage)
            after = inventory(stage)
        else:
            unpack(archive, sha, folder)
            after = inventory(stage)
            require(before != after, "This version is already installed")
            with tempfile.TemporaryDirectory(dir=vault) as scratch:
                new_backup = Path(scratch) / "pending.zip"
                backup(target, before, after, new_backup)
                new_backup.replace(pending)
            # Prove this backup works before the old bundle can be retired.
            check = folder / "previous.bundle"
            try:
                restore(stage, pending, check)
                verify(check)
            except BaseException:
                pending.unlink(missing_ok=True)
                raise
            shutil.rmtree(check)
        # After the swap the previous installation must not register as another app.
        stage = stage.rename(folder / "recovery.bundle")
        require(inventory(target) == before, "Application changed during staging")
        require_idle(target)
        cleanup = False
        try:
            exchange(target, stage)
        except OSError:
            # Darwin's atomic exchange leaves both names untouched on failure.
            cleanup = True
            raise
        try:
            verify(target)
            require(inventory(target) == after, "Post-install verification failed")
        except BaseException:
            try:
                require_idle(target)
                exchange(target, stage)
            except BaseException as failure:
                raise RuntimeError(
                    "Automatic recovery failed. Do not launch Coursive. "
                    f"Previous installation preserved at {stage}"
                ) from failure
            cleanup = True
            raise
        cleanup = True
        if action == "install":
            pending.replace(rollback)
            print("Verified rollback archive", rollback)
        else:
            print("Restored the previous verified application")
    finally:
        if cleanup:
            shutil.rmtree(folder)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("action", choices=["preview", "install", "rollback"])
    parser.add_argument("--sha256")
    args = parser.parse_args()
    archive = Path(__file__).resolve().with_name("Coursive.zip")
    if args.action == "preview":
        with tempfile.TemporaryDirectory() as folder:
            unpack(archive, args.sha256, Path(folder))
        print("Verified package. No application was installed or launched.")
        return
    vault = Path.home() / "Library/Application Support/Coursive Offline Rollback"
    vault.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (vault / "lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        update(args.action, Path("/Applications/Coursive.app"), vault, archive, args.sha256)


if __name__ == "__main__":
    main()
