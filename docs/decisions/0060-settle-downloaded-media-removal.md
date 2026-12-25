# Settle downloaded media removal through the file journal

## Status

Accepted

Class: architecture

## Context and Problem Statement

Removing a recording or slide download changes the local files and the lecture inventory. Slide rows also need to keep their streaming addresses. A worker may still own the checkpoint or be publishing a final job state when cancellation is requested.

## Decision Drivers

Reuse file recovery for originals, checkpoints and derived trees. Keep storage accounting accurate, preserve streaming fallback and respect existing deletion controls. Schedule a job only when its persisted state still permits it.

## Considered Options

- Delete the files immediately and refresh the index afterward.
- Withdraw metadata and delete through a separate cleanup queue.
- Use the owned stage and SQLite commit token for removal, with the job manager holding the worker boundary.

## Decision Outcome

Courseware and downloaded media use the same staged removal and settlement. The stage for media is beside the lecture files, using the reserved removal name and existing journal field. The journal records the previous manifest, including an absent first manifest. The SQLite token decides whether to restore the files and manifest or discard the owned stage. Clearing slide paths and removing asset records happen in the same transaction. Streaming URLs remain in the index. The byte count is returned after cleanup.

Removal from the download screen holds the job against scheduling while the worker exits and publishes its final state. The library screen and automatic recording cleanup use the same reservation and refuse active jobs. The scheduler checks the persisted job under its admission lock before starting a worker.

## Pros and Cons of the Options

Direct deletion cannot recover an original after a rejected commit. A new queue would duplicate recovery and require distinguishing independently created files from cleanup targets. The shared stage keeps a recoverable pre-image without copying large files. The storage volume must support exclusive moves for the selected files and trees.

## Links

- [Shared removal settlement](../../daemon/internal/courses/asset_removal.go)
- [Media removal regression](../../daemon/internal/library/lecture_media_remove_test.go)
- [Job removal reservation](../../daemon/internal/jobs/remove.go)
- [Download cancellation regression](../../daemon/internal/jobs/remove_test.go)
- [Courseware removal](0057-settle-courseware-removal-through-the-file-journal.md)
