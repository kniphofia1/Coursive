# External MCP canvas and material bridge

Artifact-Version: 1
Contract-Revision: 4
Status: Approved
Approved-By: deployment owner, 2026-12-06

## Intent

A learner can start with Coursive open and no active canvas, find a course, gather local evidence and review an external assistant’s proposed handout in the canvas. The desktop app remains the place where the learner accepts structural proposals and explicitly consents to cloud processing.

## Contract

### Discovery and evidence reads

The existing `canvas_map`, `source_slice`, `locate` and `propose` calls and the active-desk descriptor remain compatible. While the app runs, an app-level descriptor allows discovery before a canvas opens. The bridge uses literal HTTP loopback at `127.0.0.1` or `[::1]`, refuses redirects and issues a short-lived, revocable grant limited to the session, requested capabilities and authorized course or canvas. The stdio process receives only the discovery or session grant. The daemon owner token stays outside its environment, files, arguments and requests. Under the default policy, discovery only lists catalog metadata, submits requests for learner review and reads their status. Search snippets, passages and workspace bindings require a learner-authorized canvas and its current focus epoch. Binding the active view requires both a live authenticated discovery session and permission under the device policy. Restart, expiry and revocation invalidate old grants.

Under the default policy, after the learner approves an open or a create-and-open, the foreground focus acknowledgment binds that same session. Both the original canvas tools and the material tools can use the binding immediately. Successful workspace activity while the same view remains focused slides the idle deadline by 30 minutes. The learner can select **Trust this canvas for this session** at approval to use a 60-minute idle window. The absolute lifetime from issuance is two hours, or four hours for a trusted workspace. Workspace activity never extends the catalog grant. A successful write returns its committed result even when the lease lapses before renewal. Catalog discovery, status polling, foreground heartbeats and invalid requests do not extend the workspace lease. Switching away invalidates the view even if the learner later returns to the same canvas. The canvas menu lists active external sessions and lets the learner revoke a session immediately. A trusted lease grants no additional operation or consent.

### Device-local trust

The owner selects one policy in Settings. The daemon writes it atomically in the private runtime directory and reads it on startup. An installation-key HMAC authenticates the saved policy. Missing, unsigned, modified or unrecognized policies default to `ask`. Every external operation resolves its actual target before accessing data.

| Mode | Local authority |
| --- | --- |
| `ask` | Default. Access requires a foreground binding. The learner reviews writes or proposals before publication. |
| `canvas` | Background reads and staged edits may target the remembered canvas or canvases linked to its explicitly authorized course. |
| `full` | Pairing authorizes a session to create courses and lessons, copy selected materials into the library, and read and edit local canvases without per-canvas approval. The learner can request staging with `stage_only`. |

A policy change revokes live grants and evidence, and cancels queued requests. Only the device owner can change the policy. A missing or invalid HMAC selects `ask`. Cloud processing requires specific consent to the destination and credentials. The owner may remember a cloud service for one course. Switching between `canvas` and `full` preserves remembered choices. Only `full` sessions can reuse remembered cloud consent. Selecting `ask` or explicitly revoking access forgets these choices. Changing the credential fingerprint requires fresh consent.

Settings reads the device-local JSONL journal of writes and approval transitions across restarts. It retains up to 2,048 entries for 30 days. Entries contain the time, operation, target, result and a bounded summary. Imports include the count and up to five basenames. Read polling, full paths, document text and credentials are excluded. See the [device trust decision](../decisions/0102-device-local-external-assistant-trust.md).

### Read operations

| Read operation | Result |
| --- | --- |
| `list_canvases(query?, course_id?, offset?, limit?)` | Bounded metadata for accessible standalone and course canvases. |
| `list_courses(query?)`, `list_lectures(course_id, query?)` | Synced courses and dated lessons, with local recording and transcript readiness. |
| `list_folder(canvas_id?, path?, query?)` | Entries relative to the authorized materials root. |
| `search_library(query, course_id?, canvas_id?, kinds?, limit?)` | Bounded FTS5 results from transcripts, prepared courseware and canvas cards. Parsed text must match the current original fingerprint. |
| `read_transcript(lecture_id, from_ms?, to_ms?)`, `read_material_passage(canvas_id, path, offset?, limit?)` | A bounded passage plus a host-issued anchor. Recording coordinates use milliseconds and text offsets use UTF-16. Missing, unprepared and changed originals return distinct outcomes. |

