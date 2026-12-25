# Own assets in native Spaces

## Status
Accepted
Class: architecture

## Context and Problem Statement

Projected ownership leaves each reader responsible for reconstructing container identity. Moving a canvas across owners also changes the meaning of paths in its history.

## Decision Drivers

Offline replicas must converge, portable paths must survive platform changes and a failed conversion must leave readable originals.

## Considered Options

- Maintain a projection across multiple layouts indefinitely.
- Convert once in an isolated shadow and store explicit ownership.

## Decision Outcome

A verified shadow becomes the active Space tree. Opaque logical identities survive the switch. A separate upgrade reader owns the old layout and records external aliases. This supersedes [0117](0117-space-projection.md).

The assistant uses an in-memory session tree and checkpoints it through the daemon. This keeps branch history, attachment retention and replication on the same set of revisioned records. A second writable session directory would allow an imported chat to disappear on restart or a deleted chat to return from another device.

## Pros and Cons of the Options

Projection avoids staging space but extends every new storage feature across several layouts. A shadow requires temporary disk capacity and an activation barrier. It permits independent validation before activation and confines compatibility work to a single boundary.

## Links

- [Native Space storage](../specs/0049-native-spaces.md)
- [Library switch](../specs/0050-library-switch.md)
