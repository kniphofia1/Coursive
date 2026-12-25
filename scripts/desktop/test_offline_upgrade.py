import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import offline_upgrade as upgrade


class RollbackTest(unittest.TestCase):
    def test_rollback_recreates_only_the_replaced_files(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp)
            old, new = base / "old", base / "new"
            for d in (old, new):
                d.mkdir()
                (d / "unchanged").write_text("common")
                (d / "changed").write_text(d.name)
                (d / d.name).write_text("only here")
                (d / "link").symlink_to(d.name)
            before = upgrade.inventory(old)
            after = upgrade.inventory(new)
            patch = base / "rollback.zip"
            upgrade.backup(old, before, after, patch)
            with upgrade.ZipFile(patch) as archive:
                self.assertNotIn("unchanged", archive.namelist())
            (new / "changed").write_text("other update")
            with self.assertRaises(RuntimeError):
                upgrade.restore(new, patch, base / "invalid")
            (new / "changed").write_text("new")
            upgrade.restore(new, patch, base / "restored")
            self.assertEqual(before, upgrade.inventory(base / "restored"))
            self.assertEqual(after, upgrade.inventory(new))

    def test_live_target_blocks_staging_and_a_restart_blocks_exchange(self):
        for launched_late in (False, True):
            with self.subTest(launched_late=launched_late), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                target, vault = root / "Coursive.app", root / "backups"
                target.mkdir()
                vault.mkdir()
                (target / "version").write_text("old")
                live = str(target / "Contents/MacOS/Coursive") + "\n"
                states = ["", live] if launched_late else [live]
                with patch.object(upgrade.subprocess, "check_output", side_effect=states), \
                        patch.object(upgrade, "verify"), \
                        patch.object(upgrade, "unpack", side_effect=self.stage) as unpack, \
                        patch.object(upgrade, "exchange") as swap:
                    with self.assertRaisesRegex(RuntimeError, "Quit Coursive"):
                        upgrade.update("install", target, vault, None, None)
                    self.assertEqual(unpack.called, launched_late)
                    swap.assert_not_called()
                self.assertEqual((target / "version").read_text(), "old")
                self.assertEqual(list(root.rglob("*.app")), [target])

    @staticmethod
    def stage(archive, sha, folder):
        app = folder / "Coursive.app"
        app.mkdir()
        (app / "version").write_text("new")
        return app

    def test_verification_failure_preserves_the_previous_bundle_if_reverse_swap_fails(self):
        for recovery_status in ("swap_error", "restarted", "restored"):
            with self.subTest(recovery_status=recovery_status), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                target, vault = root / "Coursive.app", root / "backups"
                target.mkdir()
                vault.mkdir()
                (target / "version").write_text("old")
                before = upgrade.inventory(target)
                exchanges = []

                def verify(path):
                    if path == target and (path / "version").read_text() == "new":
                        raise RuntimeError("bad installation")

                def swap(a, b):
                    exchanges.append(b)
                    if recovery_status == "swap_error" and len(exchanges) == 2:
                        raise OSError("reverse exchange failed")
                    # Test data only. Darwin's real atomic exchange has its own test.
                    saved = a.rename(root / "swap")
                    b.rename(a)
                    saved.rename(b)

                checks = ["", "", "Coursive" if recovery_status == "restarted" else ""]
                with patch.object(upgrade.subprocess, "check_output", side_effect=checks), \
                        patch.object(upgrade, "verify", side_effect=verify), \
                        patch.object(upgrade, "unpack", side_effect=self.stage), \
                        patch.object(upgrade, "exchange", side_effect=swap):
                    with self.assertRaises(RuntimeError) as error:
                        upgrade.update("install", target, vault, None, None)
                self.assertEqual(len(exchanges), 1 if recovery_status == "restarted" else 2)
                self.assertEqual(list(root.rglob("*.app")), [target])
                recovery = exchanges[0]
                if recovery_status != "restored":
                    self.assertIn(str(recovery), str(error.exception))
                    self.assertEqual(upgrade.inventory(recovery), before)
                    self.assertEqual((target / "version").read_text(), "new")
                    self.assertTrue((vault / "pending.zip").is_file())
                else:
                    self.assertIn("bad installation", str(error.exception))
                    self.assertEqual(upgrade.inventory(target), before)
                    self.assertFalse(recovery.parent.exists())

    @unittest.skipUnless(sys.platform == "darwin", "Darwin atomic swap")
    def test_atomic_exchange_does_not_leave_an_empty_path(self):
        with tempfile.TemporaryDirectory() as tmp:
            a, b = Path(tmp) / "a", Path(tmp) / "b"
            a.mkdir()
            b.mkdir()
            (a / "first").touch()
            (b / "second").touch()
            upgrade.exchange(a, b)
            self.assertTrue((a / "second").exists())
            self.assertTrue((b / "first").exists())


if __name__ == "__main__":
    unittest.main()
