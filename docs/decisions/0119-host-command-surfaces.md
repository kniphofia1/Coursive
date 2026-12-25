# Keep canvas controls independent of installed packages

## Status
Proposed
Class: architecture

## Context and Problem Statement

A growing collection of extensions competes with drawing and navigation for space on touch screens. An overlay can also obscure the learner's work before they choose to use it.

## Decision Drivers

Keep touch targets stable, make commands reachable without a keyboard and preserve existing permission checks.

## Considered Options

- Give each registered action or overlay a permanent position.
- Group actions by intent on host surfaces and open overlays on demand.

## Decision Outcome

Choose host surfaces. The host can preserve the same controls at every installation size. Touch and keyboard users share one command panel. Individual plugins retain their own execution and permission rules.

Imports go through **+**, contextual actions through a selection or context menu, and other commands through **…** or Cmd/Ctrl+K. Overlays start hidden and open below the canvas controls when the learner picks one.

## Pros and Cons of the Options

- Permanent controls expose actions immediately but move other targets as packages load.
- Grouped actions take an extra tap and keep the drawing area predictable.

## Links

[Canvas architecture](../architecture.md)
