# Own the lecture manifest in the library

## Status

Accepted

Class: architecture

## Context and Problem Statement

The library writes the same portable lecture inventory when importing a recording, opening a streamed lecture for the first time, or refreshing files after a local edit or download. Reindex consumes the inventory to rebuild SQLite. Parallel refreshes and independent serializers can publish mismatched content.

## Decision Drivers

Keep one file inventory contract. Preserve extension data and stop an incomplete refresh from replacing the last readable file. Keep public entry points for existing job and library callers.

## Considered Options

- Keep separate serializers and rely on atomic file replacement.
- Share the inventory projection and serialize publication through the library's existing mirror lock.
- Move all recording and slide download state into the courseware transaction protocol.

## Decision Outcome

The library defines the `coursive/lecture@1` manifest and file entry. Imports, initial canvases, refreshes, file transactions and reindex use that definition. The file list is projected from the local index and each entry retains opaque payloads inside `meta`. Refresh overlays its fields onto a copy of the existing manifest and leaves unowned top-level fields intact. A read error or incompatible identity prevents replacement. A missing file can be initialized.

Lecture directory assignment and manifest publication use the mirror lock. If a caller already owns the lock, it invokes the locked implementation. Canvas first use follows the same lock order as confirmed sync conflict resolution and rechecks whether the indexed lecture already owns a directory. It initializes the manifest if a download has prepared the directory without publishing one. Import preparation writes a private staging directory before publication. Courseware mutations still settle through their existing journal.

## Pros and Cons of the Options

Atomic file replacement alone only prevents partial bytes. A shared projection and lock also prevent stale local refreshes and remove duplicate field definitions. Downloaded video and slide registration still have their existing lifecycle. Moving them into the transaction protocol would also change job recovery and retry.

## Links

- [Lecture manifest](../../daemon/internal/courses/lecture_manifest.go)
- [Refresh regressions](../../daemon/internal/library/lecture_manifest_test.go)
- [Course material tools](../specs/0036-course-material-tools.md)
