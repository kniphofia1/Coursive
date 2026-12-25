# One tool registry and grounded built-in Skills

Artifact-Version: 1
Status: Approved
Approved-By: maintainer & co-founder explicit architecture approval (2026-12-18)

## Intent

Give every assistant surface the same evidence semantics and enforce its own grants.

## Contract

Project Pi, drawer, desk runs and external MCP from one registry. ExecutionContext carries identity, target, grant and receipt scope. Freeze the four scoped tools canvas_map, source_slice, locate and propose and all 34 app tool contracts. Keep external course vocabulary over Space metadata. Exclude settings mutation and file deletion. Expired leases invalidate bindings immediately. After authentication failure reconcile writes by pinned Space, canvas and request ID against receipts before any retry.

Daemon-verified reads issue StudyAnchor and source_token bound to the source revision. Validate tokens again in propose. Use half-open UTF-16 spans, integer milliseconds and one-based PDF pages end to end.

Only controlled built-ins supply the handout and socratic playbooks. Explicit selection and grants control staging. Preserve preference and style choices. Use standard reads and stage-only propose with supported citations, ordinary cards, edges and undo. Preserve historical text through [upgrade](0050-library-switch.md). Plugin execution requires v3 verification. Report incompatible directories without loading them.

Session adapters own runs, branching, approval status and operation deduplication. Shared chat surfaces own presentation and composer lifecycle.

## Plan

Snapshot public contracts, compare with daemon authorization and receipt rules, then route callers and load packaged playbooks.

## Verification

Compare schemas and authorization across surfaces. Exercise expired bindings, foreground drift, stale evidence, undo and unsupported plugins. Test remounting chat during a run and verify a single operation delivery.

## Evidence

[Public snapshot](../../agent/src/tool-registry/public.snapshot.json) and [daemon parity checks](../../daemon/internal/server/desk_policy_test.go) cover the scoped and app contracts. Run `node agent/scripts/generate-desk-policy.mjs` after policy edits.

[Skill tests](../../agent/src/builtin-skills.test.mjs) exercise preference migration and stage-only proposals. [Course evidence tests](../../daemon/internal/server/course_evidence_test.go) redeem a source in a draft and reject a token from another run. [Lease tests](../../agent/src/desk-app.test.mjs) cover expired bindings and receipt lookup.
