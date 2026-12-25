# Reuse verified versions for local folder synchronization

## Status

Superseded by [0135](0135-folder-idle-receipts.md)

Class: architecture

## Context and Problem Statement

A local exchange can change independently of the app. An editor can replace a working file, a peer can publish a manifest, and a file replication tool can deliver or damage an object separately. A five-second discovery loop needs to detect all three without repeatedly copying the working library.

## Decision Drivers

Keep discovery independent of save notifications. Preserve object repair, device clock semantics, publication order, and the content check before replacing a working file. Keep the exchange readable by existing peers.

## Considered Options

- Read and hash every file on each poll.
- Poll only device manifests and rely on application save notifications.
- Compare metadata against the last converged round and keep verified versions in private device storage.

## Decision Outcome

Use the third option for real local folders. Keep the idle baseline in memory. Record the working set and peer versions observed during transfer, incorporating only verified installations and this device's publications. A restart requires a round. Pending work, incomplete transfers and manual operations bypass the idle check.

Persist a disposable, checksummed cache scoped to the target, library format and directory identities. Reuse a digest only for a matching file identity, size, modification time and change time. Require a full read on a miss or an unreliable version. Graph validation receipts cover structural inputs and retain the material constraints checked on each projection. Changes to validation semantics require a cache version bump.

A digest can identify a file without making its path immutable. Stage and verify bytes before publishing, parsing an uncopied index or making a conflict backup. Keep the destination content check and the final installation guard independent of the cache.

## Pros and Cons of the Options

Full reads detect corruption independently of filesystem metadata but scale with total library bytes. Manifest polling is cheap but misses direct edits and isolated object damage. Version checks still scale with file count and rely on the filesystem reporting reliable changes. They bound ordinary content reads to changed or required files and preserve recovery after losing the cache.

## Links

- [Full-library exchange](../specs/0023-course-folder-sync.md)
- [Verification and repair tests](../../daemon/internal/datasync/folder_cache_test.go)
- [Idle and incremental benchmarks](../../daemon/internal/datasync/folder_performance_test.go)
