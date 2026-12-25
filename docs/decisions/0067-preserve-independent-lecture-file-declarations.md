# Preserve independent lecture file declarations

## Status

Accepted

Class: architecture

## Context and Problem Statement

The portable lecture manifest and its listed materials can arrive at different times. A recording, transcript or courseware edit that rebuilds the entire list from SQLite can erase entries that the local index has yet to discover.

## Decision Drivers

Keep unrelated declarations and extension fields. Preserve journal settlement for authored file changes. Treat an explicit empty list as a valid inventory.

## Considered Options

- Rebuild the file list from the local index after every mutation.
- Apply the operation's known file changes to the portable inventory.
- Delay all material changes until every listed file is indexed locally.

## Decision Outcome

Material transactions add, replace or withdraw exact kind and lecture-relative path pairs. A same-address replacement updates the owned fields and retains other entry fields. New addresses follow operation order and unrelated entries retain their positions relative to each other. A missing or null list takes its starting contents from the existing SQLite index. An explicit list governs its own contents, including an empty one.

Declaring an asset does not prove that it has arrived. Removing a concrete local file can withdraw its declaration before indexing. Transactions reject malformed or duplicate entries before publication. The file journal covers the manifest, changed files and indexed rows.

## Pros and Cons of the Options

A whole-list rebuild can discard independent declarations. Waiting for all assets would block normal offline and partial-media workflows. Targeted edits preserve the portable context while allowing an individual material to advance independently.

## Links

- [Lecture file inventory](../../daemon/internal/courses/lecture_file_inventory.go)
- [Lecture manifest](../../daemon/internal/courses/lecture_manifest.go)
- [Manifest regressions](../../daemon/internal/library/lecture_manifest_test.go)
