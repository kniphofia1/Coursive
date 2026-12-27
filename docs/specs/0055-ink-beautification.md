# Native handwriting cleanup

Artifact-Version: 1
Status: Implemented

## Intent

Students tidy selected pen strokes in place, continue writing during recognition and recover original samples with one undo.

## Contract

Only explicit consent permits sending a selection crop, surrounding view and nearby titles and terms. Bind both images to the flushed revision and recheck the live selection before upload. The reader can suggest glyphs only for authorized strokes. Each glyph requires explicit ownership, high confidence and matching local geometry. Preserve ambiguous marks, missing glyphs and spatial derivations as pressure samples. A cancelled job, stale selection, invalid ownership or edit lock prevents publication. Local cleanup runs without sending images.

One history entry replaces the chosen ink. Every generated path is editable, retains its layer, paper space, brush, colour and nominal width and can be erased independently. Views and exports consume the same samples. Retain legacy group metadata for compatibility while its source is intact. It has no effect on rendering or hit testing.

## Plan

Validate region types and stroke partitions in the assistant and client. Fit authorized single-line glyphs from bundled centerlines. Use local smoothing and anchored shape fitting elsewhere. Record a bounded failure category and optional HTTP status for failed vision calls.

## Verification

Exercise all three spaces, undo, erasure, changed snapshots, structural mismatch, offline operation, export and redacted errors. Inspect real-font renders and run the shared gates and client suites.

## Evidence

[Client contract tests](../../app/test/ink_beautify_test.dart), [selection integration](../../app/test/study_selection_tools_test.dart) and [reader contract tests](../../agent/src/ink-beautify.test.mjs) cover the [native ink decision](../decisions/0142-native-ink-cleanup.md). The [canvas contract](0020-multimodal-canvas-agent.md) defines the consent and job boundary.
