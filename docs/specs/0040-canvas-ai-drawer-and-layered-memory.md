# Canvas assistant drawer and layered memory

Artifact-Version: 1
Spec-Revision: 5
Status: Approved
Approved-By: deployment owner, 2026-12-05

## Intent

A learner can ask about a selection without moving the paper or leaving a chat widget among their notes. The assistant can explore the open canvas and its materials, find evidence on demand and remember an explicit learning outcome. Local canvas files, course folders, sync ownership, classic video navigation and scheduled-task approval retain their existing contracts.

## Contract

### Drawer and durable canvas content

Each canvas opens with a capsule at the upper right. Opening it or asking from a card, a lasso, a PDF or a Markdown selection (including focused readers) slides a right-aligned drawer over the existing canvas. Its initial width is 360–420 logical pixels. At widths above 420 the learner can resize it from 340 up to 680 logical pixels, capped at 65% of available width with a 360-pixel upper-limit floor. Narrower windows use the full width. The device preference `drawerWidth` stores the chosen width. Reflow preserves the visible question anchor. A retry replaces the original turn and reuses its saved attachment receipts. Opening, pinning and closing keep the underlying viewport size, world transform and saved device viewport identical. An unpinned drawer dismisses on a blank-paper tap. A pinned drawer leaves uncovered paper interactive for handwriting and reading.

Each pending focus is a removable chip above the composer. The scope line names the live focus count and map. Typing @ searches visible cards and associated materials. The composer follows the active reader page or selection and lets the learner dismiss this focus until they move. Selecting an original attaches its relative identity. Reading its contents requires a bounded tool call. Sending freezes that turn’s chips on its user bubble and clears the composer’s chips after the turn is admitted. A rejected send preserves the draft. New selections can be attached while an earlier response streams. A selected crop stays in memory until the learner checks its image attachment and sends. Removing the crop or closing the drawer before sending performs no upload. Unsent text is saved to the originating session after a short debounce and when leaving the canvas. Reopening the same canvas restores its own conversation. A different canvas cannot resume it by guessing its session ID.

Saved passageAside cards retain their source anchors, text and transcript. Their read-only view offers continuation in this canvas’s drawer. Opening or continuing a historical card does not mutate its saved content. Ordinary questions create zero canvas objects.

A verified citation uses the existing source resolver to focus the source card, select the PDF page or seek the recording. A missing or stale target reports the problem without jumping to an unrelated item. A saved file citation is verified over its complete UTF-16 range and fingerprint before displaying a preview of up to 3,000 units. A newly pasted or already-pasted card is revealed in the unobstructed canvas area. An explicit paste creates one plain Markdown card at the source or beside the current view and shows a thin dashed link to the source card or recorded region. The body contains the accepted answer. It carries no model picker or chat controls. The host records a language-independent delivery intent for an explicitly requested handout or set of cards. Length and section headings alone leave the answer eligible for a single note. Explicit deliverables go through [reviewed proposals](0038-local-canvas-files.md). Accepting writes one batch; undo operates on that batch. Retried actions preserve card and event identity.

### Per-turn context

The application sends a typed canvas identity, session and turn IDs, a viewport in world coordinates and the manual and ambient focus for that turn. The following JSON Schema defines the context envelope; the existing source anchor carries UTF-16 text offsets, numbered PDF pages, relative image regions or millisecond recording times as applicable. Region images are bounded crops from the canvas at the selected resolution. A file chip supplies a path relative to its authorized materials directory.

```json
{
  "type": "object", "additionalProperties": false,
  "required": ["canvas_id", "session_id", "turn_id", "viewport", "chips"],
  "properties": {
    "canvas_id": {"type":"string","pattern":"^(lec|nb):.+"},
    "session_id": {"type":"string","minLength":1},
    "turn_id": {"type":"string","minLength":1},
    "viewport": {"type":"array","minItems":4,"maxItems":4,"items":{"type":"number"}},
    "ambient_focus": {"type":"object"}, "allow_visuals":{"type":"boolean","default":true}, "auto_apply":{"type":"boolean","default":false},
    "chips": {"type":"array","maxItems":16,"items":{"type":"object","additionalProperties":false,"required":["id","kind","label"],"properties":{
      "id":{"type":"string","minLength":1},"kind":{"enum":["card","passage","region","file","lesson","courseware"]},"label":{"type":"string"},
      "object_id":{"type":"string"},"path":{"type":"string"},"quote":{"type":"string"},"anchor":{"type":"object"},
      "attachment_id":{"type":"string"}
    }}}
  }
}
```

L1 contains bounded focus text, metadata, exact locations and explicitly attached visual evidence. The combined serialized focus, manifest and memory projection is limited to 24 KiB of UTF-8 JSON. Preserve short location metadata first and divide the remaining space across excerpts. The bound conversation can replay up to eight recent textual exchanges within 8 KiB, as historical dialogue rather than evidence. Removed chips, old pixels and the previous turn’s implicit selections do not enter the new request. L2 is the daemon manifest. L3 searches the authorized course’s SQLite FTS5 trigram index or the scoped materials directory and reads a selected passage through a bounded, fingerprinted evidence tool. Search hits and memory are leads. Only resolved evidence can issue a citation. Opening the drawer loads metadata. During a turn, a focused scan can trigger an original-page read before the first model response. Other original bodies are read through scoped tools on demand.

