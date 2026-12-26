# Project canvas summaries at publication

## Status
Proposed

Class: architecture

## Context and Problem Statement

The home page needs a small, sorted window of notebook and lecture metadata. Reading every revision and draft under one library lock makes even a small page depend on the entire library.

## Decision Drivers

Canvas files remain authoritative. The index must survive restarts, support repair, and preserve visit ordering including legacy playback history.

## Considered Options

- Maintain a disposable SQLite projection on publication.
- Cache documents in the client.
- Read manifests in parallel on each request.

## Decision Outcome

Use the disposable library database. Project card counts from the committed document and reconcile changed files at library open or sync. Keep visit times in milliseconds for ordering. Query by pin, visit, modification time and stable ID. Index repair can replace rows from native files.

## Pros and Cons of the Options

SQLite adds publication work and requires recovery after interruption. It can filter and limit results before serialization. Client caching duplicates sensitive content and misses changes from other writers. Parallel reads still scale with the whole library and compete with edits.

## Links

[Canvas contract](../specs/draft-canvas-v2.md)
