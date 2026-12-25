# Overview

Coursive is a local-first personal workspace for studying documents, recordings and handwritten work. [Product philosophy](product-philosophy.md) describes the ownership model, reversible assistant actions and eight extension types.

## Find a workflow

| Goal | Starting point | Contract |
|---|---|---|
| Start without setup | Import a file or open a canvas from Home. Personal Space owns unassigned work. | [Spaces](specs/0043-space-ownership.md) |
| Study a course | Create an empty course, add materials or group a recording and its subtitles on a timeline. | [Materials and cards](study-canvas.md) |
| Review a question | Connect a model, select context and switch between versions of an answer. | [Provider access](specs/0044-provider-access.md) and [conversation paths](specs/0045-chat-branches.md) |
| Keep a useful attachment | Preview the file and publish a separate copy to a space or canvas. | [Attachments](specs/0046-chat-attachments.md) and [sync](specs/0014-data-sync-and-backup.md) |
| Plan a term | Add an event, import a calendar or compare assignment deadlines. | [Schedule review](specs/0047-schedule-import.md) |
| Explore extensions | Open Plugins and choose Discover. Inspect examples offline and review actual permissions at install. | [Discovery](specs/0048-plugin-discovery.md) |

## Start here

- [README](../README.md): what Coursive is and how it is distributed.
- [Architecture](architecture.md): processes, modules and seams.
- [Features](features.md): what each feature does and where its data lives.
- [Development](development.md): setup, daily workflow and brand assets.
- [Testing](testing.md): how tests are chosen and where they live.
- [Migration](migration.md): how the code moves into this repository.

## Contracts and records

- [Specs](specs/README.md): change contracts, including [source-provider plugins](specs/0024-source-provider-plugins.md) and the [plugin marketplace](specs/0025-plugin-marketplace.md).
- [Decisions](decisions/README.md): durable choices and their alternatives.
- [Postmortems](postmortems/README.md): escaped failures and their guardrails.
- [Documentation standard](AGENTS.md): where each kind of fact belongs.

## Plugins

Plugin development, the index format, the mirror list and submissions are documented in [coursive-plugins](https://github.com/WALKERKILLER/coursive-plugins).
