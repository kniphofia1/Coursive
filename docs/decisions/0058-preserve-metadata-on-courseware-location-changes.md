# Preserve metadata on courseware location changes

## Status

Accepted

Class: architecture

## Context and Problem Statement

The lecture manifest and the batch receipt carry the complete courseware metadata record. Different writers own parts of that record. Organizing a file needs to update its display name, path history and the Markdown address inside a moved parse directory.

## Decision Drivers

Preserve fields from other writers, keep existing links and refuse to undo over later edits.

## Considered Options

- Rebuild the record from the typed courseware view.
- Update the owned fields of the stored JSON object in place.
- Split extensions into their own envelope and migrate stored metadata and receipts.

## Decision Outcome

Organizing edits only the owned fields. The typed view serves readers and the manifest and receipt retain opaque fields, including fields nested in the parse object. Undo restores the original receipt record with a former-path alias for links created after the move.

Undo compares complete metadata after applying the receipt's JSON encoding. Indentation from rebuilding the index leaves the batch eligible for undo. Changes to known or unknown field values still conflict.

## Pros and Cons of the Options

Rebuilding the record loses data the typed reader does not interpret. An extension envelope would require coordinating all writers and migrating old records. Editing raw fields preserves their values and precision. The conflict check remains conservative about key order and other external rewrites.

## Links

- [Courseware metadata mutations](../../daemon/internal/courses/courseware_metadata.go)
- [Batch and reindex regression](../../daemon/internal/library/course_files_test.go)
- [Course material tools](../specs/0036-course-material-tools.md)
