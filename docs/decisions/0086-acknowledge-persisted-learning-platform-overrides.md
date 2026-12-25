# Acknowledge persisted learning-platform overrides

## Status

Accepted

Class: architecture

## Context and Problem Statement

Learning-platform completion, visibility and links are local choices backed by `lms.json`. If the file could not be replaced, the routes still announced the change. Opening the same workspace after a restart returned the old values.

## Decision Drivers

User changes need a durable acknowledgement. Assignment reads and source refreshes share the service lock. The state file also contains a cache of provider data.

## Considered Options

- Keep the in-memory change and let a later cache write persist it.
- Roll back the affected local override if publishing the state file fails.

## Decision Outcome

The service publishes through the daemon's shared file writer. Under the service lock, the affected map is staged and restored if publication fails. The HTTP routes acknowledge the change and notify subscribers after publication. Cache updates that do not acknowledge a local override can still retain fresh provider data in memory after a failed save.

## Pros and Cons of the Options

A later cache save leaves the outcome of an explicit user action uncertain. Rolling back the local override keeps both views consistent and exposes a failure that the user can retry. The service holds its lock during local publication, including file sync.

## Links

- [Learning-platform state service](../../daemon/internal/lms/lms.go)
- [Shared file writer](../../daemon/internal/vault/filecommit/file.go)
- [HTTP regressions](../../daemon/internal/server/lms_done_test.go)
