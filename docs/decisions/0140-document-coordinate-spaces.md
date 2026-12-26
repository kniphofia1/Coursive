# Bind study annotations to source coordinates

## Status
Proposed
Class: architecture

## Context and Problem Statement

A document appears in several readers. Viewport positions and zoom levels differ. An annotation must identify the same content in each reader and after editing a card.

## Decision Drivers

Preserve source fidelity, layer controls, reviewed edits and existing documents. Avoid guesses when a scroll offset or a quotation is ambiguous.

## Considered Options

- Rewrite stored world coordinates after each viewport change.
- Store the source location once and project it into each viewport.

## Decision Outcome

Store the selection in a typed locator and ink in its source coordinate space. A layer controls visibility and editing independently. Resolve a remote target on demand. Keep ambiguous historical coordinates in world space.

## Pros and Cons of the Options

World coordinates make one canvas inexpensive to paint but lose the relationship with a scrolled page. Source coordinates require an inverse transform during input and explicit page geometry during export. Multiple views can then share an annotation without rounding each other's points.

## Links

[Document contract](../specs/draft-canvas-document-surfaces.md) and [canvas transfer](0139-canvas-transfer-publication.md).
