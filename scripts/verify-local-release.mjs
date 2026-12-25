#!/usr/bin/env node
// Local release verification: runs portable source gates (G1–G7) first, then
// verifies that the migrated sandbox, recorded test logs, Windows NTFS evidence
// and installed Preview bundle agree with the exact current Git tree.
import { createHash } from "node:crypto";
import { execFileSync } from "node:child_process";
import { existsSync, readFileSync, readdirSync, statSync } from "node:fs";
import { join, resolve } from "node:path";
import { fileURLToPath } from "node:url";

import { runSourceGates } from "./verify-endgame.mjs";

process.chdir(fileURLToPath(new URL("../", import.meta.url)));
const installed = "/Applications/Coursive Preview.app/Contents";
const sandbox = resolve("../PreviewSandbox");
const evidence = join(sandbox, "checks");
const read = file => readFileSync(file, "utf8");
const json = file => JSON.parse(read(file));
const digest = file => createHash("sha256").update(readFileSync(file)).digest("hex");
const git = (...args) => execFileSync("git", args, { encoding: "utf8" }).trim();
const tree = git("write-tree");

const failures = [...runSourceGates()];
let errors;
function check(test, message) {
  if (!test) errors.push(message);
}
function gate(name, verify) {
  errors = [];
  try { verify(); } catch (e) { errors.push(e.message); }
  if (!errors.length) return console.log(name + " PASS");
  failures.push(name);
  for (const message of errors) console.error(name + " FAIL " + message);
}
function record(name) {
  const r = json(join(evidence, name + ".json"));
  check(r.tree === tree, name + " evidence missing or stale for " + tree);
  return r;
}
function runLog(r, key, patterns) {
  const result = r.runs?.[key];
  if (!result || result.exit !== 0 || !/^[\w.-]+\.log$/.test(result.log)) {
    check(false, key + " missing or failed");
    return "";
  }
  const file = join(evidence, result.log);
  const output = read(file);
  check(result.sha256 === digest(file), key + " changed log");
  for (const pattern of patterns) check(pattern.test(output), key + " missing " + pattern);
  check(!/^FAIL(?:\s|$)|^--- FAIL:|Unhandled Exception|activity flush failed/m.test(output), key + " runtime failure");
  return output;
}

