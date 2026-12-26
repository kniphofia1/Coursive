# Canvas actions, navigation and local projections

Artifact-Version: 1
Status: Draft

## Intent

Keep selection, input ownership, linked cards and layout consistent across the Flutter client, the assistant and extensions. Allow large libraries to open while the local service connects. Preserve v5 files and historical links.

## Contract

The same action registry supplies a maximum of five primary actions, four optional menu groups and searchable commands. A write requires the originating canvas and revision. A plugin failure affects only that plugin. A drag retains its initial owner except for camera promotion and palm rejection.

A copy preserves the selection graph and remaps identities. A move commits the destination before removing a verified source. Interrupted moves may leave duplicates. They must retain the content. A section has one level of explicit members. References resolve to live content or report a missing target.

The disposable SQLite index serves filtered canvas pages without opening canvas files. A local display snapshot is scoped to a library and cannot authorize writes. New teaching widgets require a plan. Stored widgets remain readable. Assistant proposals retain the existing review and undo boundary.

## Plan

Index native publications and visits. Route input and rendering through the canvas. Connect the registry to history, navigation, graph transfers and semantic layout. Validate proposals at both ends.

## Verification

Exercise pages over 512 isolated notebooks, index repair, plugin replacement, delayed responses, pointer ownership, graph copy and interrupted writes. Run the repository gates and the Go, Flutter and Node suites. Use isolated libraries on devices.

## Evidence

[Canvas HTTP page benchmark](../../daemon/internal/server/canvas_summary_test.go)

[Graph transfer and inverse publication](../decisions/0139-canvas-transfer-publication.md), [keyboard, history and section tests](../../app/test/canvas_graph_test.dart), [registry projections](../../app/test/canvas_action_registry_test.dart), [offline dashboard](../../app/test/home_snapshot_test.dart), [reader continuity](../../app/benchmark/canvas_lod_test.dart) and [layout geometry](../../daemon/internal/canvas/layout_test.go).

An installed application may start from a display-only snapshot. Only a verified daemon session may read active documents, restore a tab that needs live service data, or accept writes. An unrecognized cache schema is ignored. A clipboard from a different library is rejected. A stale cross-document undo must preserve the newer edit.
