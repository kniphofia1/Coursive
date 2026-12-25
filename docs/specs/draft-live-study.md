# Live study across replicas

Artifact-Version: 1
Status: Draft

## Intent

Keep the current study surface open while edits arrive. A newly paired device can join a library without losing its original documents.

## Contract

A missing structural descriptor is recoverable only when its entire directory tree contains directories alone. Preserve the spaces root, conflicts and trash. Publication retains the [v5 invariants](0051-replication-v5.md). Working file receipts are disposable and require reliable identities. A change of lineage requires a verified source and explicit confirmation for nonempty libraries. Preserve the original as a sibling before activation. Pairing requires possession of a secret and pins the TLS identity outside loopback.

A live HTML surface receives input in screen coordinates. A preview cannot write state or follow links. The workbench uses the same response and jump rules. Unsupported renderers retain readable content. Reviewed proposals are the default, answer-only and Socratic turns cannot propose, and session approval does not expand when the external tool registry changes.

Video recovery uses the configured provider or an explicitly selected file. Publish complete video only, preserve transcript and permit cancellation.

### Connection and events

`POST /api/sync/host` takes `usb` and returns `invites` for the desktop listener. A cloud switch accepts `pair` or a manual `tls_pin` with the existing account fields. A nonempty foreign library yields `confirm_join`. Retry with `adopt` and `confirm_generation`. The client acknowledges the existing quiescence request only after flushing edits. Foreign backup previews set `foreign` and accept mode `adopt`. Keep device settings local.

A cloud save schedules a round after 250 ms. A pending wait on the change cursor can wake the reader sooner than its next poll. After indexing, `canvas_changed` carries `reason` equal to `sync`, `spaceIds` and `canvasIds`. A targeted completion suppresses duplicate reloads from `sync_done`.

A pinned waiter may request `inline=1`. The optional response can carry a single bounded append to one known canvas. Verify the prior receipt, recomputed full head digest, library identity, owner, generation, immutable paths, lengths and object hashes. Create only absent files and place change records last. Always reconcile the full round before acknowledging the cursor. If anything differs, use the normal round.

### Study surfaces

The default drawer mode allows reviewed proposals. Keep answer-only and Socratic turns read-only. The external stdio server announces `tools.listChanged` and emits `notifications/tools/list_changed` after a verified registry replacement. Finish in-flight calls on their original generation.

The active HTML card renders above editing controls in screen coordinates. The header offers inline activation and a resizable workbench. Static previews render on macOS and Android without a state bridge. A text cover remains available on platforms without a supported engine.

`POST /api/lectures/{id}/restore-video` and the canvas media-binding action `restore` return a task ID for a source download. Poll or cancel via `GET` or `DELETE` on `/api/video-recovery/{task}`. The local file fallback streams the selected bytes with `upload=1`. Canvas uploads also specify `restore=1`, the object identity and zero offset. Keep device file paths out of documents.

## Plan

Separate working file identity from the destination. Fence switch and installation against writers. Invalidate affected readers after commit. Keep sandbox, transport and provider capabilities in their owning modules.

## Verification

Exercise empty and damaged structures, concurrent saves, interrupted transfers, foreign libraries, invalid pins, cancellation, schema replacement and transformed widget input in isolated fixtures. Check device versions, inventory, receipt latency and cold open on installed clients.

## Evidence

The [drawer screenshot](../images/canvas-reviewed-drafts.png) uses a sample passage from the Flutter fixture. Attaching the passage exposes the interactive card shortcut. The controls above it show draft permission, visual access and the review step.

[Generation tests](../../daemon/internal/bootstrap/adopt_test.go) cover switch rollback. [Join tests](../../daemon/internal/datasync/live_test.go) exercise pinned transport and foreign archives. [Recording tests](../../daemon/internal/server/video_recovery_test.go) check completeness and cancellation. [Card tests](../../app/test/generative_cards_test.dart) cover projection and the workbench. [Registry tests](../../agent/src/desk-mcp.test.mjs) exercise live schema replacement.

[Replica tests](../../daemon/internal/datasync/cloud_delta_test.go) cover the publication protocol. [Append tests](../../daemon/internal/datasync/inline_test.go) check early refresh, tampering, stale generations, local writes and acknowledgement order.
