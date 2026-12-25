# Reconcile synchronized slide inventories with remote listings

## Status

Accepted

Class: architecture

## Context and Problem Statement

A device can open a lecture online before another device synchronizes its slide files. The portable slide inventory records local frames and their times. The index on each device can also contain remote addresses for frames it has opened online.

## Decision Drivers

Play synchronized frames locally as soon as they are available. Keep remote fallbacks that still refer to the indexed frame. Keep old image paths readable by notes and canvases.

## Considered Options

- Import the slide inventory only into an empty index.
- Replace all slide rows with the synchronized inventory.
- Reconcile the local paths for each declared directory with the existing remote listing.

## Decision Outcome

The library validates the portable index and resolves frames within its declared directory. Each frame needs a declared time in seconds, including when that time is zero. A missing or empty image does not receive a local path. A malformed or ambiguous inventory leaves the index unchanged. The SQLite transaction updates the directory asset and its local paths together. Remote addresses for the same frame number and time survive. A retimed frame discards the earlier address for that position. Independently indexed directories keep their paths.

When an explicit lecture file list withdraws a previously indexed directory and its sidecar is absent, the index retires that directory and retains eligible remote rows. The reindexer leaves image files on disk.

## Pros and Cons of the Options

Importing into an empty index leaves warm devices dependent on their remote cache. Replacing all rows discards usable fallback addresses. Reconciliation needs both the portable inventory and the existing rows. It keeps remote addresses device-local and avoids inferring one from a filename.

## Links

- [Library reindex](../../daemon/internal/courses/adopt.go)
- [SQLite reconciliation](../../daemon/internal/store/slide_inventory.go)
- [Folder sync and HTTP playback regression](../../daemon/internal/server/folder_integration_test.go)
- [Slide download publication](0062-settle-slide-download-publication.md)
