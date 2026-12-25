# Separate local indexing receipts from replica baselines

## Status
Accepted
Class: architecture

## Context and Problem Statement

A device can move between exchanges of one v5 library. A missing file at a fresh destination does not prove deletion. A crash after local publication can leave course readers stale even while file hashes already agree.

## Decision Drivers

Keep offline changes and existing Space IDs. Retry local indexing after restart. Keep media hashing and remote I/O outside publication locks. A remote that accepts conflicting creates cannot safely elect a bootstrap.

## Considered Options

- Keep one baseline per library and rebuild all indexes after every download.
- Treat each connection as new and discard its clocks at disconnect.
- Scope the causal baseline to the library and destination. Persist local file receipts independently of that destination.

## Decision Outcome

Derive a stable destination key from the transport, collection and account or the local folder identity. Omit passwords, SAF listener ports and tokens. Retain old baselines for rollback. Import a legacy baseline only when the persisted connection entries match. Validate the migration receipt against the destination.

Record paths that were installed or removed. Resolve their entity IDs against the earlier and current graphs, reuse unchanged structural data and run the shared graph checks. A retry reads the current contents so that a subsequent edit takes precedence. Restore and legacy receipts without a path list retain the repair path.

Check the exchange marker before local publication and before writing a device manifest. Verify conditional creation on disposable names. A server without a safe publication primitive receives separate verified archives.

## Pros and Cons of the Options

One baseline uses less disk space and conflates unrelated histories. Starting over discards observed deletes on returning to a destination. Scoped baselines retain those clocks and require extra metadata per destination. The additional marker reads cost two small requests per established round. The archive fallback consumes extra storage and cannot receive peer edits.

## Links

- [Replication contract](../specs/0051-replication-v5.md)
- [Incremental rebuild comparison](../../daemon/internal/library/index_changes_test.go)
- [Publication checks](../../daemon/internal/datasync/dav_publication_test.go)
