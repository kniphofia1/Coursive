# Resume cloud sync from verified device heads

## Status
Accepted
Class: architecture

## Context and Problem Statement

A cloud endpoint needs to wake a sleeping replica and resume after an interrupted transfer. Each v5 device already publishes a manifest containing the causal frontier. A cursor by itself cannot reconstruct the state of peers that have been quiet since a restart.

## Decision Drivers

Retain the existing checks for library identity, connection generation, mapping and object hashes. Keep the read-only connection probe. Avoid downloading unchanged media to test for existence. Acknowledging our own write must never skip a concurrent peer.

## Considered Options

- List and fetch every device manifest and object on each poll.
- Publish a second event log containing every edit.
- Coalesce updates by device and store a verified manifest set with each acknowledged cursor.

## Decision Outcome

Use conditional metadata writes and immutable content-addressed objects. A namespace serializes metadata publication, records the last revision per device and wakes waiting requests. The local prototype uses one process with a private filesystem root.

A receipt contains the observed cursor and the manifests it describes. A client can advance across its own successful conditional write only if the preceding server cursor equals the observed one. The next pull fetches concurrent revisions. Persist the receipt and clear the corresponding outbox in one device database transaction after local installation, indexing and publication. Keep the causal baseline and the pending local edits independent of this optimization.

## Pros and Cons of the Options

Always listing is simple and expensive for large libraries. An edit log adds retention and replay rules. Coalescing keeps server metadata proportional to the device count. Each client pays for local copies of unchanged manifests. The prototype exposes plaintext to its owner and reserves an explicit protocol field for later key management.

## Links

- [Replication contract](../specs/0051-replication-v5.md)
- [Replica receipts](0130-replica-receipts.md)
- [Running the prototype](../../daemon/cmd/coursive-cloud/README.md)
- [Restart, wakeup and conditional write tests](../../daemon/internal/datasync/cloud_delta_test.go)
