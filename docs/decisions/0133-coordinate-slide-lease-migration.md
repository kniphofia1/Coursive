# Coordinate migration of per-lecture slide leases

## Status

Proposed

Class: architecture

## Context and Problem Statement

The library root retains one empty lease file per lecture touched by a slide operation. A process can have the old file open while another participant opens a newly created path. Unlinking an idle-looking file or switching directories independently can therefore give two publishers distinct locks for one lecture.

## Decision Drivers

Keep mixed-version publication and startup recovery mutually exclusive, preserve concurrency across lectures, and bound the number of permanent entries.

## Considered Options

- Retain the existing paths indefinitely.
- Move each lease to a hidden subdirectory on first use.
- Introduce a fixed number of lock stripes inside a private directory at a coordinated format transition.

## Decision Outcome

Keep the current protocol until a format transition can exclude old writers. Propose a fixed set of stripes chosen from the existing lecture digest. All publishers, removals and recovery must agree on the stripe. A transitional writer acquires both the old lock and the stripe in that order, releasing both on contention. Retire old files only under exclusive offline maintenance once older clients can no longer open that library for writing. A format contract must define that exclusion and its rollback conditions before implementation.

## Pros and Cons of the Options

Retaining the paths is compatible but grows with the library. Moving live lock files allows a second inode and leaves the total unbounded. Stripes bound storage at the cost of occasional false contention between distinct lectures. Dual acquisition preserves compatibility but cannot bound storage during transition.

## Links

- [Slide publication](0062-settle-slide-download-publication.md)
- [Journal recovery](0053-recover-journal-owned-courseware-staging.md)
- [Worker death and recovery tests](../../daemon/internal/library/slide_process_test.go)