### Workspace tools

Focus ranks likely referents. The assistant may page through visible cards, their connections and ink bounds, search associated materials, and read a card or an original PDF or slide page on demand. Omitted card pages resolve to the saved current page. The daemon resolves every identifier under the bound canvas. The conversation retains compact source coordinates for follow-ups. Each turn verifies its evidence anew.

The drawer visual switch defaults to on. A sparse text layer or an explicit image request reads the clean original page, with a six-image budget per turn. Inspecting handwriting requires an explicit user request or attached crop. Turning vision off suppresses all pixel inputs including crops and dedicated vision inference. A blocked visual question offers a model selection or enable-and-retry action. A collapsible activity list reports tool progress.

Explicit requests to edit cards or create practice use [reversible local actions](../decisions/0106-reversible-local-assistant-actions.md). The learner can review a batch or enable automatic application. Each cited source comes from a verified read in the current turn. Creating an explicitly requested native quiz saves its checked questions. Placing its practice card follows the canvas batch setting. Undo keeps quizzes with attempts or remaining references. A receipt locates the result and undoes the batch, preserving later handwriting and practice attempts.

### Canonical manifest and session index

`GET /api/canvases/{id}/manifest` accepts finite world-space `x,y,w,h` together and optional `max_bytes` (1024–8192, default 6144). The byte limit includes the complete UTF-8 response. Rank visible-layer cards intersecting the viewport first, then by distance to its center with a stable ID tie-break. Include edges only when both endpoints survive. Preserve edge sides and bounded labels. Reserve room for relative original filenames as well as cards and edges; mark omitted results with `truncated`. The folder listing covers nested materials, excludes private or linked entries and reads no original bytes. Fetching the map does not record a visit or change the canvas. Invalid geometry or limits return 400; an unknown canvas returns 404.

```json
{
  "type":"object","additionalProperties":false,
  "required":["canvas_id","title","course_id","cards","edges","files","truncated"],
  "properties":{
    "canvas_id":{"type":"string"},"title":{"type":"string"},"course_id":{"type":"string"},
    "cards":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["id","title","type","group"],"properties":{"id":{"type":"string"},"title":{"type":"string"},"type":{"type":"string"},"group":{"type":"string"}}}},
    "edges":{"type":"array","items":{"type":"object","additionalProperties":false,"required":["from","to","label"],"properties":{"from":{"type":"string"},"to":{"type":"string"},"label":{"type":"string"},"from_edge":{"type":"string"},"to_edge":{"type":"string"}}}},
    "files":{"type":"array","items":{"type":"string"}},"truncated":{"type":"boolean"}
  }
}
```

`GET /api/canvases/{id}/sessions` returns `{"sessions":["session-id"]}` sorted by ID. The host binds a session with `PUT /api/canvases/{id}/sessions/{session}`. Record the validated canvas and its daemon-derived course in the existing agent/sessions-meta.json entry. Repeating the same binding succeeds. Binding an ID owned by another canvas or an existing general session returns 409. Both clients keep using the existing auth boundary; only the assistant host may bind. Under the existing datasync operation lock, re-read the latest index, preserve other entries and unknown fields, and atomically replace it. Missing canvas_id on older entries grants no canvas ownership. Standalone sessions stay outside course-folder sync.

A material tool reads `GET /api/canvases/{id}/folder/passage` with a relative path, UTF-16 offset and a limit of 1–3000 units. The response carries the exact text, range, continuation offset and fingerprint. Passage reads of parsed PDFs use the cache for the current original and parser configuration. A read never starts parsing or uploads a file.

### Memory layers and signals

| Layer | Durable owner | Read and write boundary |
|---|---|---|
| Conversation | Existing turn records and sessions-meta.json | Restore only sessions bound to this exact typed canvas ID. Chips and evidence belong to their originating turn. |
| Card | Existing study-memory.json | Card mastery, summary and questions retain their current scope. They guide study and cannot serve as citations. |
| Canvas and course | Agent memory/canvases/&lt;slug&gt;.md and memory/courses/&lt;id&gt;.md | Load the bound canvas and associated course within a byte budget. The canvas slug hashes the complete typed UTF-8 ID, including its prefix, into a safe filename. Course slugs retain the existing mapping. |
| Learner | Agent memory/profile.md and memory/preferences.md | Use the existing pinned-memory budget. Only independently authorized learner-memory edits write here. Canvas signals cannot write to this scope. |

