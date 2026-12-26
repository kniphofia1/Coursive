# Reversible handwriting review

Artifact-Version: 1
Status: Approved

## Intent

Students explicitly choose when to review handwriting, compare it with their source and correct transcription errors. Writing works throughout inference.

## Contract

A run requires consent to send a crop of the selected pen strokes, a surrounding view and a short excerpt. The model may disambiguate glyphs only. A proposal partitions authorized IDs by location. Ambiguous marks stay raw. The student reviews risky signs, indices and uncertain text before committing. Local presentation changes never submit a run.

Version 10 stores optional groups on existing layers in source coordinates. Each independently editable group owns one semantic block and disjoint source IDs. The pen samples remain authoritative. Conflicting results, cancellation, missing fonts and invalid responses preserve the source. Applying a preview is one undoable edit. Compare, export and restore leave the original samples available.

## Plan

Use the canvas run, vision, projection and history interfaces. Validate references at publication. Resolve fonts by stable ID and verify pinned bytes before registering them. Reuse the canvas presentation for export.

## Verification

Round-trip all three spaces, exercise concurrent edits, undo and erasure, reject malformed model output and verify offline cache fallback. Compare exports against source bounds. Run the shared gates and all three client suites.

## Evidence

The [canvas contract](0020-multimodal-canvas-agent.md) defines the existing consent and job boundary. [Document coordinates](../decisions/0140-document-coordinate-spaces.md) define the projection boundary.