A search hit is a discovery result. An actual `source_slice`, transcript or material-passage read can issue an opaque authenticated anchor. The host binds the grant/session, authorized canvas and resource identity, kind, exact read range or page, fingerprint and expiry. When `propose.add` supplies `sources[]`, the host verifies every anchor and the current original before staging. Forged, unread, expired, cross-session, cross-canvas or changed evidence rejects the batch with an actionable reason. The stored draft carries host-verified evidence. Acceptance rechecks the source version and the canvas base. An accepted card keeps a durable source location; following it later rechecks the original. Rotating a live grant does not erase an accepted card’s provenance. See [host-issued evidence markers](../decisions/0029-host-issued-evidence-markers.md).

### Foreground actions and local materials

In `full`, downloads within session concurrency and disk limits, offline transcription, local course and lecture creation, material attachment, quiz creation, schedule writes and progress notes may commit immediately. An over-budget download requires foreground review. Explicit navigation opens the requested view. Tool calls with `canvas_id` read or write that canvas in the background. Omitting the ID selects the current binding.

- `create_canvas(title, course_id?, open_in_app?)` creates a standalone or course-linked canvas. `open_canvas(canvas_id)` switches the foreground workspace. A requested open must complete before returning an active binding with `canvas_id` and `base`.
- `import_materials(canvas_id?, paths[], target_subdir?)` copies regular files into the target materials tree using the [course-material folder contract](0039-course-material-folders.md). It validates supported formats, deduplicates within the allowed destination by content hash, records individual outcomes and refreshes the index for the drawer’s material picker. Source bytes remain at their original paths.
- `organize_folder(canvas_id?, ops[])` supports mkdir, move and rename within one materials tree. It records reversible operations, protects collisions and leaves existing content in place on conflict. After a restart or a new grant, the same client request identity within the reauthorized canvas returns its recorded outcome. Reuse with different inputs is a conflict. The bridge exposes no delete operation.

The batch limits are **32 explicitly selected regular files, 128 MiB per file and 256 MiB in total**. Directory recursion, special files and symlink or reparse-point traversal are rejected. Canonical resolution and an identity check on the opened file protect both reads and publication if paths change after validation. Limits apply to streamed bytes as well as initial metadata. Destination writes are confined to the bound materials root. The daemon rejects source paths in OS configuration, keychains, credential stores or Coursive’s runtime data, including `/etc` and its canonical aliases, `~/.ssh`, `~/.gnupg`, `~/.aws`, `~/.kube`, macOS user and system Keychains, `~/.local/share/coursive`, and the actual platform-resolved Coursive data, private vault and credential directories. Windows and macOS equivalents receive the same checks. Rejection identifies the affected input without disclosing its contents.

Read-only `get_action_status(request_id)` returns pending, accepted, dismissed or expired to the originating session. Pending responses are immediate; accepted responses include the operation receipt and, for a foreground open, the confirmed canvas ID and base after its focus acknowledgment. Polling cannot approve or repeat a change. An expired navigation never grants access to an inactive canvas. A completed creation retains its receipt even if navigation times out.

### Draft materialization and undo

New external proposals and built-in organization drafts support `add.format` with values `markdown` and `text`. New authoring defaults to Markdown. Persist the normalized format in the staged operation before acceptance. Keep the existing `type: "text"` and store the explicit format on the new card. Preserve it through daemon and Flutter read, edit, save and reload. The card’s `markdownReader` recognizes that field and uses the shared reader for headings, emphasis, block quotes and lists. Plain cards retain their plain renderer. Assistant-authored Markdown blocks automatic remote images in the canvas, preview and focused reader. Local material handling retains its existing path checks.

