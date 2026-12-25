# Stage a library before adopting its identity

## Status

Accepted

Class: architecture

## Context and Problem Statement

Each fresh installation creates a personal space. Its local identity differs from an existing replica. A manual marker edit would make unrelated files appear to share an ancestor. A connection can also disappear while an initial transfer is still in progress.

## Decision Drivers

Preserve local writes and deletion history, support offline archives and bound the authority of an invitation. An open canvas must keep its local view while a remote save arrives.

## Considered Options

- Rewrite the marker and merge in place.
- Clear the destination before downloading.
- Validate a sibling library and use the existing runtime switch.

## Decision Outcome

Use a sibling. Stage immutable objects and verify the resulting graph before requesting a client flush. Recheck automatic admission after the old generation drains. Move the original to a sibling and activate the staged library with its own baseline. Keep the original on disk. Recover the original on startup if the second move never completed.

Use the same causal manifests over each transport. An invitation contains a short-lived code and a pinned certificate digest. The receiving daemon exchanges the code over pinned TLS and seals the credential. Keep file versions local. Use short-lived directory hints for consecutive canvas saves and verify destination revisions at install. After index refresh, publish affected identities so the reader can retain the current view.

An authenticated wakeup can carry the newest small append to a single canvas. Verify the preceding head and the complete resulting manifest against their digests. Only create previously absent content-addressed parts under a matching, existing owner. Publish change records last and refresh the affected canvas. Leave the cursor, baseline and outbox untouched until the regular round completes. A missing, stale or unsupported append falls back to that same round. This bounds memory to one optional notification per namespace and keeps mutable files and deletions on the ordinary conflict path.

## Pros and Cons of the Options

An in-place change requires less disk space but loses the original ancestry. Clearing a library destroys the fallback on interruption. A sibling consumes temporary space and requires a writable parent. It gives each generation exclusive use of its own index and preserves a complete recovery copy.

## Links

- [Replication contract](../specs/0051-replication-v5.md)
- [Cloud replica](0131-cloud-replica.md)
- [Local verification](0134-local-folder-verification.md)
- [Live study](../specs/draft-live-study.md)
