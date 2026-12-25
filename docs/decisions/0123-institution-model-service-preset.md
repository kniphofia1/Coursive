# List an institution's own model service as a provider preset

## Status
Accepted
Class: feature

## Context and Problem Statement

Core code, docs and assets never name a specific institution ([AGENTS.md](../../AGENTS.md)). The rule keeps course platforms in source plugins ([spec 0024](../specs/0024-source-provider-plugins.md)). Tongji University runs an OpenAI-compatible model service for its students and staff. Its learners can already add it as a custom endpoint, but only if they know the base URL, where the key page is, and that both need the campus network or VPN. Should the add-provider list name it?

## Decision Drivers

A school's learners can connect its model service without hunting for settings. Course platforms stay in plugins. The model list in core does not depend on which plugins are installed. Every exception stays visible and easy to remove.

## Considered Options

- Keep the list institution-free and leave the service to a custom endpoint.
- Let source plugins contribute model presets.
- Add a core preset for the service and record it as an exception.

## Decision Outcome

Add a core preset, `tongji-agi`, among the providers in China. It carries the base URL, the API key page, the school emblem and a blurb noting that the campus network or VPN is required. The exception covers model-service presets only. Course platforms still come only from source plugins. A further institution's service needs its own decision. AGENTS.md and the review rules name this exception. The emblem's terms are recorded in [the provider asset notice](../../app/assets/providers/NOTICE).

## Pros and Cons of the Options

- A custom endpoint keeps the rule intact, but every learner has to discover the URL, the key page and the network requirement on their own.
- Plugin presets keep core neutral, but they add a plugin contract for one URL. They would also tie model setup to course-platform plugins that a learner may not use.
- A core preset is one entry and one icon. It names an institution in core, and the preset only works on that school's network.

## Links

- [Repository rules](../../AGENTS.md)
- [Provider presets](../../app/lib/features/settings/provider_presets.dart)
- [Assistant models](../assistant-models.md)
