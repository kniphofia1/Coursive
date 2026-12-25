# Publish generated outlines against the read version

## Status

Accepted

Class: architecture

## Context and Problem Statement

Generating an outline can take minutes. The player then replaced the current outline. An assistant confirmation compared the current outline in a separate request before replacing it. Both paths could overwrite later work.

## Decision Drivers

Protect the titled chapters and portable outline across generation, approval and undo. Keep the existing index, text file and manifest transaction. Preserve ordinary and plug-in writes.

## Considered Options

- Read the outline again in every client before writing.
- Verify the expected outline in the daemon's replacement transaction.

## Decision Outcome

Generation, approval and player undo send the exact chapters they are based on to a guarded endpoint. An empty list represents an initially empty outline. The daemon locks the mirror, checks the current portable text under the existing whole-second format, then checks exact indexed chapters in the replacement transaction. A conflict preserves the index and file. It also protects an external edit until reindex incorporates it. The player guards undo with the canonical chapters returned by the save. Stored assistant cards can still supply their original chapter snapshot.

## Pros and Cons of the Options

A client read cannot protect a later write. A guarded endpoint makes the comparison authoritative and fails closed when connected to an older daemon. A changed outline requires a fresh read before generation or approval can proceed.

## Links

- [Journaled timeline writes](../../daemon/internal/courses/timeline.go)
- [Confirmed timeline HTTP regression](../../daemon/internal/server/timeline_confirmation_test.go)
- [Assistant card regression](../../agent/src/workspace-writes.test.mjs)
