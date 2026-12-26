# Delayed canvas refresh after a pause

Artifact-Version: 1

## Executive summary

A verified edit could take several seconds to appear after the author paused. One isolated reproduction took almost fifteen seconds. All twelve test edits arrived with their original bytes.

## Summary

A sequence of short edits masked a race. On a busy library, a replica could begin its normal merge while another replica published a receipt. The next save could then incur the retry delay intended for an unsuccessful transfer.

## Timeline

Visible updates slowed down after a pause in a three-device check. A second run used an isolated library, eight device manifests and a physical receiver. A save landed just as the receiver cancelled its next change request. During reconciliation a peer updated its manifest between the listing and the corresponding read. The receiver reported a changed remote and waited ten seconds to try again.

## Root cause

The first request allowed the host to finish its twenty-second long poll, but a follow-up request cancelled after eight seconds. Premature reconciliation increased the chance of a head changing during a read. The reader rejected every change to the listed revision, including a single successor already available for independent confirmation.

## Guardrails

[The follow-up poll test](../../daemon/internal/datasync/inline_test.go) checks that a held request has time to complete under the existing one-minute sequence limit. [The manifest race test](../../daemon/internal/datasync/head_advance_test.go) permits a pinned reader to extend its private round only if the body matches the returned tag and a fresh delta proves that exact manifest was the only change. A second writer, a different tag or an unchanged cursor still breaks the round. The journal advances only after ordinary validation and reconciliation succeed.

## Switching writers

A second reproduction involved a receiver that had just edited the same canvas. The next peer head contained both the receiver's original immutable parts and a new change. Rejecting the entire append on the first known path put a full reconciliation ahead of the visible edit. A device test reproduced the delay without the UI.

[The writer handoff regression](../../daemon/internal/datasync/inline_test.go) checks that repeated parts match the baseline and the on-disk bytes before creating any new files. A missing, modified or deleted part sends the whole operation back to reconciliation. The original file remains in place and the cursor still waits for a verified round.
