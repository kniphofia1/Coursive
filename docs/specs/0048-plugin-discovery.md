# Offline plugin discovery

Artifact-Version: 1
Status: Implemented
Review: User-defined catalog and product description pending upstream review.

## Intent

Explain eight types of extensions before the learner has an account, a network connection or an assistant runtime.

## Contract

The [gallery](../../app/assets/plugin_previews/index.json) holds inert example data. Its detail pages explain placement, behavior, permissions and illustrative package shapes. An example has no download address or authority. Installation is available only through a matching bundled or verified listing. Native sources and host plugins occupy independent namespaces. The platform result and permission review are authoritative. A missing renderer leaves summary, payload and anchors available for export. Core examples are institution and platform neutral. A matching installed third-party package can show its catalog origin without granting install authority. Android native compatibility depends on the local runtime.

## Plan

Load the gallery independently of provider discovery. Discover lists real packages. Sources groups refresh, catalog management and offline examples. In examples, learners can opt in to compare matching packages. Resolve each action against the current source market or assistant catalog and invoke the existing installer. See the [marketplace](0025-plugin-marketplace.md) and [plugin architecture](../plugin-fabric.md).

## Verification

Open all example details offline. Check an unsupported source with a colliding host ID. Verify consent and enablement, then disable and remove a renderer and compare the complete exported object.

## Evidence

[Gallery tests](../../app/test/plugin_gallery_test.dart), [source consent](../../app/test/source_market_test.dart), [card fallback](../../app/test/study_plugin_objects_test.dart) and [process integration](../../agent/scripts/review-lab-e2e.mjs).
