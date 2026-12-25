# Publish courseware downloads through the library

## Status

Accepted

Class: architecture

## Context and Problem Statement

Source courseware uses the shared downloader's resumable part files. The library owns registered originals, parse versions and historical addresses. A downloader can report success from a local cache while the job caller overwrites metadata or leaves the file and lecture manifest out of agreement.

## Decision Drivers

Keep the original, index and manifest in agreement. Preserve complete local files, partial transfers, parse metadata and existing links through retries and reconciliation.

## Considered Options

- Merge metadata in the job after a download reaches its destination.
- Give courseware a separate downloader that writes into library transactions.
- Let the shared downloader hand completed bytes to the library for publication.

## Decision Outcome

The library resolves the registered path for a source lecture and filename. A historical address can point to the file's current placement within that course. The library reserves that destination within the running daemon, then releases its write mutex for network transfer. The existing downloader calls back with either a completed part or an existing original. The library rechecks placement and commits through its existing file journal and SQLite transaction. A retry preserves the asset's metadata and creation time. A cache hit skips the transfer and skips a write when the index and manifest projection already match. A failed commit returns a completed ranged transfer to its part path.

## Pros and Cons of the Options

A metadata merge after download leaves a cross-file commit gap and puts historical path rules in the job scheduler. A dedicated downloader duplicates transport and resume logic. The handoff retains one download engine and one publication journal. Identity remains path based for source courseware, and a former address remains reserved for its registered asset. If a destination changes during transfer, the job returns a retryable conflict and preserves its partial file at the original planned location.

## Links

- [Library download publication](../../daemon/internal/courses/courseware_download.go)
- [Shared download engine](../../daemon/internal/dl/engine.go)
- [Course material transactions](0044-course-material-tools-use-daemon-transactions.md)
- [Courseware version binding](0052-bind-courseware-parses-to-input-versions.md)
