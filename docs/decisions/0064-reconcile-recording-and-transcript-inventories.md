# Reconcile recording and transcript inventories with local files

## Status

Accepted

Class: architecture

## Context and Problem Statement

Synchronizing a recording or transcript deletion changes the files and the portable lecture list. SQLite can retain the deleted asset or continue serving derived subtitle and search rows. A local transcript edit also changes the lecture list along with the SRT and Markdown files.

## Decision Drivers

Use the portable inventory and actual files together. Protect the last complete index while synchronization is in progress. Keep lecture-level learning state when local media are removed.

## Considered Options

- Preserve all indexed media rows as long as the lecture exists.
- Delete indexed rows whenever any registered file is missing.
- Withdraw indexed media after a complete inventory and the local filesystem agree.

## Decision Outcome

Transcript edits publish SRT, Markdown and the lecture manifest with the existing file journal. The SQLite token covers the asset and searchable segments. A blocked manifest leaves the earlier files and rows intact. Reindex reads the exact SRT in the indexed lecture directory. When the manifest declares that SRT, known byte length and cue count verify the input before its asset and segments are indexed together. A readable legacy SRT can still supply segments.

A valid, explicit file list can withdraw a recording asset when its local file is absent. Transcript withdrawal requires an existing asset or derived segments, no transcript declaration, and absence of all registered paths and the standard SRT and Markdown files. Reindex only writes the SQLite projection. Playback position and bookmarks belong to the lecture.

## Pros and Cons of the Options

Preserving all media rows leaves phantom downloads and old search results. Treating every missing file as deletion removes useful state during a partial arrival. Waiting for both signals leaves the last known complete index available while the transfer settles. The existing transport schedules reindex when library files arrive or are deleted.

## Links

- [Lecture reindex](../../daemon/internal/courses/adopt.go)
- [Transcript publication and indexing](../../daemon/internal/courses/transcript.go)
- [Transcript boundary regressions](../../daemon/internal/library/transcript_storage_test.go)
- [Folder sync regressions](../../daemon/internal/server/folder_integration_test.go)
