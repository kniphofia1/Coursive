# Keep transcript execution policy with the device job

## Status
Proposed
Class: architecture

## Context and Problem Statement

A learner approves a desk request to transcribe a recording locally without saving a new video. When the learner takes control of the queue, the desk loses permission to undo that work. Inferring the execution mode from ownership would send the resumed job through the ordinary media and ASR pipeline.

## Decision Drivers

A pause, restart or revoked grant must preserve the approved handling of media. Existing user jobs must retain their behavior. A conflicting request must leave the earlier task alone.

## Considered Options

- Infer the execution mode from the current desk owner.
- Encode a new kind of transcript job with an independent queue identity.
- Persist a local transcription flag separately on the existing device job.

## Decision Outcome

Store local_transcript in the device queue and set it when inserting the job. Resume and progress writes retain the flag. The desk owner continues to control cancellation, undo and automatic transfer limits. A regular task for the same lecture cannot satisfy a local-only request. An explicit new regular request after completion can return to the ordinary processing mode.

The daemon passes only stream bytes to the decoder. Recognition uses the local pool. A private temporary directory holds the audio for one attempt. Existing transcripts and pre-existing video files remain under the learner's control.

## Pros and Cons of the Options

Inferring the mode saves one field but loses the restriction when the learner takes over. A distinct queue identity could let two jobs publish to the same destination. A separate flag needs one additive device migration and keeps the existing conflict check, job ID and status interface. Older binaries cannot enforce this flag. Cancel or complete pending local-only work before downgrading.

## Links

- [Local speech recognition](../specs/0009-local-asr-models.md)
- [External canvas bridge](../specs/0041-external-mcp-canvas-and-material-bridge.md)
- [Device migration test](../../daemon/internal/store/store_test.go)
- [Queue policy tests](../../daemon/internal/jobs/desk_transcript_test.go)
