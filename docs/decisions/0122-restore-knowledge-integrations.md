# Restore the Obsidian export and Notion sync with a shared scope

## Status
Proposed
Class: feature

## Context and Problem Statement

The built-in Obsidian export ([decision 0010](0010-obsidian-one-way-export.md)) and Notion sync ([decision 0011](0011-notion-sync-through-an-internal-integration.md)) were retired in favour of full-library folder sync ([spec 0023](../specs/0023-course-folder-sync.md)). Folder sync replicates the library between Coursive devices. It does not give a learner readable notes inside the knowledge base they already use. Learners asked for the integrations back and also wanted to leave out courses and long transcripts.

## Decision Drivers

Notes readable outside the app. The library remains the source of truth. Nothing edited at the target is overwritten. Choosing the content is as simple as choosing the destination. Folder sync remains unchanged.

## Considered Options

- Leave the integrations retired and point learners to folder sync.
- Restore both integrations unchanged.
- Restore both integrations and add one content scope that both follow.

## Decision Outcome

Restore both integrations and their contracts ([spec 0012](../specs/0012-obsidian-export.md), [spec 0013](../specs/0013-notion-sync.md)). Startup keeps `notion.json` again. One setting, `knowledge.scope`, chooses every course (including later ones) or a fixed set, and whether transcripts go along. Notes outside any course are always included. Narrowing the scope removes previously exported pages that were not edited at the target. Saving the scope queues the automatic export and sync that are turned on.

Settings → 知识库 starts with the two connections, followed by 同步内容 and the library location. The category summary names Obsidian and Notion so that search and browsing find them. The assistant can open both pages again.

## Pros and Cons of the Options

- Folder sync alone has no code to maintain, but it leaves Obsidian and Notion users without their notes.
- An unchanged restore returns the feature, but a large library floods Notion with transcript pages.
- A shared scope adds one setting and two filters. It also means a learner cannot send different courses to each target.

## Links

- [Knowledge settings](../../app/lib/features/settings/knowledge_settings.dart)
- [Export scope](../../daemon/internal/export/knowledge.go)
