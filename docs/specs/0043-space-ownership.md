# Space ownership

Artifact-Version: 1
Contract-Revision: 2
Status: Implemented
Reviewed-By: WALKERKILLER, 2026-12-14
Approval: Changes requested in [PR 152](https://github.com/WALKERKILLER/Coursive/pull/152). Maintainer approval is pending.

## Intent

Open a writable personal library without account setup. Preserve course directories, notebook identities, conversation logs and sync paths.

## Contract

GET /api/spaces projects a permanent personal space and a course-capable space per course. Each has material roots, timeline materials, canvas IDs and conversation IDs. A timeline material points at its existing lecture assets, transcript, courseware and default canvas. A notebook's primary pack supplies its initial owner. A notebook move changes only ownership, retaining citations and linked packs.

POST /api/spaces/{id} accepts an action (impact, archive, trash, restore, dissolve, moveCanvas with canvasId, or moveMaterial with a relative path). Trash and dissolve require confirm after inspecting impact. Restoration reactivates the original identity. Dissolution redirects all four asset indexes to personal storage without renaming originals. Personal storage cannot be removed. Impact identifies linked canvases across pack boundaries. Legacy course context grants remain limited to the original course. Activation handles cannot read course or lecture routes. Only a course conversation can obtain the corresponding scoped transport.

The Materials shelf presents personal originals and independent notebooks as unfiled items. A course shows its owned notebooks alongside linked ones. A learner can move one personal file into an active course through the [material folder rules](0039-course-material-folders.md). The file keeps its name. A name collision fails without replacing either original. This operation leaves the ownership overlay and placed snapshots alone.

Global unified search accepts `folders=1` to include original filenames from the shelf. Canvas and course queries retain their existing scope.

A missing ownership directory or file is an empty overlay. Reads never create either. An invalid record returns HTTP 422. Restore the file from backup and retry. Only a missing endpoint (404) permits the legacy catalog fallback.

## Plan

Read the catalog and session headers in place. Persist explicit exceptions with one atomic replacement under the library. Use the existing folder API for writes. Never repair a malformed ownership record by dropping it.

## Verification

Exercise fresh and existing libraries, interrupted writes, repeated open, move, lifecycle transitions and scoped plugin access.

## Evidence

[Library tests](../../daemon/internal/library/spaces_test.go) and [plugin tests](../../agent/src/plugins.test.mjs).
