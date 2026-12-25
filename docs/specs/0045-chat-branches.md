# Conversation branches

Artifact-Version: 1
Status: Implemented
Review: User-specified behavior pending upstream review.

## Intent

Revisit a question without losing later answers or replaying changes.

## Contract

The selected path supplies model history. Regeneration branches before the question, a switch selects the last descendant of a sibling and never runs a tool. Session logs retain parent links and a persisted leaf. Canvas sidecars send only active turns to the runner and retain inactive turns beside them. Unversioned linear histories infer parents in order. Closing preserves history. New chat archives the drawer tree under a fresh sidecar ID and resets the active drawer to an independent root. Each thread permits 300 turns across all branches. Unanswered questions are excluded from SDK switch targets. Automatic writes are disabled on replay.

## Plan

Use the SDK session tree for global conversations and revision-checked sidecars for canvas conversations. Share branch selection and controls in Flutter.

## Verification

Regenerate an early turn and restore both paths after restart. Reject stale branches and duplicate replay identifiers. Check touch switching and IME composition.

## Evidence

[Session history](../../agent/src/conversation-tree.test.mjs) and [shared controls](../../app/test/chat_core_test.dart).
