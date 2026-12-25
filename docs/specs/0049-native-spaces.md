# Native Space storage v5

Artifact-Version: 1
Status: Approved
Approved-By: maintainer & co-founder explicit architecture approval (2026-12-18)

## Intent

A library can lose its complete search index without losing learning progress, queued work or links.

## Contract

The root marker `library-format.json` carries version 5 and stable libraryId. Under `spaces/<space-key>/`, space.json records spaceId, title, active/archived/trashed state, capabilities, externalSources with course and lecture identities, optional course and schedule. Loose content belongs to a deterministic Personal Space. Incremental imports reuse external identities.

Materials keep native bytes once per Space in materials/. Same-Space references are relative. Canvas directories canvases/<canvas-key>/ contain canvas.json with opaque canvasId, title and timestamps, plus study-parts/ history. Conversations live in conversations/ with conversationId, spaceId, optional canvasId, kind and branch history. Space and canvas directory keys are frozen at creation. Use the NFC creation title followed by a hyphen and the first 12 lowercase hexadecimal digits of SHA-256 of the existing JSON identity triple (libraryId, space-key or canvas, logical ID). Remove forbidden path punctuation and controls, collapse whitespace, trim spaces and dots, escape reserved devices and cap the title at 32 Unicode scalars and 72 UTF-8 bytes. Empty titles fall back to space or canvas. Display edits preserve the directory and identity. Logical identifiers, conversation keys and file digests retain their full length.

Within materials/ keep readable filenames, including their extensions. Legacy lecture assets may use their canvas key as the parent. Resolve case-folded NFC filename collisions between different bytes with a deterministic digest suffix. Both migration and live writes use this policy. Runtime clients never infer kind from ID spelling.

The daemon owns assistant transcripts in conversations/<conversation-key>/turns.jsonl. The supervised host reconstructs the session tree in memory. A checkpoint compares its acknowledged SHA-256 revision before publication. Assistant IDs are unique across Spaces. Canvas threads are scoped by canvasId. Automatic startup imports device transcripts and their ownership metadata. Manual import reads only the selected source.

All persistent library mutations pass through a rooted vault. PREPARED retains preimages, FILES_COMMITTED certifies durable postimages by hash, INDEXED records index catch-up and CLEANED retires recovery state. Recovery keeps committed bytes even without SQLite. Unexpected bytes stop recovery for inspection. Acquire generation, Space structure, sorted entity keys, vault commit and index transaction in that order. Keep scans and transport outside commit sections.

device.db holds private settings, persistent jobs and viewports outside replication and index rebuild. Disk records preserve playback, bookmarks and canvas visits by opaque identity. Rebuilding library.db reproduces all normalized domain rows.

Bundles collect referenced assets at export, import into a native canvas and deduplicate by content. Markdown export uses relative hashed assets and footnotes, including ink and conversations. The same scene draws tiled PNG and PDF with vector pressure paths. The PDF maps visible titles, body lines, code and edge labels to selectable Unicode through invisible text objects and ToUnicode. Raster document pages reuse available text boxes. Images without text data receive no synthetic text. Only emergency rescue serializes unsaved in-memory state.

## Plan

Introduce vault recovery and device storage first. Route the daemon, both clients, bundles and Markdown projection through one Space graph.

## Verification

Delete the index and sidecars after 500 randomized mutations. Compare normalized snapshots, orphan and duplicate counts. Interrupt each journal phase. Round-trip bundles, inspect vector strokes and reject host paths and inline image data in Markdown.

## Evidence

Pending implementation.
