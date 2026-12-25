#!/usr/bin/env node
// Portable repository source-code architecture and contract gates (G1–G7).
// Machine-bound Preview, sandbox and Windows hardware evidence lives in
// scripts/verify-local-release.mjs.
import { existsSync, readFileSync, readdirSync } from "node:fs";
import { join, resolve } from "node:path";
import { fileURLToPath, pathToFileURL } from "node:url";

const repoRoot = fileURLToPath(new URL("../", import.meta.url));
const read = file => readFileSync(file, "utf8");
const json = file => JSON.parse(read(file));
const files = (dir, extension) => readdirSync(dir, { recursive: true })
  .filter(name => name.endsWith(extension)).map(name => join(dir, name));
const lines = path => read(path).split(/\r?\n/).length - Number(read(path).endsWith("\n"));
const canvas = "app/lib/features/study_canvas";
const chat = "app/lib/features/chat";

export function runSourceGates() {
  process.chdir(repoRoot);
  const failures = [];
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
  function requireClasses(paths, names) {
    const source = paths.map(read).join("\n").replace(/\/\*[\s\S]*?\*\/|\/\/[^\n]*/g, "");
    for (const name of names) check(new RegExp("\\bclass\\s+" + name + "\\b").test(source), "missing " + name);
    return source;
  }

  gate("G1", () => {
    const storage = files("daemon/internal/spaces", ".go").filter(p => !p.endsWith("_test.go")).map(read).join("\n");
    check(/norm\.NFC/.test(storage) && /DirectoryKey\(/.test(storage), "missing deterministic readable keys");
    check(read("docs/specs/0049-native-spaces.md").includes("12"), "storage spec lacks key contract");
    check(read("daemon/internal/datasync/scope.go").includes("DirectoryKey"), "sync directory grammar");
    const approval = read("daemon/internal/datasync/bootstrap.go");
    check(/func digestOK\([^}]+sha256\.Size\s*\*\s*2[^]*?hex\.DecodeString/.test(approval), "missing full SHA-256 validation");
  });

  gate("G2", () => {
    const index = json("scripts/preview/offline-index.json");
    check(index.schemaVersion === 1 && index.plugins?.length > 0, "missing offline catalog");
    check(!read("daemon/internal/sources/market.go").includes("无法读取插件目录："), "duplicate localized prefix");
  });

  gate("G3", () => {
    const tracker = read("app/lib/core/activity_tracker.dart");
    check(/\.leases\.register\(/.test(tracker) && /final Api\?? _api;/.test(tracker) &&
      /generation\s*==\s*app\.session\.key/.test(tracker) &&
      /Future<void>\?\s+_flushing/.test(tracker), "activity needs lease, fixed API and awaitable flush");
  });

  gate("G4", () => {
    const chain = ["vault", "spaces", "canvas", "courses", "export", "library"];
    for (const [rank, pkg] of chain.entries()) {
      if (!existsSync("daemon/internal/" + pkg)) { check(false, "missing " + pkg); continue; }
      const paths = files("daemon/internal/" + pkg, ".go").filter(p => !p.endsWith("_test.go"));
      check(paths.length > 0, "empty " + pkg);
      if (pkg === "library") {
        const total = paths.reduce((n, p) => n + lines(p), 0);
        check(paths.length <= 10 && total <= 2000, "library " + paths.length + " files / " + total + " lines, limits 10 / 2000");
      }
      for (const file of paths) for (const m of read(file).matchAll(/["`]github\.com\/walkerkiller\/coursive\/daemon\/internal\/(\w+)(?:\/[^"`]*)?["`]/g)) {
        check(chain.indexOf(m[1]) <= rank, file + " upward dependency " + m[1]);
      }
    }
  });

  gate("G5", () => {
    const dart = files(canvas, ".dart");
    let states = 0, parts = 0;
    for (const path of dart) {
      const s = read(path);
      parts += [...s.matchAll(/^\s*part\s+(?:of\b|["'])/gm)].length;
      const state = s.match(/\bclass\s+StudyCanvasState\b([^{]*)\{/);
      const count = lines(path);
      check(count <= (state ? 450 : 950), path + " has " + count + " lines");
      if (!state) continue;
      states++;
      const body = s.slice(state.index);
      check(!/^  (?:late\s+)?(?:final|var|static|[\w?<>]+)\s+(?:[\w?,<>]+\s+)?[a-zA-Z]\w*\s*(?:=[^>]|;)/m.test(body.split("\n}")[0].replace(/^  .*\bget\b.*$/gm, "")),
        "StudyCanvasState must not expose mutable controller state");
      const mixins = state[1].split(/\bwith\b/)[1]?.split(/\bimplements\b/)[0]?.split(",") ?? [];
      check(mixins.length <= 2, "StudyCanvasState mixins " + mixins.length);
    }
    check(states === 1 && parts === 0, "StudyCanvasState count " + states + ", part declarations " + parts);
    requireClasses(dart, ["DocumentModel", "DocumentRepository", "ViewportController", "SceneRenderer",
      "EditingController", "InkInputController", "MaterialReaderController", "DrawerController",
      "MediaController", "CanvasChrome", "ImportExportService"]);
  });

  gate("G6", () => {
    const source = requireClasses(files(chat, ".dart"), ["ChatSessionAdapter", "SharedChatSurface",
      "ChatMessageView", "ChatCitations", "ChatToolCard", "ChatApprovalCard", "ChatTurnActions", "SharedChatComposer"]);
    check(!/(?:required\s+this\.message\b|Widget\s+Function\([^)]*ChatRow\b|WidgetBuilder\s+message\b)/.test(source),
      "whole-message builder is forbidden");
    for (const path of ["assistant/assistant_panel.dart", "study_canvas/study_drawer_view.dart", "study_canvas/study_conversation_card.dart"]) {
      check(read("app/lib/features/" + path).includes("SharedChatSurface"), path + " missing shared surface");
    }
    const surface = read(chat + "/shared_chat_surface.dart");
    check(/session\.project\(i\)/.test(surface) && /ChatMessageView\(/.test(surface) &&
      !/Widget\??\s+Function|WidgetBuilder|IndexedWidgetBuilder/.test(surface), "chat projection bypass");
    check(read("app/lib/features/player/player_page.dart").includes("AssistantPlacement.embedded"), "player host");
  });

  gate("G7", () => {
    const source = files("app/lib/features/export", ".dart").map(read).join("\n");
    check(/ToUnicode/.test(source) && /PdfTextRenderingMode\.invisible|PdfTtfFont/.test(source), "missing Unicode text layer");
    const test = read("app/test/clean_exports_test.dart");
    check(/PDFDocument/.test(test) && /pdftotext/.test(test) && /contains\(sent\)/.test(test), "missing real extractor assertions");
  });

  return failures;
}

const isMain = process.argv[1] && pathToFileURL(resolve(process.argv[1])).href === import.meta.url;
if (isMain) {
  const failures = runSourceGates();
  if (failures.length) {
    console.error("verify-endgame failed: " + failures.join(", "));
    process.exit(1);
  }
  console.log("verify-endgame OK G1–G7");
}
