# Require original versions for current courseware evidence

## Status

Accepted

Class: architecture

## Context and Problem Statement

Some courseware parse records predate input digests. A search or screenshot could pair a passage from such a result with the hash of a replaced original. Users may still have reading links to the old Markdown.

## Decision Drivers

Require provenance for current evidence, preserve historical files and keep the existing opt-in scope of automatic parsing.

## Considered Options

- Attach the current file digest to all existing parses once.
- Re-parse all old results in the background.
- Keep historical results readable and verify them on an explicit parse request.

## Decision Outcome

Current search, screenshot matching, contextual reads and fresh exports require the recorded parse input digest to match the original. The original and the historical Markdown remain readable. The lecture text API reports a version conflict with the existing re-parse action as the recovery path. An explicit parse request may refresh an unverified result. This intent lives in the local job record, so a queued request or retry can survive restart. The upload-triggered job does not opt existing historical results into verification.

## Pros and Cons of the Options

Recording a digest later is cheap and cannot establish which bytes were parsed. Background re-parsing obtains provenance at the cost of extra external requests and disk use. An explicit request preserves the user's timing and the app's automatic parsing scope. Historical results are temporarily unavailable as current evidence until that request completes.

## Links

- [Versioned parse publication](0052-bind-courseware-parses-to-input-versions.md)
- [Lesson study contract](../specs/0035-lesson-study.md)
- [Courseware version check](../../daemon/internal/courses/courseware.go)
