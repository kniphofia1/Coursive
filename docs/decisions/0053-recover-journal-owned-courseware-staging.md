# Recover journal-owned courseware staging

## Status

Accepted

Class: architecture

## Context and Problem Statement

Courseware parsing makes a private input copy and keeps intermediate output beside the original so the finished directory can be moved into place. An interrupted daemon can leave both artifacts on disk. A directory name or modification time cannot establish whether its writer is still running.

## Decision Drivers

Recover through one transaction record. Reclaim nothing while its cooperating owner is still active. Keep temporary state out of library synchronization and preserve original files and published citations.

## Considered Options

- Scan for old directories by name and modification time.
- Maintain a separate registry of stage directories and their owners.
- Register the stage in the publication journal and hold a library-scoped operating-system file lock while using it.

## Decision Outcome

The parser records its reserved directory in the existing mirror journal before creating it. The same journal records the directory move and manifest change. Recovery acquires the parser lock and rereads the journal before acting. It settles publication before deleting the registered stage and retires the record last. A rollback may safely repeat after the disposable directory has already been removed. An unresolved file conflict retains the journal and any remaining stage.

## Pros and Cons of the Options

An age cutoff cannot protect a slow or suspended parser. A separate registry requires reconciling two records around publication. The shared journal preserves one record per operation and keeps recovery ordered. The lock limits each library to one simultaneous parser and relies on filesystem support for the platform lock. Recovery preserves staging directories that lack a journal. The recovery contract covers process exit. Durability across system power loss belongs to the broader file-publication contract.

## Links

- [Stage ownership and recovery](../../daemon/internal/courses/courseware_stage.go)
- [Input versions and output publication](0052-bind-courseware-parses-to-input-versions.md)
- [Apple flock manual](https://developer.apple.com/library/archive/documentation/System/Conceptual/ManPages_iPhoneOS/man2/flock.2.html)
- [Linux flock manual](https://man7.org/linux/man-pages/man2/flock.2.html)
- [Microsoft LockFileEx reference](https://learn.microsoft.com/en-us/windows/win32/api/fileapi/nf-fileapi-lockfileex)
