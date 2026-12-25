# 0116 — Pass the active selection to plugin actions

## Status

Proposed
Class: architecture

The [selection contract](../specs/0042-learning-selections-and-plugin-services.md) is implemented. Upstream approval is pending.

## Context and Problem Statement

A word selected on a page, in a note or in a timed cue needs a stable way back to the source. A plugin that receives an entire reader model could retain unrelated text and file locations.

## Decision Drivers

Minimize disclosure, preserve UTF-16 offsets across hosts, support offline providers and keep protocol 1 sources usable.

## Considered Options

- Hand each action a reader-specific model.
- Let plugins read the whole source from a reference.
- Send a bounded tagged selection with source-specific coordinates.

## Decision Outcome

Use a closed tagged value and keep source lookup and write authorization in the host. Slots declare presentation mode. Versioned services and optional capabilities negotiate execution separately. A new field that changes what a plugin can read needs explicit review across the three validators.

## Pros and Cons of the Options

- Reader models expose geometry conveniently but couple plugin versions to widget state.
- Resolving references avoids copying selected text but requires broader access and can race edits.
- A snapshot preserves the quotation and limits exposure. The host pays for validation and must check for stale ranges on return.

## Links

- [Selection and service contract](../specs/0042-learning-selections-and-plugin-services.md)
- [Plugin API compatibility](0035-plugin-api-versions-and-deprecation.md)
