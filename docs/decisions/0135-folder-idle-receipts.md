# Resume verified folder discovery and rotate object checks

## Status

Accepted

Class: architecture

## Context and Problem Statement

Checking every object every five seconds scales with the number of distinct contents, even when no files change. A complete transfer on startup also republishes local state unnecessarily. External edits can preserve length and modification time, and a directory timestamp alone cannot detect them.

## Decision Drivers

Keep discovery independent of save events, detect silent damage within a bounded sweep, and keep publication, conflict recovery and installation safe after cache loss.

## Considered Options

- Retain an in-memory baseline and stat every object.
- Rely on directory changes and device manifests alone.
- Restore a verified private receipt and rotate content checks between transfers.

## Decision Outcome

Use the third option under the [local discovery contract](../specs/0023-course-folder-sync.md#local-directory-discovery). Retain the digest, graph validation and destination guards of [0134](0134-local-folder-verification.md). Establish subsecond precision per volume because any one valid timestamp can fall on a second boundary. Enumerate Windows working file identities and change times by directory during discovery. Keep the transfer checks independent of sampling.

## Pros and Cons of the Options

Full polling minimizes detection delay but repeats the object walk. Directory checks alone miss writes to existing files. Rotating checks defer discovery of in-place damage in exchange for bounded warm object probes. A restart pays for a full metadata comparison and an incompatible cache costs a cold round.

## Links

- [Recovery and repair tests](../../daemon/internal/datasync/folder_recovery_test.go)
- [Discovery benchmarks](../../daemon/internal/datasync/folder_performance_test.go)
- [Windows directory information layout](https://learn.microsoft.com/windows/win32/api/winbase/ns-winbase-file_id_both_dir_info)
