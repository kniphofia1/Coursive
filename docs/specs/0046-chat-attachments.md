# Chat attachment lifecycle

Artifact-Version: 1
Status: Implemented
Review: User-specified contract pending upstream review.

## Intent

Paste into a conversation, preview a document and decide whether to keep it as learning material.

## Contract

A chat reference includes source, SHA-256, name and length. Data lives under `agent/attachments/blobs/aa/<digest>` in the data directory. Canvas references add an owner and resolve inside its study assets. Library references retain the original owner and a content-derived material ID. Renaming a file in that root preserves resolution. Replacing its contents invalidates the reference.

Only blobs up to 20 MiB travel. Draft references and the local orphan clock stay private. After a clean exchange, scan complete session logs including inactive branches and drafts. Start a seven-day grace period on first absence. An incomplete read defers deletion. Collection never walks the library. A disconnected peer can still have unpublished changes. Publish important work before deleting its chat.

Chat privacy limits publication in the app. It provides no encryption against the sync provider. Like personal notes, eligible files in `agent/attachments` and private canvas copies are stored as raw bytes in the configured sync folder or WebDAV account. NAS operators and anyone with storage access can read them. Only connection credentials use Seal. Draft references and the collection clock remain local. Canvas bundle export excludes private copies and their chat references. Explicitly placed or saved assets have independent lifetimes.

Removing a message attachment appends a run-specific detach record to the SDK log or saves the revised canvas sidecar. Removing a draft first saves its remaining references. Authenticated DELETE on `/api/attachments/{sha256}` checks local references before unlinking. A canvas query restricts deletion to its private pool and checks all its sidecars. A live reference returns 409. Explicit removal can propagate to peers before offline edits arrive. Automatic collection applies only to the global pool after clean sync, at most twice daily per running service, with a seven-day grace period. A read failure defers the sweep and issues a warning.

## Plan

Share a paste and drop target, file picker, upload tray and read-only image, PDF and Markdown readers. Route explicit promotions through the folder uploader or the canvas importer. Open editors insert through the document undo stack. A closed canvas is revision checked.

## Verification

Check two-root sync, retry after late arrival, duplicate promotion, deletion, grace timing, branch persistence and unsupported model errors. PDF questions are limited to 32 pages and the request text budget. Scanned pages require image input. Unsupported formats remain available for saving.

## Evidence

[Exchange](../../daemon/internal/server/attachments_test.go), [collection](../../daemon/internal/datasync/attachments_test.go), [provider context](../../agent/src/attachments.test.mjs), [preview](../../app/test/attachment_preview_test.dart).
