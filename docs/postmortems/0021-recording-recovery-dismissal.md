# Closing a recording prompt on macOS

Artifact-Version: 1

## Executive summary

A macOS player exited during a source recovery failure. The accessibility tree could lose a parent as the player became visible again. A collapsed volume slider still contributed an overlay outside its clipped bounds.

## Summary

After a source limited access, closing a file prompt crashed the desktop client. The transcript survived. Keeping recovery errors on the player reduced route changes, but the crash recurred with the new controls in an isolated library.

## Timeline

The first crash followed screen unlock and dismissal. A second occurred on the next recovery click. Both symbolicated to the parent lookup in the Flutter accessibility bridge. We traced the node IDs and child IDs sent by a release build with synthetic media. Dismissing the source confirmation produced a disconnected node before any download took place. The native tree retained the dismissed dialog.

## Root cause

A Material slider keeps a value indicator in an overlay even when its control is clipped to zero width. In the failing transition the native bridge rejected an update containing a node outside the traversal tree. A subsequent parent lookup in `AccessibilityBridge::CreateRemoveReparentedNodesUpdate` can then fail. The same transition with the collapsed slider unmounted produced a connected tree. Closing, retrying, and choosing a local clip all kept the player alive.

## Guardrails

Mount the slider only when it has room for an interactive control, including the first expansion frame. The [volume regression](../../app/test/recording_volume_test.dart) exercises collapse, expansion, adjustment and mute. The [recovery tests](../../app/test/video_recovery_test.dart) exercise retry, dismissal and cancellation. On macOS, enable accessibility while the source prompt is visible, dismiss it and confirm the native tree exposes the player before retrying. Repeat with the player already visible when accessibility starts.
