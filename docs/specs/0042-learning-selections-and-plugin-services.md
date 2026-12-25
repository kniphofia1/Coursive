# Learning selections and plugin services

Artifact-Version: 1
Status: Implemented
Review: Upstream approval pending for the selection contract and [decision 0116](../decisions/0116-selection-context.md).

## Intent

Share a single, bounded selection with the action the learner chooses. Manifest API 3.x treats the legacy 3.0.0 declaration as ^3.0.0. Keep the [plugin fabric](0031-plugin-fabric-core.md), [UI extensions](0032-ui-extension-protocol.md) and [source provider](0024-source-provider-plugins.md) wire versions. Declaring a capability neither grants access nor initiates a transfer.

## Contract

### SelectionContext

The host constructs a closed object with a nonempty opaque `card_id`, a `kind`, a nonblank `quote` (at most 8192 UTF-16 units) and exactly the fields below. References are local IDs of at most 256 ASCII letters, digits, dots, underscores, colons or hyphens. No file path, credential, stream URL, surrounding document, image or ambient conversation crosses the slot boundary. Integers are nonnegative, JavaScript-safe numbers with no fractional part. This includes JSON `1.0`.

| kind | Additional fields |
|---|---|
| markdown | `utf16_range` is a half-open pair of offsets into the card text |
| pdf | `page` starts at 1, `utf16_range` indexes the page text, `rects` contains 1–1024 normalized [left, top, width, height] boxes on the displayed rotated page without margins |
| subtitle | `media_ref`, `start_ms` and exclusive `end_ms` identify a nonempty segment. Optional `sentence` is the single current cue containing the quote, limited to 8192 UTF-16 units |

A range spans exactly the UTF-16 length of its quotation. Each box has positive size and stays inside the unit square. Reject mixed or unknown fields. Structural validation never replaces source verification. A stale PDF range needs a fresh selection under [the PDF contract](0033-canvas-documents-and-pdf-ink.md).

### Slots and services

`selection.actions`, `canvas.card.actions` and `canvas.overlay` combine as lists. `canvas.card.renderer` is keyed by plugin and renderer ID. Only the owning plugin may render its object. Overlay input remains passive outside an explicitly selected tool. The host lists overlays in the canvas command panel and shows one only after the learner opens it ([decision 0119](../decisions/0119-host-command-surfaces.md)). A missing renderer leaves the stored fallback available. Actions can propose writes through existing approval and undo only.

Service requirements retain the object form. A required string such as `speech.speak@1` expands to service `speech.speak` and compatible range `^1`. Providers declare exact semantic versions. Resolution, grants and local-to-cloud consent follow the fabric resolver.

- `document.parse@1` accepts a rooted document reference, an inclusive one-based page range and mode `precise` or `flash`. It returns ordered pages with `page` and `markdown`. Preserve the original and its working copy. Require upload review and confirmation before sending any bytes to a remote provider.
- `speech.speak@1` accepts text and an optional language tag, prefers an offline voice and reports completion or an unavailable voice. Missing local support never authorizes a network call.

### Canvas document conversion through upload-reviewed OCR

A saved PDF card authorizes reading its original through the canvas root. The app submits its object ID, source and inclusive first and last page to `POST document-parse` under the typed canvas route. The daemon resolves `document.parse@1` for each page, renders from the opened original and gives an authorized local binding only the page number and PNG bytes. The daemon discovers enabled Pi providers that offer `document.parse` at a compatible version and have only the `library.read` grant. The read action `parse_page` accepts `{page, png}` (base64) and returns `{viewPatch: {patch: {page, markdown}}}`. The host rechecks availability and permission per call. Pi plugins are trusted local code, so users must review their source before enabling them. A permission declaration is not a process sandbox.

A job accepts at most 200 pages in precise or local-only mode and 20 pages with flash configured, counting both endpoints. These limits also apply before local parsing so fallback cannot exceed them. Upload review authorizes the destination and transfer. OCR output goes directly into the editable card without a separate text approval step. A fallback to MinerU pauses before the first ticket request and before every upload by default. The app polls the existing media job, displays the destination without signed query parameters and confirms one challenge through `POST document-parse/{media}`; setting `all_pages: true` authorizes the remaining pages of that same job while the provider mode, options, credentials and first resolved HTTPS storage host remain unchanged, pausing again if the host changes. A credential or option change, cancellation, timeout or mismatched destination aborts the transfer. The assistant's progress helper returns only job state and whether review is needed.

Only a complete ordered result creates a Markdown text card. Its optional `origin_anchor` records the object ID, original source and range. Standard page sources and one connection provide navigation and a single undo step. Older readers can still read the text and page sources. They may drop the optional range on save.

### Learning metadata and host actions

Native cards and plugin objects may carry an optional `srs` object. The wire fields are `algorithm: "fsrs"`, `state` (new, learning, review or relearning), `stability` in days, `difficulty`, `due_ms` and up to 4096 chronological `history` entries with `at_ms` and `rating` (1–4). Timestamps are Unix milliseconds. The host validates and persists the facet. Plugins own scheduling. Omit the field for a legacy card.

An approved write can return a view patch with one of these keys.

- `study: {card_id, edit, srs}` changes a native card if the canvas edit number still matches. The card menu provides these fields, title, a short text excerpt and sources.
- `merge: {key, selection, content, srs?}` consumes the exact selection supplied in the action. Identity is per canvas and owner, using the trimmed, whitespace-collapsed lowercase key. The host creates an editable object or appends a new `{kind:"selection", selection, text?}` entry to `sourceAnchors`. It stores the key in `content.data.merge_key`. Distinct pages, ranges and timed media spans stay separate. A repeat is a no-op. The 32-anchor limit refuses overflow. The renderer includes host-managed links to these sources.

