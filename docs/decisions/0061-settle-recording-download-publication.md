# Settle recording download publication through the file journal

## Status

Accepted

Class: architecture

## Context and Problem Statement

A completed recording is playable from its path, registered in SQLite, and listed in the portable lecture manifest. Download state is local to a device. Segment offsets are only meaningful with the corresponding partial payload.

## Decision Drivers

Keep one recoverable publication protocol for downloaded originals. Reuse existing recordings and completed range transfers without copying large payloads. Keep stale resume offsets out of backup and sync.

## Considered Options

- Publish the recording immediately and refresh the index and manifest afterward.
- Copy the entire recording into a separate publish area.
- Let the downloader hand off the closed part and reuse the library's journal and exclusive move.

## Decision Outcome

The library reserves the recording destination while the downloader transfers bytes. Publication uses the same file handoff as courseware and settles the move, lecture manifest, asset and media metadata through the SQLite commit token. A nonempty destination that appears during a transfer causes a conflict. Entering through the cache preserves the recorded stream and can backfill a missing registration. The downloader removes its range checkpoint after publication succeeds.

The downloader reads saved segment offsets only when the opened part has the full expected length. It removes stale offsets before growing the part or restarting its contents. Backup and sync share the exclusion of both payload and checkpoint files.

## Pros and Cons of the Options

Independent publication can expose a file with incomplete metadata. Copying multiplies storage use and I/O. Reusing the part protects completed range transfers from a rejected commit without touching a separately occupied path. The temporary recording used during transcription stays owned by the downloader.

## Links

- [Recording publication](../../daemon/internal/courses/lecture_video_download.go)
- [Recording publication regressions](../../daemon/internal/library/lecture_video_download_test.go)
- [Range download checks](../../daemon/internal/dl/engine_test.go)
- [Backup and sync data set](../specs/0014-data-sync-and-backup.md)