New notes use a 380 × 260 canvas frame. Markdown exceeding 300 Unicode scalar values or containing at least six lines uses a portrait 600 × 850 reading frame. The add operation accepts width (240–1400) and height (120–1800) independently. The daemon rejects values outside those ranges and persists the resolved dimensions. Replay and undo use the original materialization version, including its geometry. Imported Markdown and long plain-text files open in a portrait frame. Image height follows the original aspect ratio, with 240–900 units of content and a 36-unit header.

A stored operation without a format uses the legacy materializer, including its 360 × 180 geometry and absent format marker, for accept, replay and undo. When replaying an existing request, normalize against its stored version before comparing operations. For a new draft, derive the expected card from its persisted operation version and acceptance geometry or store an equivalent canonical receipt. Undo retains the full card equality check, existing page-aspect normalization and protections for locked layers, edits, attached ink, edges and references. A changed title, text, format, position or size retains the learner’s card and reports its ID. Stage, accept and undo remain idempotent across restarts.

`add_material_card` references an existing PDF, image, Markdown file or local video inside the authorized materials tree. `add_lecture_card` references an existing synced lesson and represents a missing recording as pending download. Both preserve the originals and use the same batch and trust policy as `add`. The owner can decide a staged draft. A paired client can undo an authorized task by receipt.

### Preparation and scheduling

`request_lecture_download` uses the existing queue and preserves paused jobs. `full` admits four concurrent download items per session with disk headroom for each. Larger requests enter the foreground inbox. Each automatic item has a 512 MiB transfer allowance. When the remote size is unknown or exceeds that allowance, the queue pauses for owner review before writing the payload. `ask` requires review. Offline `asr_clip` and `asr_full` use the configured local recognizer. `mineru` requires foreground consent for the provider and upload destination. The owner may remember that provider configuration for the linked course. A file-specific approval pins the file bytes, provider, options and credentials. A changed credential requires new consent. Canceling before upload sends zero file bytes.

`list_schedule` reads entries for courses linked to the authorized canvas. `propose_schedule` uses the write policy and returns an undo receipt for a new row. Undo preserves duplicate items and learner edits. Scheduled contexts keep their existing capabilities.

### Reversible edits and inspection

`get_canvas` returns the target identity and base. `canvas_map` includes bounded `ink_bounds` for visible layers, without points. `propose` accepts `update` of editable card fields, `remove` of a card and its incident edges, `disconnect` and `add_quiz_card`. Source changes require host-verified evidence from this session. Compare the base under the write lock. Protect ink and occupied or edited objects during application and undo. Notify the target view so it can refresh after an active edit ends.

`list_material_pages` returns a paged catalogue (`offset`, `limit` up to 16) of PDF, PowerPoint and Open XML slides, including page dimensions and text titles. Slide inspection draws supported text and image shapes at the positions recorded in the file. Animations and embedded applications do not run. `read_material_page` uses one-based page numbers, normalized coordinates, an optional bounded PNG and an evidence handle tied to the material fingerprint and page. `read_canvas_region` intersects a rectangle with the last world-coordinate viewport reported by the local window for that canvas. An empty intersection returns an error. A canvas with no reported view uses a 1024 × 768 logical window at its initial camera. An explicit `card_id` selects the frame of a card on a visible layer, including on a closed canvas. `list_annotations` returns highlights, passage notes and derived answers with anchor status.

`create_course` and `create_lecture` establish library identities. `attach_lecture_materials` applies the same source and copy checks as `import_materials`. `list_quizzes` and `read_quiz_results` expose scoped quiz history. `create_quiz` validates each question and its evidence and stores a durable Coursive reference. New exercise cards use the native practice renderer. The [memory contract](0040-canvas-ai-drawer-and-layered-memory.md) governs `read_learning_memory` and `note_learning_progress`.

Each write accepts a `request_id` and `task_id`. A retry with identical intent returns its retained receipt. A changed request using the same identity conflicts. `undo_action(receipt_id)` checks each after-state against current data and returns restored and retained items. During the receipt retention period, undo survives restart and preserves subsequent notes, ink, attempts and independent edits. In device-wide `full` mode, any currently paired session may use a known receipt from another session. In `canvas` every task member must be in the authorized scope. In `ask` only the owner can confirm undo in the app.

