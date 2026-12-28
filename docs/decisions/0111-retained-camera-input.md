# Publish canvas camera changes at display cadence

## Status

Accepted
Class: architecture

## Context and Problem Statement

Input samples can arrive between paints. A subsequent pointer needs the most recent inverse camera transform even when the world is still showing the previous frame.

## Decision Drivers

Keep focus stable across devices, interrupt animated navigation at contact, and preserve the mounted contents of a bounded world.

## Considered Options

- Publish after every sample.
- Accumulate a target in a separate queue and update the document on the next frame.
- Update the document's device-local camera immediately and coalesce scene notifications.

## Decision Outcome

The camera controller applies each input to the current double-precision camera and publishes at most once per scheduled frame. The scene changes its world transform independently of the surrounding workspace. When cards enter or leave the buffered viewport, the scene refreshes the bounded world. Raw finger pans on Android and iOS supply velocity for decay. When a pinch leaves one finger on the screen, tracking restarts at that finger’s current position. Wheel and trackpad input preserve platform momentum.

## Pros and Cons of the Options

Immediate publication repeats work within one frame. Queued targets require a second source of coordinates for hit testing. Coalescing publication keeps a single target and requires cancellation of pending callbacks and motion when the scene closes.

## Links

- [Camera controller](../../app/lib/features/study_canvas/canvas_camera_motion.dart)
- [Camera input and cancellation tests](../../app/test/canvas_camera_controller_test.dart)
- [Pinch handoff and stylus takeover tests](../../app/test/canvas_tablet_sequence_test.dart)
- [Gesture ownership](0040-pen-writing-and-uniform-card-transforms.md)