Read actions may return `jump` with a selection anchor, native source or card id. A declared speech dependency enables `speech: {text, language?}`. On desktop the host calls `POST /api/speech/speak` and plays the resulting audio. The daemon holds up to 64 clips and 16 MiB in memory. Mobile uses an installed voice through the app. Unavailability never authorizes remote synthesis.

A declarative button may include `study_request: {prompt, subject?, ink?}` in its arguments. The host previews the exact text and, for a card action with ink enabled, only the card's visible strokes clipped to its bounds on white. Cancel sends no action. After explicit approval of the write, the handler can call `await context.assist()` once to use the selected model. There are no tools in that call. Usage goes to the ordinary ledger. No ink event can invoke this callback. The plugin must cache reusable results locally and must not run requests from background activity.

### Reviewing linked material

Card actions and toolbar tools expose the same opaque `scope` digest as the canvas ink summary. Notebook tools receive an empty `lecture_id`. Include `scope` on a jump to reject a target in a different active canvas. The selection slot continues to supply only one selection.

A declarative page can opt in to card transitions with a bound `flipKey` on a card. Changing the face animates unless system animations are disabled. An optional document `shortcuts` map associates F or the digits 1 to 4 with button `shortcutId` values. Only rendered controls on the current route can handle a shortcut. Text input and modified platform shortcuts take precedence.

### Optional source capabilities

A source may advertise `capabilities` in its manifest. The provider must also announce a capability at initialization before the host calls it. Omission preserves the protocol 1 course flow. The optional methods use the existing JSON-RPC errors, vault and host restrictions.

- `url_import` enables `url.match({url})` returning `matched` and `url.resolve({url})` returning a stable `media_ref`, title and optional audio and video descriptors. Only the daemon handles expiring media URLs.
- `subtitles` enables `subtitles.list({media_ref})` returning tracks with ID, language and revision, and `subtitles.fetch({media_ref,track_id})` returning timed text cues. Cache per provider, media, track and revision. Prefer captions, then audio transcription. Full video caching requires explicit choice.

### Import and replay

Select an enabled source from `GET /api/sources/links`. Send `{provider,url,allow_cloud:false,cache_video:false}` to POST on the same path. The host calls only that provider and checks the manifest and initialize response. The returned title and `transcript` become a text card with generation `transcript`. Plain text stays available to search and older readers. Only the provider ID, stable media reference, ordered cues and optional video SHA-256 persist in the timeline. Native lecture excerpts can also carry a timeline on their existing note cards, with an empty provider ID.

The RPC envelopes for a matched URL are as follows.

| Method | Result |
|---|---|
| `url.resolve` | `{media_ref,title,audio?,video?}`. Each address uses the protocol 1 fields `url`, optional `headers` and Unix-second `expires_at`. On playback accept `{media_ref}` in place of `{url}` and return the same ID. Video is a playable stream with sound. |
| `subtitles.list` | `{tracks:[{id,language,revision}]}`. An empty list permits pure audio fallback. A provider error stops the request. |
| `subtitles.fetch` | `{revision?,cues:[{start_ms,end_ms,text}]}`. A different revision invalidates the result. |

Use an English track if available. Re-list before using the ten-minute, one-entry provider cache. A missing revision disables reuse. The daemon refuses stale permissions, invalid timelines, redirects, and streams outside the declared HTTPS hosts. Declare a CDN suffix as `*.media.example`. URLs and request headers stay out of the card and plugin actions. Audio-only fallback uses temporary storage up to 256 MiB and the existing FFmpeg and ASR pipeline. Without explicit cloud consent all chunks must stay local. Only an affirmative video choice permits a full cache file, up to 2 GiB. Verify its SHA-256 before publishing and on reopening. For uncached replay, the authenticated range relay resolves a fresh address by ID. Playback stops on the first player position at or beyond the exclusive end unless the user requests looping.

## Plan

Validate the additive manifest and context across all hosts first. Bind the consumers independently using the existing resolver, action bridge and source supervisor. Keep existing files readable throughout.

## Verification

Run the shared manifest and selection cases in Go, Node and Flutter, including astral characters, malformed geometry, mixed selections, invalid modes, optional source capabilities and older manifests. Run the full test suites and governance gates.

## Evidence

[Conversion](../../daemon/internal/server/document_parse_test.go) exercises a real two-page PDF, a local OCR failure and reviewed mock upload. [Canvas tests](../../app/test/document_parse_test.dart) exercise rejection, undo and reopening.

[Manifest cases](../../daemon/internal/pluginfabric/testdata/cases.json) and [selection cases](../../daemon/internal/pluginfabric/testdata/selection/cases.json) exercise the wire boundaries. Runtime outlets, providers and RPC handlers require separate integration evidence.

[Facet and merge tests](../../app/test/study_learning_test.dart), [speech tests](../../daemon/internal/pluginfabric/speech_test.go) and [approval tests](../../agent/src/plugins.test.mjs) cover persistence, idempotence, local replay and one-use model access.

[Source and cache tests](../../daemon/internal/sources/link_test.go), [import route](../../daemon/internal/server/link_import_test.go) and [transcript widget tests](../../app/test/study_link_import_test.dart) cover provider selection, revisions, permission loss, cancellation, cue actions and playback.
