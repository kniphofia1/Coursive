# Use exclusive renames for journaled files

## Status

Accepted

Class: architecture

## Context and Problem Statement

Courseware publication and course-material transactions move complete regular files and may need to move them back. A hard link protects a destination from replacement but requires filesystem support for links. A separate existence check followed by an ordinary rename leaves room for a concurrent writer.

## Decision Drivers

Claim a vacant destination atomically. Preserve an independently occupied name during publication and rollback. Keep directory resolution inside the library root and retain recovery of older link-based journal entries.

## Considered Options

- Keep hard-link publication and use a regular rename for rollback.
- Fall back to an existence check followed by a regular rename.
- Prefer native exclusive rename and fall back to the existing exclusive hard link for regular files.

## Decision Outcome

`filecommit.MoveNew` opens both parents through the retained root, then moves the file by its leaf names. macOS uses `RENAME_EXCL`, Linux and Android use `RENAME_NOREPLACE`, and Windows requests `FileRenameInformation` with replacement disabled. If the exclusive rename operation is unavailable, an exclusive link followed by unlink remains safe against an occupied destination. A filesystem with neither operation returns an error. The library classifies a newly occupied path as a conflict on both the forward move and the rollback.

Recovery still handles an interrupted link-based move with both names present and referring to the same file. Directory moves and the journal's SQLite commit marker retain their existing behavior.

## Pros and Cons of the Options

Exclusive rename performs the move in one operation on filesystems that support it and avoids requiring hard links there. Exclusive links retain support on older filesystems at the cost of one additional recovery state. The availability of either operation depends on the mounted filesystem. A check followed by a replacement-capable rename would sacrifice the protection against a competing writer.

## Links

- [Rooted move implementation](../../daemon/internal/vault/filecommit/move.go)
- [macOS rename flags](https://raw.githubusercontent.com/apple-oss-distributions/xnu/main/bsd/man/man2/rename.2)
- [Linux renameat2 contract](https://man7.org/linux/man-pages/man2/rename.2.html)
- [Windows FILE_RENAME_INFORMATION contract](https://learn.microsoft.com/en-us/windows-hardware/drivers/ddi/ntifs/ns-ntifs-_file_rename_information)
- [Shared courseware original publication](0055-share-courseware-original-publication.md)
