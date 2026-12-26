# Closing the source recovery prompt on macOS

Artifact-Version: 1

## Executive summary

A desktop client closed while dismissing a video recovery failure after the screen unlocked. The native accessibility bridge crashed during a tree update. The widget test checked the message and result but never exercised the native bridge. Keep this interaction on the player or card and check the route as well as the outcome.

## Summary

A source limited access to a transcript-only recording. The player kept the download indicator active behind a modal file prompt. Closing the prompt replaced both the route and the underlying controls. The transcript survived, and reopening the library restored the desktop sync host.

## Timeline

A signed-in retry returned a cooldown after the Mac unlocked. During dismissal the client exited with a segmentation fault. Matching Flutter engine symbols placed the top frame in the accessibility bridge. Earlier file-picker tests and isolated Flutter tests had completed normally.

## Root cause

The failing frame was the parent lookup in `AccessibilityBridge::CreateRemoveReparentedNodesUpdate`. During native semantics reconciliation a child node had no parent where the bridge expected one. The report cannot identify the affected node or establish that unlocking was necessary. The app exposed this transition by putting a second route over a changing player for an ordinary source failure.

## Guardrails

The [recovery widget tests](../../app/test/video_recovery_test.dart) require both player and card failures to stop the spinner, stay on the same route and keep a local file choice. They enable semantics after failure, dismiss the controls and retry. A release check on macOS also needs native input after focus changes, because widget tests do not run the desktop accessibility bridge.
