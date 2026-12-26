# Addressed study content and document ink

Artifact-Version: 1
Status: Draft

## Intent

Students and authorized tools can refer to the same part of a lesson, annotate a moving page and edit a teaching draft. A student retains control of the source, its permissions and its revision.

## Contract

A Coursive address represents a canvas and an optional locator. A locator identifies the object and the selection in source coordinates. Resolve external destinations at navigation time under the destination's own access rules. A remote reference never authorizes an edit or proves evidence. Missing and ambiguous destinations remain recoverable. Preserve legacy addresses and unknown metadata.

Document version 10 separates logical layers from coordinates. Reading an older document leaves ambiguous ink at its recorded world position. A normalized PDF point can be outside the crop in the page margin. A Markdown point belongs to an unscaled paper surface. View changes preserve stored points and pressure. Exports preserve the source file and annotations made by other applications.

Handouts use verified sources, bounded side-by-side worked examples and reviewed widgets. A shortcut can be removed permanently. Conversation summaries retain their source topic and require a deliberate user action. Existing approval, plugin, undo and evidence checks apply across clients.

## Plan

Extend the document codecs and address contracts. Use the same geometry for painting and input. Route references, formatting and assistant actions through the study workspace. Validate the draft before staging and the document before publication.

## Verification

Round-trip historic and current documents, exercise scroll and zoom, audit offline exports and dangling references, and verify rejected proposals leave no draft. Check keyboard and touch input and run the isolated library and three client suites.

## Evidence

[Canvas summary isolation](../../daemon/internal/server/canvas_summary_test.go) and [registry lifetime tests](../../app/test/canvas_action_registry_test.dart) cover the existing workspace boundary.
