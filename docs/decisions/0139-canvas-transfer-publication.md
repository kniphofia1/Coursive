# Publish transferred graphs in destination order

## Status
Proposed

Class: architecture

## Context and Problem Statement

Two canvases can be saved, synced and closed independently. A clipboard is untrusted and may outlive the originating window. Files and ink belong to the saved graph. A move must preserve at least one complete copy through an interruption.

## Decision Drivers

Preserve existing v5 readers and save boundaries, including per-board revision checks, native material ownership and ordinary one-step undo. Do not put file contents, credentials or an executable deletion request on the clipboard.

## Considered Options

- Remove objects on cut and serialize them into the system clipboard.
- Introduce one transaction log spanning the whole library and all devices.
- Copy from a saved revision, publish the target, then conditionally remove the source.

## Decision Outcome

Use a versioned selection of IDs and an exact source revision. Only an outstanding cut in the same application instance can request deletion via paste. Revalidate both canvases under ordered entity locks. A move rejects objects that would lose their native representation. Stage material references and generate fresh IDs for the graph, including attached strokes and internal connections.

Publish the destination before the source. If source publication fails, keep the extra copy and surface the conflict. On undo restore the source before reverting the target. Check the resulting revisions, and for a new child check its title, files and conversations before removing it. Use the ordinary canvas history for local edits and an opaque receipt for multi-document operations.

## Pros and Cons of the Options

Removing objects on cut makes clipboard replacement destructive. A distributed log requires a new recovery protocol. Destination-first publication accepts possible duplicates and orphaned staged files after an interruption. Undo receipts are local to the running daemon and bounded by 40 transfers or 80 MiB of prior document state. A restart or a subsequent external edit can prevent automatic undo. Copied shared materials are retained.

## Links

[Contract](../specs/draft-canvas-v2.md) and [publication and interruption tests](../../daemon/internal/server/canvas_transfer_test.go)
