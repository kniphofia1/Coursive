# Independent canvas documents and PDF ink

Artifact-Version: 1
Status: Approved
Approved-By: local deployment owner, explicit notebook and PDF editing requests; upstream maintainer review pending

## Intent

Allow a learner to create a canvas without a recording and annotate a PDF inside a material card. Preserve source PDFs, existing lecture workspaces, plugin objects and handwriting. This contract extends [lecture canvases](0019-lecture-study-canvas.md) and does not expand assistant write permissions.

## Contract

An independent notebook has an immutable random ID, a bounded nonempty title and an optional existing course ID. Its metadata, vector canvas and imported assets live under `notebooks/{id}/` in the library. Authenticated `GET/POST /api/notebooks`, `GET/PUT /api/notebooks/{id}/canvas` and `POST /api/notebooks/{id}/assets?name=…` use the same revision, size, rooted-path and atomic-save guards as lecture canvases. With `paged=1`, a notebook PDF import returns one paged `pdfdoc` card. Reopening reads the saved page, and `GET /api/notebooks/{id}/pdf-page?source=…&page=…` renders further pages from that notebook’s imported asset. Existing flattened page cards remain readable. The default import preserves individual page cards for older clients. Both Flutter and Node consumers support paged import and notebook page lookup. A standalone canvas contains no artificial lecture card; lecture canvases still require their lecture identity.

`GET /api/canvases?pack_id=…&q=…&limit=…` lists notebooks and lecture canvases with a saved canvas under canonical IDs `nb:{notebook}` and `lec:{lecture}`, pinned first, then by last opening on this device and last change. Each summary carries `id`, `kind` (`notebook` or `lecture`), `title`, `pack_ids` (the linked courses), `pinned`, `card_count`, `pending_drafts`, `updated_at` and `last_opened_at` (seconds). `POST /api/canvases {title, pack_ids}` creates a notebook linked to the selected courses; an empty title becomes 「未命名画布」. `PATCH /api/canvases/{id}` changes `title`, `pinned` and, for notebooks, `pack_ids`; `last_opened_at` records an opening like `POST /api/recent/canvases/{kind}/{id}`. Notebook edits keep fields of `notebook.json` this version does not know; lecture titles and pins live in the lecture folder's `canvas-meta.json`. `DELETE /api/canvases/{id}` removes a notebook folder, or a lecture canvas's parts, drafts and metadata while the lecture and its media stay; with `only_empty=1` it removes only an untitled notebook that was never saved or given files, and otherwise answers 409. The foreground App’s course page places selected course files and lecture references in a notebook through the owner-only `POST /api/canvases/{id}/course-items` endpoint, which has no agent client. Placing items adds course membership while preserving earlier memberships and the notebook’s material-folder owner. Changes publish `canvas_changed` and `notes_changed`.

