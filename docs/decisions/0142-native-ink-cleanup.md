# Commit handwriting cleanup as document strokes

## Status

Accepted
Class: architecture

## Context and Problem Statement

A student expects the pen, eraser, lasso, paper reader and exporter to operate on identical paths. A presentation bound to several source samples changes the meaning of a hit.

## Decision Drivers

Keep pressure and coordinates, protect uncertain symbols and avoid platform font dependencies. Preserve compatibility with version 10 documents.

## Considered Options

Render a separate transcription, trace glyph outlines or sample licensed centerlines and refine the remaining original strokes.

## Decision Outcome

Use native strokes and the existing undo journal. A model can assign IDs and suggest glyphs. Local checks decide which centerlines fit. Other marks keep their spatial relationships. Existing presentation metadata remains a compatibility concern only.

## Pros and Cons of the Options

Transcription offers text correction but splits rendering and hit testing. Outlines preserve typography but create double contours. Centerlines take extra asset space and conservative checks can skip legitimate rewrites. They preserve the stroke editing model and need no remote font cache. Undo history bounds the lifetime of original samples.

## Links

[Superseded presentation decision](0141-source-bound-ink-presentation.md), [cleanup contract](../specs/0055-ink-beautification.md), [coordinate spaces](0140-document-coordinate-spaces.md) and [data sources and licenses](../../third_party/handwriting.md).
