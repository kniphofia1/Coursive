# Use a Markdown-native three-tier UI Fabric instead of JSONL, standalone DSL or WebView HTML

## Status

Accepted
Class: architecture

## Context and Problem Statement

Learners need to inspect a derivation, vary a parameter or answer a question without leaving the [shared conversation](../../app/lib/features/chat/chat_citations.dart) or changing a passage under their ink. The stored document must remain readable in a plain Markdown editor. A long answer can arrive in small increments, and a partially generated block already has readers.

[Plugin views](../../app/lib/features/plugins/plugin_views.dart) require an enabled provider. The [declarative renderer](../../app/lib/features/plugins/declarative_renderer.dart) accepts structured documents under [spec 0032](../specs/0032-ui-extension-protocol.md) and [decision 0033](0033-plugin-fabric-and-ui-extension-protocol.md). Neither a tool identifier in prose nor a model-generated fence grants access to a plugin or permission to write.

## Decision Drivers

- Keep `StudyTurn.answer`, `StudyCard.text` and library notes valid UTF-8 CommonMark/GFM that stay readable in external Markdown tools.
- Minimize both prompt overhead and output token consumption during streaming generation.
- Support progressive rendering before a block finishes streaming, without resetting user interaction state during rebuilds.
- Separate conversational exploration in the narrow sidebar from durable, ink-annotated, zoomable study cards on the canvas without breaking UTF-16 passage anchors (`_rebaseMarkdownNotes`).
- Guarantee deterministic plain-Markdown fallback on export with zero extra LLM calls.
- Preserve host security boundaries: no model-generated HTML/JS execution, no default WebView dependency across Linux/Windows/macOS/Android/iPadOS, and unbroken literal quotation checks for `[[e:ID]]` citations.

## Considered Options

- A. Adopt Google A2UI JSONL / Vercel `json-render` JSON specifications directly as the assistant output format.
- B. Adopt a standalone compact generative UI language (such as Thesys OpenUI Lang) in place of Markdown responses.
- C. Allow the model to emit HTML/CSS/JavaScript widgets rendered in isolated WebViews (or MCP-UI / MCP Apps iframes).
- D. Introduce a Markdown-native three-tier Intelligent UI Fabric: Tier 0 zero-token standard Markdown upgrades, Tier 1 line-oriented `ui:<kind>` micro-DSL fenced blocks with a pure-Dart safe math evaluator, and Tier 2 `ui:ref` bindings reusing tool outputs and `DeclarativeRenderer`.

## Decision Outcome

Chosen option: D. Coursive keeps standard Markdown as the single durable text representation and layers a host-owned Intelligent UI Fabric on top of `CoursiveMarkdown`.

The [renderer](../../app/lib/widgets/coursive_markdown.dart) recognizes ordinary disclosures, tables and checklists without extra model output. Teaching components use line-oriented `ui:<kind>` fences. Each complete line can render before the fence closes. A `ui:ref` identifies an authorized tool result so the model can omit its payload.

Hosts supply surface policies and keep interaction state outside the streaming Markdown tree. Canvas cards use `StudyCard.responses`, leaving UTF-16 passage anchors in `card.text` intact. The canvas gives ink priority over controls. Both [portable export](../../daemon/internal/portable/ui_fallback.go) and [client copy](../../app/lib/widgets/ui_fabric/fabric_fallback.dart) lower the same source to plain Markdown.

This decision complements [decision 0005](0005-plugins-as-pi-extensions-with-declarative-views.md), [decision 0029](0029-host-issued-evidence-markers.md), [decision 0033](0033-plugin-fabric-and-ui-extension-protocol.md) and [decision 0106](0106-reversible-local-assistant-actions.md) without superseding them. Normative contracts live in [0053-intelligent-ui-fabric-protocol.md](../specs/0053-intelligent-ui-fabric-protocol.md) and [0054-intelligent-ui-fabric-surfaces.md](../specs/0054-intelligent-ui-fabric-surfaces.md).

### Consequences

- A single Markdown source supports live interaction, local storage and deterministic export.
- Native controls share a bounded math evaluator and plotting primitives. The model cannot add code to the component catalog.
- The host must maintain two parsers. The [shared fixtures](../specs/fixtures/ui-fabric/cases.json) check their interpretation of incomplete, oversized and ordinary fences.
- The catalog limits layout freedom. Rich plugin documents retain their own approval and resource boundaries.

## Pros and Cons of the Options

### A. A2UI JSONL / `json-render` JSON as primary assistant output

- Good: mature open specifications, clear client-catalog and reactive `DataModel` separation, and existing Flutter `genui` ecosystem patterns.
- Bad: verbose JSON keys, quotes, brackets and escaped LaTeX (`\\frac`) inflate LLM token costs and latency; persisted turns and notes cease to be readable Markdown and require a separate fallback generator.

### B. Standalone OpenUI Lang replacing Markdown

- Good: OpenUI benchmarks report 50%–67% token savings over JSON with line-oriented streaming.
- Bad: replacing Markdown breaks local-first Markdown portability, Obsidian/Notion export fidelity, inline LaTeX/timestamp tooling (`prepareMarkdown`) and UTF-16 passage anchoring on canvas cards.

### C. Model-generated HTML/JS in WebView or MCP-UI iframes

- Good: unrestricted layout and scripting freedom.
- Bad: directly conflicts with Coursive's no-model-JS security rule (`canvas-agent.mjs`) and Spec 0032's WebView platform release gate; degrades startup, offline reliability, stylus latency and multi-card canvas frame rates.

### D. Markdown-native three-tier UI Fabric

- Good: combines A2UI's host catalog and decoupled state, OpenUI Lang's low-token line-oriented streaming, and ChatGPT Intelligent UI's prose-plus-widget learning flow while keeping Markdown as the single source of truth.
- Bad: requires disciplined prompt restraint and dual-language parser tests in Dart and Go.

## Links

- Design reference (PRD): [intelligent-ui-fabric.md](../intelligent-ui-fabric.md)
- Contracts: [0053-intelligent-ui-fabric-protocol.md](../specs/0053-intelligent-ui-fabric-protocol.md), [0054-intelligent-ui-fabric-surfaces.md](../specs/0054-intelligent-ui-fabric-surfaces.md)
- Related repository decisions: [0005](0005-plugins-as-pi-extensions-with-declarative-views.md), [0029](0029-host-issued-evidence-markers.md), [0033](0033-plugin-fabric-and-ui-extension-protocol.md), [0106](0106-reversible-local-assistant-actions.md)
- Tracking epic: https://github.com/WALKERKILLER/Coursive/issues/173
- Google A2UI specification and repository: https://github.com/a2ui-project/a2ui and https://a2ui.org/
- Flutter GenUI SDK: https://pub.dev/packages/genui
- Thesys OpenUI and OpenUI Lang token benchmarks: https://github.com/thesysdev/openui
- Vercel Labs json-render: https://github.com/vercel-labs/json-render
- AG-UI protocol: https://ag-ui.com/
- MCP-UI / MCP Apps specification: https://mcpui.dev/
