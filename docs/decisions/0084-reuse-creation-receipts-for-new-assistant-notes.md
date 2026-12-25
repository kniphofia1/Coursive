# Reuse creation receipts for new assistant notes

## Status

Accepted

Class: architecture

## Context and Problem Statement

A new note could commit before the assistant saved its result, just as a quiz could. The ordinary note route assigns a fresh ID when one is not supplied. A retry of the original card could therefore create a separate file.

## Decision Drivers

Keep one record and retry protocol for newly created notes and quizzes. Preserve the user's note edits, titles and deletions. Use the existing library transaction and avoid changing the ordinary editor or its undo.

## Considered Options

- Treat matching content or filenames as a previous creation.
- Use stable identities and receipts from the earlier quiz work.

## Decision Outcome

The library writes versioned records in `creation-receipts/note/` and `creation-receipts/quiz/`. The normalized creation request has a digest, and the resource ID comes from the kind and operation card. For a new note, the existing writer publishes the Markdown and the receipt before committing the index. Both files share the mirror journal. Retry returns the current indexed note and keeps solo edits or a rename. A completed receipt with a missing note does not create a replacement. An indexed note or a file with the same stable suffix in the target directory blocks a replacement while its receipt is unavailable.

The agent stages either kind of operation before requesting the write. It uses a common status and retry path. The repair does not infer identity for old cards that lack a creation receipt. Existing note edits and undo still use their title and body preconditions.

## Pros and Cons of the Options

Content and titles identify neither independent notes nor a renamed original. Receipts travel with personal backups and stay outside course-only export. The write path checks for an unindexed file in the expected notes directory. An incoming file moved to another directory may need reindexing before it is visible to this check.

## Links

- [Creation receipt format](../../daemon/internal/courses/creation_receipts.go)
- [Note creation tests](../../daemon/internal/library/note_operations_test.go)
- [HTTP tests](../../daemon/internal/server/creation_operations_test.go)
