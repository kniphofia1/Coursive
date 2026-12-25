# Retry retained rollbacks from library reindex

## Status

Accepted
Class: bug-fix

## Context and Problem Statement

An interrupted file transaction can leave two versions of a course file when the rollback encounters an occupied path. A student needs to find the retained files and finish recovery without editing the internal journal.

## Decision Drivers

Preserve independent edits and every unresolved operation. Keep automatic sync and ordinary library writes independent of conflicts awaiting the student's decision.

## Considered Options

- Require support to inspect and clear the private journal.
- Retry all retained rollbacks during background indexing.
- Retry retained rollbacks from the explicit library reindex action.

## Decision Outcome

Keep one conflict record per journal token and identify the batch when there is one. The explicit reindex action retries retained rollbacks and shows the paths that still need a decision. Once the student has saved a copy of a conflicting version and freed the original path, the next retry can restore the retained version to that vacant path.

## Pros and Cons of the Options

Support-only repair requires access to private library files. Retrying in the background would change files while a student is comparing versions. The explicit action uses the same consistency checks as crash recovery and leaves file placement choices with the student. A student may need to move a file in their file manager before retrying.

## Links

- [Course material contract](../specs/0036-course-material-tools.md)
- [Exclusive journal moves](0056-use-exclusive-renames-for-journaled-files.md)
- [Library repair](../../daemon/internal/courses/mirror_repair.go)
