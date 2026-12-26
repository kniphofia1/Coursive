# Unified study anchors and canvas clients

Artifact-Version: 1
Status: Draft

## Intent

A learner can follow a quoted passage to a definition, source or exercise and return to the original view. The same coordinates travel through a reviewed assistant proposal. Existing v9 documents and links remain readable.

## Contract

- A source card owns its optional anchor_links. Each link has an id, a source and target Locator, a relation (define, evidence, drill, expand or compare) and a one-line preview. A locator identifies a card and optionally a canvas. Text offsets are half-open UTF-16 ranges. PDF pages are one-based with an optional normalized rectangle. Media uses milliseconds. Quiz items are zero-based. A changed text match requires a unique exact quote. Never silently choose among ambiguous matches.
- Backlinks are derived. Existing passage asides project into the graph without persisting duplicate annotations. An unknown field on an anchor survives a save. A missing target never grants access.
- Card, scoped term and quiz links complement existing canvas, lecture, slide and file links. Ambiguous unqualified identities fail closed. The application resolves links locally, without interpreting an ID as a file.
- A desk client uses existing grants, source receipts, approval, status and undo rules. It can request transcription without a retained video, bind a course, read a bounded set of pages, propose a term and link, or create a sourced quiz. Disconnected stdio initialization does not start the desktop app.
- A preview does not change the viewport. Following a link records the source view. Back restores the most recent view. A term can be read in a drawer or pinned next to the source.

## Approval boundary

[Spec 0052](0052-tool-registry.md) governs the public registry. This branch proposes an additive change to the existing `propose` tool, keeping the four scoped and 34 app tool names. The app, portable plugin and MCP share [one schema](../../agent/src/tool-registry/propose.json) for `link_anchor` and `upsert_term_card`. The branch updates the snapshot, digest and [review tests](../../daemon/internal/server/desk_anchor_actions_test.go) together. Maintainer approval is pending. Adding tools for batch materials, binding and transcription or changing quiz types stays outside this revision.

Anchor links and scoped terms require document version 9. The app upgrades older draft payloads on export. The daemon rejects new writes with those fields below v9. Some v9 clients predate anchors, so ordinary saves retain omitted metadata on surviving cards of the same type. A reviewed undo can still remove the link.

## Plan

Introduce the wire types and URI resolver, then the reviewed tools and plugin, then the navigation UI.

## Verification

Run the locator and legacy annotation fixtures, space resolution and v9 exchange tests, both desk client suites, protocol snapshots, plugin smoke test and compact navigation widgets. Check staged governance gates per commit.

## Evidence

See the [version checks](../../daemon/internal/canvas/anchor_graph_test.go), [graph tests](../../app/test/anchor_graph_test.dart) and [resolver tests](../../daemon/internal/spaces/anchor_links_test.go).

## Integration notes

An eight-page batch reads one original snapshot. Each requested page yields its own proof. A search passage reports a page only when the matched block identifies a single page. A transcript starting at zero milliseconds retains that coordinate. Discovery alone never creates source tokens.

A short answer or flashcard reveals its reference points before the learner chooses a self-assessment. The existing attempt format records that choice. A desk request for a local transcript cannot keep video, adopt a regular job, or change to a download at approval. See the [device queue decision](../decisions/0129-local-transcript-jobs.md).

For a portable setup, follow the [Antigravity package instructions](../../agent/antigravity/README.md). The bridge can list tools while offline. App authorization remains necessary for library operations.

A link preview leaves the current viewport alone. The existing ten-entry evidence history stores the source position, selection and zoom. A term drawer can move its existing card beside the source as an undoable edit. The optional mastery switch reads progress only after it is turned on and resets on document replacement.

See the [navigation tests](../../app/test/anchor_navigation_test.dart), [proposal tests](../../daemon/internal/server/desk_anchor_actions_test.go) and [portable bridge test](../../agent/scripts/package-antigravity.test.mjs).
