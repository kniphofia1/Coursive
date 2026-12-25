# Settle courseware removal through the file journal

## Status

Accepted

Class: architecture

## Context and Problem Statement

Single-file removal, whole-lecture removal and clearing derived parse results all change the same courseware inventory. Failure between file removal and the index commit can leave the original or a parsed tree missing while the lecture manifest still lists it.

## Decision Drivers

Use one removal path. Keep the lecture inventory coherent under error and process exit. Preserve independently occupied paths and avoid copying large originals or parsed trees.

## Considered Options

- Remove the files before updating their metadata and compensate if the index rejects the write.
- Withdraw the metadata first and delete the files afterward using each caller's cleanup rules.
- Move the affected entries into one owned directory and settle them through the file journal.

## Decision Outcome

The library selects registered paths within the lecture. It moves the requested originals and derived trees to a private directory on the same volume, using vacant destinations. The journal records the moves and the previous manifest. SQLite's commit marker determines whether recovery restores the old state or removes the directory. An independent file at a restore path and the staged original are both retained. A repeated rollback can retire an absent scratch directory once the original path has been restored.

Clearing parse results preserves the registered originals and removes only the fields owned by parsing. The public deletion routes use their existing selection and confirmation rules. The returned byte count follows successful scratch cleanup.

## Pros and Cons of the Options

Removing files first leaves no pre-image for rollback. Removing metadata first permits reindex to see leftover material. Journaled moves retain the bytes without a second complete copy and recover through the existing transaction marker. Derived directories require a filesystem that supports moving to a vacant name without replacement. A conflict leaves files in the owned directory for recovery.

## Links

- [Courseware removal](../../daemon/internal/courses/courseware_remove.go)
- [Removal and recovery regressions](../../daemon/internal/library/courseware_remove_test.go)
- [Journal-owned staging](0053-recover-journal-owned-courseware-staging.md)
- [Exclusive file moves](0056-use-exclusive-renames-for-journaled-files.md)
