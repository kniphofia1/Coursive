# Project space ownership over stable asset IDs

## Status
Superseded by [0126](0126-native-spaces.md)
Class: architecture

## Context and Problem Statement

Course folders and standalone notebooks carry durable links across devices. An empty library also needs an owner for new work.

## Decision Drivers

Preserve links and rollback, avoid copying media, and keep course grants bounded.

## Considered Options

- Move all assets under new space directories.
- Project ownership from existing identities and store exceptions.

## Decision Outcome

Use the projection. Personal owns unbound work. Course spaces use namespaced course IDs. A single atomic metadata update redirects a whole collection on dissolution. Legacy readers see the original structure.

## Pros and Cons of the Options

- Moving files simplifies traversal but breaks relative paths on partially synchronized devices.
- Projection keeps recovery cheap but requires resolving ownership when listing assets. Legacy clients cannot display overrides.

## Links

[Ownership contract](../specs/0043-space-ownership.md)
