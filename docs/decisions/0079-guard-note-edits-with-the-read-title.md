# Guard note edits with the read title

## Status

Accepted

Class: architecture

## Context and Problem Statement

The note save command could compare the original body and overwrite a title changed on another device. A pending assistant edit or its reversal could restore the previous title even when the user only approved a body change.

## Decision Drivers

Protect title changes through the same daemon check that protects the body. Keep file and index publication together and preserve current note clients.

## Considered Options

- Keep the body check and fetch the title immediately before a write.
- Include the title in the existing guarded write.

## Decision Outcome

Guarded note saves accept an optional expected title and compare it against the current Markdown front matter within the existing note write lock. A conflict leaves both the file and its index untouched. The note editor sends the title and body from the same acknowledged save. Canvas body edits and outline refreshes carry the current title from their pre-save read. Assistant revisions and their undo carry the captured title. Historical assistant revisions carry the same unchanged title in their payload and use it as the expected title.

## Pros and Cons of the Options

The fetch alone leaves a race before the save. The additional precondition closes that race for the application and assistant entry points. Clients supplying only a body precondition retain their previous behavior.

## Links

- [Guarded note writes](../../daemon/internal/courses/notes.go)
- [Real file and index regression](../../daemon/internal/library/outline_note_test.go)
- [Assistant operation regression](../../agent/src/workspace-writes.test.mjs)
