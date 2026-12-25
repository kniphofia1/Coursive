# Keep storage, interaction and rendering under one owner each

## Status
Accepted
Class: architecture

## Context and Problem Statement

The library assembles the runtime. Putting domain operations there couples every reader to course recovery and export. Sharing a widget name across hosts also leaves divergence when each caller supplies the entire message row.

## Decision Drivers

A directory must identify the same content on every device. A stroke must stay local to its editing transaction. A library switch must release every activity writer and media reader before the active directory changes.

## Considered Options

- A shared library implementation and a single private widget state.
- Domain services with explicit query ports and independent document, input, presentation and persistence lifetimes.

## Decision Outcome

The daemon assembles vault, spaces, canvas, courses and export in dependency order. Canvas requests course metadata through a query interface. Space and canvas directory names freeze a portable creation title and a deterministic identity suffix. Display edits preserve paths. File integrity and synchronization still use the entire digest.

Each mounted canvas owns one workspace. Its controllers share the document and a viewport transform. Transient ink and scene changes notify painters directly. Chat adapters read a session and supply commands to the shared message renderer. Activity reporting captures the generation API, freezes and drains its queue before media release.

The export renderer positions an invisible Unicode layer from the same text layout as the visible tiles. Original document text requires extracted page coordinates. Pressure strokes stay vector paths.

## Pros and Cons of the Options

Explicit dependencies add wiring and a mapping step for paired conversation turns. They let the dependency checks, widget tests and document extraction checks observe each boundary independently.

## Links

- [Native Space storage](../specs/0049-native-spaces.md)
- [Library switch](../specs/0050-library-switch.md)
- [Native ownership](0126-native-spaces.md)