gate("G1-LOCAL", () => {
  const r = record("endgame-preview");
  const root = join(sandbox, "library");
  const ledger = join(root, "migration/ledger.json");
  const c = json(ledger).counts;
  const closure = json(join(evidence, "api-check.json"));
  check(closure.issues?.length === 0 && closure.count?.board === 1066 && closure.count?.chat === 47 && c.snapshotAnchors === 17,
    "live library API closure");
  check(c.links === 1385 && c.anchors === 120 && c.canvases === 1066, "ledger closure counts");
  check(Array.isArray(r.migrations) && r.migrations.length === 2 &&
    new Set(r.migrations.map(m => m.run)).size === 2 && r.migrations.every(m =>
      m.sha256 === digest(ledger) && m.broken === 0 && m.exit === 0), "two independent verified migrations");
  const directories = dir => readdirSync(dir).filter(x => statSync(join(dir, x)).isDirectory());
  const spaces = directories(join(root, "spaces"));
  check(spaces.length === 50, "expected 50 spaces, got " + spaces.length);
  let boards = 0;
  const { libraryId } = json(join(root, "library-format.json"));
  function verifyKey(key, kind, id) {
    const input = JSON.stringify([libraryId, kind, id]).replace(/[<>&\u2028\u2029]/g,
      ch => "\\u" + ch.charCodeAt(0).toString(16).padStart(4, "0"));
    const suffix = createHash("sha256").update(input).digest("hex").slice(0, 12);
    check(typeof id === "string" && id.length && key.endsWith("-" + suffix), kind + " identity hash mismatch");
    const k = key.normalize("NFC");
    const title = k.slice(0, -13);
    check([...title].length <= 32 && Buffer.byteLength(title) <= 72 &&
      !/^(?:aux|prn|con|nul|com[1-9¹²³]|lpt[1-9¹²³]) *(?:\.|$)/i.test(title) && !/\s{2}/u.test(title), "unsafe title");
    check(/^[^<>:"/\\|?*\p{Cc}]+-[a-f0-9]{12}$/u.test(k) && !/[ .]-[a-f0-9]{12}$/.test(k), "unsafe directory " + key);
  }
  for (const key of spaces) {
    const rec = json(join(root, "spaces", key, "space.json"));
    verifyKey(key, "space-key", rec.spaceId);
    check(rec.spaceKey.normalize("NFC") === key.normalize("NFC"), "space key mismatch");
    for (const file of rec.materials ?? []) {
      check(/^materials\//.test(file.path) && !/\/[0-9a-f]{64}\//.test(file.path) &&
        /^[a-f0-9]{64}$/.test(file.sha256), "unreadable path or invalid file digest");
    }
    const dir = join(root, "spaces", key, "canvases");
    if (existsSync(dir)) for (const child of directories(dir)) {
      const board = json(join(dir, child, "canvas.json"));
      verifyKey(child, "canvas", board.canvasId);
      check(board.spaceId === rec.spaceId && board.canvasKey.normalize("NFC") === child.normalize("NFC"),
        "canvas owner or key mismatch");
      boards++;
    }
  }
  check(boards === c.canvases, "canvas directory closure");
});

gate("G2-LOCAL", () => {
  for (const name of ["offline-index.json", "offline-index.json.sig"]) {
    check(digest("scripts/preview/" + name) === digest(join(installed, "Resources", name)), "catalog mismatch " + name);
  }
  runLog(record("endgame-tests"), "invariants", [/--- PASS: TestOfflinePreviewSignature /]);
  runLog(record("endgame-tests"), "flutter", [/offline catalog/, /single error prefix/]);
});

gate("G3-LOCAL", () => {
  runLog(record("endgame-tests"), "flutter", [/activity offline A to B to A/, /activity switch retries/, /failed autosave blocks switching/]);
  runLog(record("endgame-preview"), "switch", [/gallery=3 errors=0/, /media disposed/, /ACK ready=true/, /PASS switched/, /lsof MP4 [1-9]\d* -> 0/]);
});

gate("G5-LOCAL", () => {
  runLog(record("endgame-tests"), "flutter", [/ink arbitration/, /canvas edit transaction/]);
});

gate("G6-LOCAL", () => {
  runLog(record("endgame-tests"), "flutter", [/three chat hosts/]);
});

gate("G7-LOCAL", () => {
  runLog(record("endgame-tests"), "pdf", [/vector ink/, /Unicode extraction/, /All tests passed!/]);
});

gate("G8", () => {
  const w = record("windows-tianxuan-qa");
  check(w.host === "tianxuan" && w.platform === "windows" && w.volume === "NTFS" &&
    /^D:\\coursive-v5-win-qa(?:\\|$)/i.test(w.root), "Windows sandbox identity");
  for (const pkg of ["vault", "spaces", "upgrade", "datasync"]) {
    const output = runLog(w, pkg, [/^PASS\s*$/m]);
    if (pkg === "vault") check(/--- PASS: TestNamespaceSealsAndEnforcesLimits/.test(output), "Windows private files");
    if (pkg === "spaces") check(/--- PASS: TestDirectoryKeyPortable/.test(output), "Windows readable titles");
    if (pkg === "datasync") check(/--- PASS: TestSyncSlowTransferConcurrentWrites/.test(output), "Windows slow sync");
    if (pkg === "upgrade") check(/--- PASS: TestUpgradeDeterministic/.test(output), "Windows deterministic upgrade");
  }
  const run = runLog(w, "switch", [/--- PASS: TestNTFSSwitch /, /agent host ready/, /both open handles deny deletion/, /epoch=2 rename=.*delete=.*handles=0/, /agent ready/, /mp4 open/, /pdf open/, /quiescing.*releaseForLibrarySwitch.*switched.*rename.*delete/s]);
  check(Number(run.match(/isolated loopback port=(\d+)/)?.[1]) >= 49152 &&
    [...run.matchAll(/agent host ready.*port=(\d+)/g)].filter(m => Number(m[1]) >= 49152).length >= 2, "missing high loopback ports");
  check(!run.includes("ERROR_SHARING_VIOLATION") && w.leaks === 0 && w.cacheClean === true, "Windows handles or cache leaked");
});

gate("G9", () => {
  check(!git("diff", "--name-only") && !git("ls-files", "--others", "--exclude-standard"), "unstaged source not covered by tree " + tree);
  const r = record("endgame-tests");
  const go = runLog(r, "go", [/^ok\s+.*\/library\b/m, /^ok\s+.*\/server\b/m]);
  check(r.race === true && !go.includes("DATA RACE"), "race detection");
  check(!go.includes("--- SKIP:"), "Go integration coverage incomplete, supply native PDF, Poppler and WebKit fixtures");
  const node = runLog(r, "node", [/pass [1-9]/, /fail 0/]);
  check(Number(node.match(/pass (\d+)/)?.[1]) >= 305, "agent test count");
  runLog(r, "analyze", [/No issues found/]);
  const flutter = runLog(r, "flutter", [/All tests passed!/]);
  check(Number(flutter.match(/\+(\d+): All tests passed!/)?.[1]) >= 941, "Flutter test count");
  const checks = runLog(r, "invariants", [/^PASS\s*$/m]);
  for (const test of ["ReindexMutationSequence", "SyncSlowTransferConcurrentWrites", "UpgradeDeterministic", "UpgradeCrashMatrix",
    "WebKitHost", "StudyPopplerRealPDF", "NotebookPagedPDFImportSaveAndReopen",
    "PagedCanvasRetainsTextAndAnchorsWithoutOriginal", "DrawerReadsWorksheetAndPreservesLaterWork",
    "JournalRecoveryWithoutDB", "PublicToolSnapshot", "SchemaParity", "UpgradeRemoteV5LocalV4", "ConcurrentUpgradePublish"]) {
    check(checks.includes("--- PASS: Test" + test + " ("), "missing invariant " + test);
  }
  runLog(r, "vet", [/go vet/]);
  runLog(r, "syntax", [/check/]);
  const preview = record("endgame-preview");
  runLog(preview, "smoke", [/offline catalog signed cards 3/, /handout/, /socratic/, /round-trip cards=/,
    /scene\.png bytes=[1-9]/, /scene\.pdf bytes=[1-9]/, /Notes\.md bytes=[1-9]/, /failures 0/,
    /Installed native UI/, /both isolated ports released/]);
  const manifest = json(join(installed, "Resources/build-manifest.json"));
  check(manifest.commit === git("rev-parse", "HEAD"), "installed build must match HEAD");
  for (const key of ["Info.plist", "MacOS/preview-service", "MacOS/coursive-daemon", "Frameworks/App.framework/Versions/A/App",
    "Resources/agent/src/host.mjs", "Resources/offline-index.json", "Resources/offline-index.json.sig"]) {
    check(manifest.sha256[key] === digest(join(installed, key)), "build checksum mismatch " + key);
  }
  execFileSync("codesign", ["--verify", "--deep", "--strict", resolve(installed, "..")]);
  check(manifest.folderVersion === 5 && git("rev-parse", manifest.commit + "^{tree}") === tree,
    "installed Preview is not this tree");
});

if (failures.length) {
  console.error("verify-local-release failed: " + failures.join(", "));
  process.exit(1);
}
console.log("verify-local-release OK G1–G9 " + tree);
