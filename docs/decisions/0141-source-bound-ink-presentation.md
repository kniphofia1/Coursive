# Store handwriting presentation separately from pen samples

## Status

Superseded by [0142](0142-native-ink-cleanup.md)
Class: architecture

## Context and Problem Statement

Transcribed handwriting has a different editing lifetime from its pressure samples. Both must follow the same document and remain individually reversible.

## Decision Drivers

Preserve provenance, avoid duplicate samples, keep local font changes independent of assistant availability and avoid a second transformation history.

## Considered Options

Replace strokes with cards, attach copies of rendered content to each stroke, or bind a presentation to a disjoint set of source IDs.

## Decision Outcome

Bind one independently editable block per group. Source bounds and layer follow the current stroke set. Projection uses the existing paper surface. Font IDs and text travel with the document, while font files and temporary comparisons stay on the device.

## Pros and Cons of the Options

Cards allow independent placement but lose pressure and paper attachment. Per-stroke payloads simplify lookup but multiply large strings and permit contradictory edits. Groups require reference checks on deletion and transfer but permit a single undo boundary and a lossless source view.

## Links

[Reversible handwriting review](../specs/0055-ink-beautification.md) and [document coordinate spaces](0140-document-coordinate-spaces.md).
