# Settle slide download publication through the file journal

## Status

Accepted

Class: architecture

## Context and Problem Statement

A slide download publishes files, an ordered portable index and rows that keep remote fallback addresses. Player requests can fetch a remote listing concurrently. An existing image path can also be referenced outside the current slide listing.

## Decision Drivers

Keep file recovery with the library, preserve existing image paths, and allow independent lecture downloads to proceed concurrently. Preserve usable partial results and remote playback when an image cannot be transferred.

## Considered Options

- Write individual images in the visible folder and refresh both indexes after transfer.
- Copy the installed tree into a new complete tree and replace the old directory.
- Stage new images, reuse installed images in place and settle publication with the existing journal.

## Decision Outcome

A file lease owns the private stage for one lecture from reservation through settlement. The lease also excludes deletion of these slides, and recovery skips a stage with a live lease. Network transfers run outside the library mirror lock. Publication holds the lock, validates reused files and the existing index, and publishes a fresh directory or adds only new frames. The journal records every visible addition and the previous index and lecture manifest. SQLite records the slide rows, the asset and the commit token in one transaction.

The portable index names local frames and omits remote addresses. A partial result retains remote addresses in SQLite. An attempt with zero usable local frames leaves the installed state intact. The player seeds remote-only rows only if the lecture has no listing.

## Pros and Cons of the Options

Writing directly leaves partly installed files when indexing fails. Replacing a complete tree requires copying installed files or maintaining links for every previous reference. Staging the additions preserves installed paths and avoids copying cached images. Pausing or rejecting a publication discards uninstalled frames, so a retry may fetch those images again.

## Links

- [Slide publication](../../daemon/internal/courses/lecture_slide_download.go)
- [Slide publication and recovery regressions](../../daemon/internal/library/lecture_slide_download_test.go)
- [Downloaded media removal](0060-settle-downloaded-media-removal.md)
