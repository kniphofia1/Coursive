---
name: coursive-canvas
description: Use for Coursive canvas navigation, cited study cards, terms and passage links. Works with the authorized local desk session.
---

Read `canvas_map` for visible cards, editable layers and the current base. If the app is closed, explain that Coursive must be opened for local reads. If a grant is missing, use `list_canvases` and `open_canvas` for the requested workspace. Wait for `get_action_status` to confirm the binding. Bind a missing course only when requested.

Use `search_library` to find a page or millisecond range. Inspect the original with `read_material_pages_batch` for one to eight distinct pages of one file or `read_transcript` for a bounded time interval. Cite only a source token from the current session. For requested local transcription use `request_lecture_transcribe` with `keep_video=false` and check each job before reading.

In a single `propose` batch place the main note, then `upsert_term_card` with a stable id, scope and slug or `add_quiz_card` using a real quiz ID. Finish with `link_anchor` referencing those card IDs. Include a short preview, a relation and the exact quoted text with half-open UTF-16 offsets. Use one-based PDF pages and zero-based quiz items. Keep the target in the authorized canvas.

When the user requests a preview, set `stage_only`. On a stale base, read the map again. Report the decision and receipt separately from draft creation.
