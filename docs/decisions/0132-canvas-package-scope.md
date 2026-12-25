# Identify canvas package scope and default to sharing learning results

## Status
Accepted
Class: feature

## Context and Problem Statement

A learner sending a worked solution can accidentally include an original document, course transcript or private conversation. A recipient opening a small notebook cannot infer whether files were intentionally omitted.

## Decision Drivers

Make sharing safe by default, give the owner a deliberate way to retain private study context and let existing readers open the same document structure.

## Considered Options

- Use a single media toggle.
- Give each scope an incompatible package schema.
- Record an explicit scope in the existing manifest and construct the shared document from allowed content.

## Decision Outcome

Use the third option. Sharing is intentionally lossy. Private copies and archives require an explicit choice. A reader can identify the selected scope without inferring intent from missing files. An older package has unspecified scope. The label describes intent and cannot certify that a learner's own notes contain no private material.

## Pros and Cons of the Options

A toggle is simple to explain but does not distinguish a share from a private notebook without video. Separate schemas make the distinction mandatory at the cost of rejecting readable documents. An additive field preserves compatibility, but older readers cannot present the scope and shared copies cannot reconstruct omitted material.

## Links

- [Canvas packages](../specs/0033-canvas-documents-and-pdf-ink.md#canvas-packages)
- [Media redaction and reconnection tests](../../daemon/internal/library/media_share_test.go)
