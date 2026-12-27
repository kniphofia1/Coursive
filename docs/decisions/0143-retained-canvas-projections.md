# Retain card faces and invalidate ink and links at their source

## Status

Accepted
Class: architecture

## Context and Problem Statement

Zooming changes the screen projection of a document. A reader can be expensive to lay out, and a pen lift can arrive while another page is scrolling. Reconstructing every reader or replaying the entire ink history makes interaction cost depend on unrelated content.

## Decision Drivers

Keep the same typography and scroll position while moving. Bound retained textures, preserve active editors and players, and keep hit testing consistent with drawing.

## Considered Options

Switch readers to summary widgets at scale thresholds, mount the entire document, or retain real faces inside a buffered spatial query and invalidate each presentation independently.

## Decision Outcome

The scene retains keyed card boundaries and applies the camera matrix to the world. The spatial index admits incoming cards and releases departed ones. Active content has explicit owners. A bounded image pool serves distant, inactive readers using captures of their rendered faces. The document owns append notifications for world ink and each paper. Structural changes still invalidate the complete projection. Curve controls live in world coordinates. Each text or annotation link layer listens only to the readers its endpoints depend on. The PDF input transform comes from the page hit at pen down.

## Pros and Cons of the Options

Summary widgets reduce painting but discard reading context and introduce layout transitions during navigation. Mounting everything avoids transitions but retains every document subtree. A buffered scene preserves resident readers at the cost of first layout when new material enters. Snapshot storage consumes additional memory, and an actively edited face needs its vector content. Local append notifications require separate coverage of saving, undo and structural edits.

## Links

[Document coordinate spaces](0140-document-coordinate-spaces.md), [canvas gesture contract](../specs/0034-canvas-gesture-and-uniform-scale.md), [interaction budgets](../../app/test/canvas_interaction_budget_test.dart), [ink isolation](../../app/test/canvas_ink_domains_test.dart) and [connection rendering](../../app/test/canvas_link_geometry_test.dart).