The [canvas package contract](#canvas-packages) defines which content leaves a canvas. [Portable video references](#portable-video-references) let a recipient reconnect recordings without copying the sender's credentials.

`GET /api/unified-search?q=…&canvas_id=…&pack_id=…&limit=…` returns canvas cards, transcript segments, notes, course material names and passages of parsed courseware (`kind`, `tier`, `canvas_id`, `canvas_title`, `card_id`, `pack_id`, `lecture_id`, `note_id`, `path`, `title`, `snippet`, `start_ms`, `offset`). A card matches by its title or text, including plugin objects. Cards on the given canvas have tier 1 and cards on other canvases of its course or the given pack tier 2; other hits in that course or pack have tier 3, and the rest tier 4, in that order. Card text is read from the canvas files and cached in memory until they change, so canvases arriving by sync are searchable at once; nothing is added to the index database. A query is at most 1024 bytes and a limit at most 200 (default 40). Both clients expose these routes: `api.dart` and the assistant host's `daemon.mjs`.

The [uniform transform contract](0034-canvas-gesture-and-uniform-scale.md) owns format 7 and content scaling. Canvas format 6 adds finite free rotation (−π to π radians) and quarter turns on every built-in card. Formats 1–5 remain readable, including version-5 plugin objects; documents needing the new transforms serialize as version 6 so older clients reject them instead of silently dropping orientation. Locked and hidden objects remain protected. Existing material bounds and attached ink transform together; selection hit testing uses displayed geometry.

PDF cards offer vertical scrolling, horizontal paging or expanded sheets. Only vertical reading exposes right-margin growth. Touch navigation and pen input are distinct; controls consume contact instead of drawing through to the canvas. Completed ink and its live tail repaint independently, and erasing changes vector fragments before a coalesced save. Large seeks mount only visible pages, with an exact-extent regression guarding against a full-document render storm.

The first edit creates a sibling “批注版.pdf” working copy in `courseware/`; the source is unchanged. macOS uses a packaged pypdf helper with PDFKit. Windows packages the same working-copy editor with PDFium in its installer. Android uses PDFBox through a serial native executor with bounded scratch memory. Standard Ink annotations include appearance streams. Source hash, page count and current working-copy hash guard saves, which replace files atomically. Only Coursive-tagged annotations are replaced; other annotations remain intact. Right margins are 0%, 25% or 50%, cannot shrink, and are unavailable for already cropped pages. Reopening restores supported ink styles and coordinates. A changed working copy reports a conflict without overwriting it.

The macOS annotation helper requires `/usr/bin/python3` (Python 3.9 or later); pinned pure-Python dependencies and their licenses ship inside its executable zip. Systems without that interpreter must install it before using embedded PDF annotation. The PDFKit renderer is a universal binary. The Windows bundle needs no system Python. The first diagnostics request checks that the renderer can load. Linux uses Poppler for page import and reading.

Independent notebooks are local documents. The course-folder exchange protocol does not yet publish their directory; synchronizing lecture canvases does not imply that independent notebooks are synchronized.

### Canvas packages

`GET /api/canvases/{id}/bundle` exports a `.coursive` ZIP. Optional `revision` and `base` guards reject a stale snapshot. A nonempty `mode` selects the scope. Without it, `media=1` selects `archive` for compatibility and all other requests select `share`. Reject unknown modes. The [scope decision](../decisions/0132-canvas-package-scope.md) explains the default.

| Mode | Contents |
| --- | --- |
| `share` | A deliberately incomplete learning copy. Keep ink, authored notes, video references, time anchors and links between retained cards. Exclude copied assets, automatic frames, source documents, exercise cards, transcript text and cues, chat trees and memory. Readers must not treat omitted data as deletions. Users review their own text for quotations. |
| `private` | A portable notebook with copied course materials, notes, transcripts, conversations and card memory. Keep references for reconnecting video without embedding the video. |
| `archive` | The private copy plus available local recordings under `assets/media/`. A reference alone cannot supply missing bytes. |

`manifest.json` carries `schema: "coursive/canvas-bundle@1"`, `title`, `mode` and a `sha256` map over all other members. The additive mode records the exporter's scope. A missing mode means an older package of unknown scope. Never infer completeness from missing assets. Reject unknown modes and extra members in a declared share package. The upload and total uncompressed contents each have a 10 GiB limit. Allow at most 8,192 payload files and a 2 MiB manifest. Require `document.json`. Only private, archive or legacy packages can also carry `assets/`, `conversations/`, `memory.json` and reserved `drafts/` or `commits/` entries. Ignore the reserved entries. Use package-relative paths and `bundle:self` for the canvas workspace. Drop cross-library card origins. A package does not grant access to the sender's sources.

`POST /api/canvases/import-bundle` takes the ZIP as its raw body. Check names, unique membership, byte counts and digests in staging and validate the notebook before publication. Import into a new personal notebook with its own ID. Project memory onto retained cards. Return the canvas summary with `bundle_mode` for a declared mode. The client identifies a shared copy on import. A failed import leaves the catalog unchanged.

### Portable video references

A video card may omit its path when it carries a valid `media_ref`. Its `kind` is `local`, `provider`, `public` or `unresolved`. The latter identifies a legacy recording with no usable source. Keep the source `id`, applicable `provider` and public `part`, and available `sha256`, `size` and `sample_sha256_v1`. Local identity requires the full file digest as its ID, size and sample. The sample hashes five evenly spaced windows of up to 1 MiB each, overlapping for small files. Use the sample only to filter candidates. Verify the full digest before binding. File locations and `offset_ms` stay in the device database, scoped to the library and media identity.

`POST /api/canvases/{id}/media-binding` accepts JSON with `action` and `object_id` for a saved card. Errors do not disclose private paths.

- `match` takes a local absolute file or directory `path` and optional `offset_ms` within one day of zero. Omit `object_id` to match all eligible references. Return `{matched}`. For a system picker, `?upload=1&offset_ms=…` takes up to 8 GiB of raw video and an optional `object_id` query parameter. Cache the file locally only on a successful match. Publish all bindings to that file atomically.
- `forget` removes the local binding without deleting a source or publishing a deletion.
- `subtitles` accepts an `srt` string up to 2 MiB or uses the recipient's authorized source. Return the validated transcript and its cues.
- `resolve` returns `kind` in priority order. Try `bound` with `offset_ms`, `asset`, authorized `lecture` with `lecture_id` or `link`, then `public` or `transcript`. Use the recipient's playback permissions and seek limits. `GET /api/canvases/{id}/media-file/{object}` serves a verified binding without exposing its path.

### PDF text selection

A mouse drag or touch hold in the selection tool addresses the original displayed page, excluding added writing space. The reader inverts its layout transform before matching words. A pen keeps the ink path. Pinching, region capture and writing suspend selection. Page text and boxes load on demand through the same authenticated page route used by search. Android glyphs may refine geometry only after alignment to the daemon text. A page without usable boxes offers image-based help.

The [active selection](0042-learning-selections-and-plugin-services.md) can be copied locally. Before a question, annotation or linked excerpt, the host checks revision, object, page, UTF-16 offsets and exact quotation with the daemon. A question attaches the passage without an image. A text card with generation `pdf-annotation` stores the verified source in the existing aside model. Linked excerpts create the card and its edge in one undo entry. Returning to a source revalidates the passage against the target page.

### Portable widget representation

Markdown export and shared learning copies replace [widget cards](0019-lecture-study-canvas.md#native-widget-cards) with a readable format description. They exclude executable source and interaction state. Private and archive packages keep the native card and reopen it inactive.

[Bundle tests](../../daemon/internal/library/canvas_bundle_test.go) cover both private modes. [Share tests](../../daemon/internal/canvas/widget_card_test.go) and [export tests](../../app/test/generative_cards_test.dart) check the inert representation.

## Plan

Reuse the vector editor, rooted library boundary and existing settings for independent documents. Keep the native PDF working-copy model behind one Flutter adapter, retain upstream plugin rendering, and package desktop dependencies through the release build. Record independent identity and PDF storage alternatives in [ADR 0038](../decisions/0038-independent-canvas-documents.md) and [ADR 0039](../decisions/0039-docked-pdf-working-copy.md).

A video poster reads its course timeline only when the stored source path matches the lecture’s primary recording. Poster and playing surfaces share transport controls. Playback or an explicit frame request acquires the decoder lease. Before another surface opens a decoder, the current owner saves its position and releases its outputs. Explicit dual-camera picture-in-picture may retain a muted second decoder until the floating view closes or the lease changes hands.

Canvas cards open in a focused reader and return to the same camera position. Recording chapters and captions seek the current player. A frame or active caption excerpt records the source card and playback time. Image annotation stores pen points in canvas coordinates using the card’s fit, scale and rotation. PDF search reads page text on demand. A PDF excerpt or aside requires the daemon to confirm the page, UTF-16 range and quotation. Notebook Markdown selections attach a conversation to the source passage in the notebook.

At zoom levels below 30%, the canvas displays card titles and restores detailed bodies at 36%. Cards just outside the viewport have a small prefetch margin. The last reader of a native PDF working copy saves pending ink before release. A save failure retains the working copy for a later retry.

## Verification

Use authenticated server tests for independent identity, traversal rejection, stale revisions and lecture compatibility; model and widget tests for transforms, Markdown, selection, pointer isolation and PDF distant seeks; Go race tests for persistence; native helper tests for source preservation, other-reader annotations, rotated margin coordinates, reread and revision conflicts. Check the macOS helper package and Android compile path separately from Flutter widgets. Run the Windows package probe and the study, render and info commands against a synthetic PDF under a path with Unicode and spaces before including the helper in the installer. No live account or private course material belongs in a test fixture.

Verify the three scopes, legacy import, tamper rejection, failed upload rollback and reconnecting all time anchors after a rename.

## Evidence

[Package routes](../../daemon/internal/server/canvas_bundle_test.go), [sharing and reconnection](../../daemon/internal/library/media_share_test.go) and [device bindings](../../daemon/internal/server/media_binding_test.go) cover import, redaction and local playback.

[PDF selection regressions](../../app/test/pdf_text_selection_test.dart) cover page geometry, input ownership, stale selections, linked undo and reopening an annotation.

[Notebook and canvas routes](../../daemon/internal/server/study_canvas_test.go), [rotation persistence](../../daemon/internal/library/study_selection_test.go), [notebook widgets](../../app/test/notebook_canvas_test.dart), [PDF gestures and bounded seeks](../../app/test/pdf_dock_test.dart) and [selection transforms](../../app/test/study_selection_geometry_test.dart) exercise these contracts. The [render-storm postmortem](../postmortems/0010-long-pdf-seek-render-storm.md) records the escaped Android memory failure. [Native PDF helper checks](../../scripts/desktop/test_pdf_notes.py) cover the packaged entry, revision conflicts, rotated margin geometry and preservation of other-reader annotations. The [PDFium tests](../../scripts/desktop/test_pdf_windows.py) cover dense page text extraction and provide the packaged helper smoke test.