The local journal holds up to 512 receipts. Retention uses the most recent activity in each task, expires inactive tasks after 30 days and evicts the oldest completed tasks together under count pressure. Pending actions and staged proposals keep their task until decided. When all slots are needed by active tasks the daemon rejects a new write before applying it. Settings history and grouped undo report the number of unreadable receipts skipped during a scan. Local writes appear in history with a nonmodal undo affordance.

No permission mode can edit handwriting or student attempts, erase original files, disclose secrets or authorize its own cloud transfer.

### Widget proposals

`propose` accepts `add_widget_card` with a new ID, editable layer, title, coordinates, source text and format under the [widget limits](0019-lecture-study-canvas.md#native-widget-cards). Width and height use the note dimension ranges. `update` patches an existing card without converting its type. `add_material_card` accepts HTML and SVG through the verified material snapshot. Undo restores unchanged edits and retains subsequent learner changes. Widget proposals from the drawer always wait for review.

External tools use the [MCP schema](../../agent/src/tool-registry/propose.json). The [drawer](../../agent/src/canvas-workspace.mjs) validates its own operation schema and resolves evidence IDs before forwarding a proposal. The [workspace tests](../../agent/src/canvas-workspace.test.mjs) check placement. The [server tests](../../daemon/internal/server/widget_desk_test.go) cover material snapshots, bounded proposals, approval, updates and undo.

## Plan

1. Extend app-level discovery, grant scoping, catalog and evidence reads, then add learner-approved creation and binding acknowledgments for the target canvas.
2. Add confined material import and folder receipts, versioned Markdown and media draft operations, evidence verification, and confirmed preparation, download and schedule requests.
3. Connect foreground SSE events to canvas navigation, explicit review and toolbar undo. Extend the desk preview to show Markdown, native media and clickable verified sources. Update the canvas, architecture and features references.

## Verification

- Exercise the [sliding lease and explicit review contract](../../daemon/internal/server/desk_lease_test.go) under default and trusted sessions. Verify renewal, idle expiration, focus changes, owner revocation and separation from cloud, calendar, download and draft consent.
- Exercise IPv4 and IPv6 loopback, blocked redirects, expired and cross-scope grants, operation retries and compatibility with all four original calls. Verify the stdio process uses scoped credentials throughout.
- Use Go temporary directories for sensitive paths, symlink escapes, source replacement, bounded streaming, same-hash duplicates, concurrent retries, collision-safe undo and unchanged source bytes. Use fake cloud and job providers to prove that denial or a fingerprint change sends zero bytes.
- Extend [desk draft tests](../../daemon/internal/library/desk_drafts_test.go) with serialized legacy pending and accepted fixtures, and new Markdown and explicit plain drafts. Exercise accept, restart, retry, undo, edited cards and attached ink. Verify unchanged cards undo and modified cards survive with retained IDs.
- Flutter widget tests must reach the shipped [card reader](../../app/lib/features/study_canvas/study_material_reader.dart) through the accepted document. Assert rendered heading, bold and quote content, readable long-form size, inner scrolling and complete text after reload. Exercise a legacy plain card, a new Markdown card, and the retained-card undo result.
- Run an isolated end-to-end flow from no open canvas through course discovery, reviewed creation, immediate scoped import into a new subdirectory, search and source reads, a staged handout with verified sources plus PDF and lecture cards, a proposed download and foreground acceptance. Verify the new material appears in the drawer picker and a source click reaches the quoted range. Run the repository gates and the Go race, Node and Flutter suites.

## Evidence

The deployment owner approved reversible-first execution, the import limits and the evidence/cloud consent boundaries. The [accepted architecture decision](../decisions/0100-mcp-canvas-lifecycle-and-material-staging.md) records the alternatives.

The [session approval example](../images/canvas-session-trust.png) illustrates the optional trust choice.
