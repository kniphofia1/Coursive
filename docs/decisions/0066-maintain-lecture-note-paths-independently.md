# Maintain lecture note paths independently

## Status

Accepted

Class: architecture

## Context and Problem Statement

The lecture manifest offers portable readers a list of note paths. Note Markdown and its front matter carry the recoverable content and identity. Rebuilding the entire manifest from one device's SQLite index during a note save can erase references to materials still in transit.

## Decision Drivers

Preserve independent paths and fields during partial sync. Keep Markdown editable when the optional index is unavailable. Reflect file moves in both affected lecture directories.

## Considered Options

- Rebuild the complete lecture manifest after each note edit.
- Update the paths owned by the completed note operation.
- Require the lecture manifest to succeed as part of the Markdown transaction.

## Decision Outcome

The note writer commits Markdown and SQLite through the file journal. It then updates only the paths belonging to that note. Text edits leave an existing path entry and the manifest's modification time intact. Cross-lecture moves withdraw the old path and register the new one. Saving a note can initialize a missing manifest from the indexed lecture. A withdrawal leaves a missing manifest alone.

The manifest list is optional for note recovery. A malformed or unavailable list leaves the complete Markdown available to the reader and reindexer.

## Pros and Cons of the Options

Rebuilding every field can replace peer metadata with a partial local view. Requiring a manifest commit would block note capture when an adjacent file is unusable. Updating the affected paths limits publication and preserves independent paths. A crash after the note commit or an unreadable manifest can leave the optional list stale.

## Links

- [Note persistence](../../daemon/internal/courses/notes.go)
- [Lecture manifest](../../daemon/internal/courses/lecture_manifest.go)
- [Note storage regressions](../../daemon/internal/library/note_files_test.go)