The worker admits up to 16 outstanding events and eight entries per destination file per UTC day. A summary occupies at most 512 UTF-8 bytes. Only three interactive receipts may trigger asynchronous distillation: an accepted proposal, an explicitly pasted answer, or a learner-confirmed correction. Ordinary dialog and scheduled runs do not promote chat to durable canvas, course or learner memory. The user can disable signal learning. Signal learning defaults to off. Apply a bounded summary, cap work per event and queue, and discard pending data when disabled. A failed or budget-rejected write leaves the accepted action intact and reports the memory outcome separately. Keep a stable receipt with its derived entry to deduplicate replay after restart. Updates go through the existing sensitiveKind and base_hash checks, including retries after contention. A stale event cannot undo a newer explicit correction.

The app submits an interactive receipt to `POST /api/canvases/{id}/signals` and reads its outcome from `GET /api/canvases/{id}/signals/{receipt}`. The event envelope is an object with required strings `event_id`, `canvas_id`, `source_id`, `kind` (one of `proposal_accepted`, `answer_pasted`, `explicit_correction`) and `summary`. For answer_pasted and explicit_correction, session_id identifies a session bound to this canvas. answer_pasted also requires card_id for the text card matching the completed turn. Only explicit_correction accepts an optional scope, either canvas (default) or course (requires an associated course). proposal_accepted resolves the accepted non-scheduled batch without a session. Each saved entry has a readable provenance label and a receipt containing kind. Historical memory cannot issue citations. Resolve the receiving scope from the authenticated action and bound canvas. Reject event-shaped content supplied by a model, an ordinary question or a scheduler.

External MCP learning-memory reads use the authorized course, canvas and real card. Every result carries `is_evidence: false` and `provenance: "learning_memory"`. No evidence token is issued. Updates share the card patch and course/canvas memory stores with the built-in assistant. Each line of an external observation stored in course or canvas memory carries the `[外部助手]` label, including after a client-supplied line break. Enforce scope, field and byte bounds and the sensitive-data filter before persistence or auditing. Profile and preferences are outside external write authority. Undo restores the prior value only when the after-state still matches.

### Custom shortcuts

The learner can manage local shortcuts scoped to quotes, video, ink or all selections. The bubble shows the label. The assistant receives at most 2,000 characters of template text as user input. A shortcut selects a reply, a reviewed [widget proposal](0041-external-mcp-canvas-and-material-bridge.md#widget-proposals), or an append to one chosen editable text card. Appends preserve existing text and sources, include a local source link and anchor, and participate in undo. Image consent still applies. A quote or PDF also offers the built-in interactive demo shortcut.

Store shortcuts per canvas. Send `intent=custom` with `shortcut` containing `label` (up to 24 characters), `scope` (`quote`, `video`, `ink`, `all`), `promptTemplate`, `outputMode` (`reply`, `widget`, `collect`) and the target card ID in `target` for collection. The built-in demonstration sends `intent=widget`. If a target becomes unavailable or no source can be linked, keep the answer in chat. See [drawer request tests](../../agent/src/canvas-drawer.test.mjs) and [collection and undo](../../app/test/generative_cards_test.dart).

## Plan

Land the daemon projection, guarded session ownership and client access first. Add turn-scoped orchestration, cited retrieval and signal learning in the agent. Integrate the drawer with the split canvas controllers, focused readers and reviewed proposal transactions.

## Verification

Exercise byte-accurate multibyte truncation, viewport priority, edge closure, nested filenames, concurrent binds and sync-index preservation in isolated Go fixtures. Exercise two-canvas isolation, removed chips, no unsolicited file or image reads, verified citations, bounded signals, retries after restart and protected memory in Node. Drive the real Flutter send, pin, blank tap, writing, @ completion, citation, paste, proposal-accept, batch-undo and historical continuation paths. Compare actual canvas rectangles, camera and persisted viewport, including narrow screens. Run the repository gates, architecture check, analyzer, full Flutter suite, gofmt, go vet, race-enabled Go tests and Node checks on each delivery branch.

## Evidence

[Workspace tool regressions](../../agent/src/canvas-workspace.test.mjs) exercise scan reads, unplaced originals, visual consent and page-to-page follow-ups at the model protocol boundary. The [native worksheet integration](../../daemon/internal/server/drawer_workspace_test.go) renders a three-page diagram PDF with only its folios in the text layer and checks session isolation, verified quiz creation, undo and later learner work.

[Daemon wire and concurrent binding regression](../../daemon/internal/server/canvas_manifest_test.go) covers wire size, near cards, connected edges, filenames and session isolation.

[Turn and memory regressions](../../agent/src/canvas-drawer.test.mjs) exercise the provider boundary and persisted receipts. [Material passage regressions](../../daemon/internal/library/material_passage_test.go) cover UTF-16 boundaries and cache-only PDF reads.

[Drawer widget regressions](../../app/test/canvas_assistant_drawer_test.dart) cover the saved viewport, writing while pinned, per-turn file chips, reviewed batches, corrections, cited navigation and read-only continuation. [Drawer on a fixture canvas](../images/canvas-assistant-drawer.png).

[Card and shortcut regressions](../../app/test/generative_cards_test.dart) cover the [vector card, interactive cover and quote action](../images/canvas-widget-cards.png), the [shortcut editor](../images/canvas-shortcut-editor.png), retry and collection with undo.
