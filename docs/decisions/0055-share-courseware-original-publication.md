# Share courseware original publication

## Status

Accepted

Class: architecture

## Context and Problem Statement

Manual upload accepts a bounded body and allocates a vacant filename. Its original file, index row and lecture manifest must describe the same successful operation. The source downloader has the same publication requirement and a different staging lifetime.

## Decision Drivers

Keep one original publisher and one recovery journal. Preserve occupied and historical names, the upload size limit, download checkpoints and independent changes to existing files.

## Considered Options

- Compensate for a rejected index write by removing the newly uploaded path.
- Share the original publisher while giving each input its own recovery registry.
- Reuse the original publisher and register owned upload scratch in the same publication journal.

## Decision Outcome

Upload streams a bounded body into a reserved, private directory beside its destination. The library allocates a vacant name and preserves the original display name. It passes the closed file to the publisher shared with source downloads. The journal records the move and manifest write before the SQLite transaction commits. On rollback it uses the streamed content hash to verify that the moved original is still the upload's file. A conflict preserves the surviving file and journal.

The same stage lifecycle covers uploads and parses. Recovery checks the lease for the stage's operation before touching it. The reader accepts the earlier parse journal field and normalizes it to the current stage field. Uploaded scratch belongs to the journal and can be reclaimed after process exit. Download checkpoints retain their resumable lifetime.

## Pros and Cons of the Options

Ad hoc deletion cannot establish file ownership after a crash. Independent registries would require reconciliation with the publication journal. The shared publisher preserves one commit and rollback order. Uploads remain serialized within a library while accepting the request body. Process-exit recovery has the durability boundary described in the stage decision.

## Links

- [Original publisher](../../daemon/internal/courses/courseware_original.go)
- [Upload staging](../../daemon/internal/courses/courseware_upload.go)
- [Journal-owned courseware staging](0053-recover-journal-owned-courseware-staging.md)
- [Downloaded originals](0054-publish-courseware-downloads-through-the-library.md)
