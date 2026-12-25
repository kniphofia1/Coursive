# Reconcile synchronized timeline removal

## Status

Accepted

Class: architecture

## Context and Problem Statement

The timeline outline and the portable lecture manifest can arrive separately. A temporary absence of the outline file is indistinguishable from a deletion until the manifest also records the removal.

## Decision Drivers

Keep the last usable outline during partial delivery. Make explicit removal converge across devices. Preserve lecture metadata that other material writers own.

## Considered Options

- Clear the chapter index as soon as the outline file is absent.
- Clear chapters when the manifest field is explicitly empty and the outline file is absent.
- Persist an independent removal record for each outline.

## Decision Outcome

The timeline writer publishes the outline and the manifest field in the chapter index's file journal transaction. A present field containing an empty string records removal. An omitted or null field expresses no decision. A general manifest refresh can record a present outline and otherwise preserves the existing field.

The reindexer only clears chapters when an active lecture's manifest records removal and its outline file is absent. Legacy outline files with usable chapters can still restore the index.

## Pros and Cons of the Options

File absence alone could remove chapters during an interrupted transfer. The manifest already travels with the outline, so the two checks cover partial delivery without a separate removal record. Devices may retain the last usable chapters until both changes arrive.

## Links

- [Timeline publication and reindex](../../daemon/internal/courses/timeline.go)
- [Lecture manifest](../../daemon/internal/courses/lecture_manifest.go)
- [Folder sync regression](../../daemon/internal/server/folder_integration_test.go)
