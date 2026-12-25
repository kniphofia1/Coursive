# Separate chat attachments from published materials

## Status
Proposed
Class: architecture

## Context and Problem Statement

Pasted documents need durable references across devices and should remain private to a chat until a learner publishes them.

## Decision Drivers

Keep logs portable, prevent accidental imports and retain published work after a chat is removed.

## Considered Options

- Put every paste in the materials browser.
- Address private blobs by digest and publish independent assets on demand.

## Decision Outcome

Choose content addressing. Canvas uploads stay under their canvas. Library references bind a root and digest. Model requests hydrate the selected files in memory. Garbage collection runs only after a successful exchange.

Chat privacy limits publication in the app. It provides no encryption against the sync provider. Like personal notes, eligible files in `agent/attachments` and private canvas copies are stored as raw bytes in the configured sync folder or WebDAV account. NAS operators and anyone with storage access can read them. Only connection credentials use Seal. Draft references and the collection clock remain local. Canvas bundle export excludes private copies and their chat references. Explicitly placed or saved assets have independent lifetimes.

Removing a message attachment appends a run-specific detach record to the SDK log or saves the revised canvas sidecar. Removing a draft first saves its remaining references. Authenticated DELETE on `/api/attachments/{sha256}` checks local references before unlinking. A canvas query restricts deletion to its private pool and checks all its sidecars. A live reference returns 409. Explicit removal can propagate to peers before offline edits arrive. Automatic collection applies only to the global pool after clean sync, at most twice daily per running service, with a seven-day grace period. A read failure defers the sweep and issues a warning.

## Pros and Cons of the Options

- Immediate import simplifies cleanup but clutters the collection.
- Private staging needs reference scans and a waiting period. Disconnected devices retain orphans longer.

## Links

[Attachment lifecycle](../specs/0046-chat-attachments.md)
