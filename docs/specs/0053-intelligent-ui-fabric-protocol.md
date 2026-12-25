# Intelligent UI Fabric: Markdown-native protocol, agent policy and portable fallback

Artifact-Version: 1
Status: Implemented

## Intent

Coursive renders assistant replies and canvas notes as local-first Markdown. Learners working on derivations, formulas, function plots, concept comparisons and quick self-checks need inline interactive learning components without sacrificing Markdown storage, inflating LLM token cost, bypassing grounded citation verification or leaking machine syntax into external exports.

This spec defines the cross-module wire and text contract for the Intelligent UI Fabric layer: the three-tier progressive enhancement model, the line-oriented micro-DSL fenced block syntax, token and size limits, agent prompt and history-compaction rules, citation verification inside UI blocks, and deterministic plain-Markdown export fallback. Flutter rendering, component behaviors, sidebar versus canvas surface policies and canvas state persistence live in [0054-intelligent-ui-fabric-surfaces.md](0054-intelligent-ui-fabric-surfaces.md). The architectural rationale is recorded in [decision 0125](../decisions/0125-markdown-native-intelligent-ui-fabric.md) and the full design reference is [intelligent-ui-fabric.md](../intelligent-ui-fabric.md). Tracking epic: [#173](https://github.com/WALKERKILLER/Coursive/issues/173).

Non-goals: replacing Markdown with standalone JSONL or a proprietary full-response DSL; permitting raw HTML, CSS, JavaScript or executable Dart from the model; creating new canvas-mutation tools outside existing approval and undo paths; changing `StudyDocument` major format versions or sync protocols.

## Contract

### Storage invariant and three-tier model

- Every assistant reply (`StudyTurn.answer`), canvas text card (`StudyCard.text`) and library note remains valid UTF-8 CommonMark/GFM. No parallel binary or non-Markdown sidecar is required to read the content.
- **Tier 0** (zero extra LLM tokens): standard Markdown patterns already produced by models — callouts (`> [!theorem]`, `proof`, `pitfall`, `tip`, `example`, `warning`, with optional `-` collapsed modifier), `<details><summary>`, GFM tables with a header and at least two data rows, and task lists (`- [ ]` / `- [x]`) — are upgraded client-side with zero prompt overhead.
- **Tier 1** (line-oriented micro-DSL fenced blocks): fenced code blocks whose info string starts with `ui:<kind>` carry interactive learning widgets in human-readable, quote-free, brace-free line syntax. Supported v1 kinds are `steps`, `formula`, `plot`, `check`, `cards`, `compare`, `flow` and `actions`.
- **Tier 2** (tool data reference blocks): fenced blocks with info string `ui:ref` reference durable tool-produced entities (`kind: quiz`, `timeline` or `plugin` plus `id` and optional `title`) so the model emits a single compact reference instead of repeating structured tool payloads.

### Micro-DSL syntax, streaming and limits

- A Tier 1 block uses standard triple-backtick fencing with info string `ui:<kind>` and optional lightweight header attributes.
- Block body starts with optional `key: value` metadata lines (parsers tolerate full-width Chinese colon `：` and surrounding whitespace), followed by an optional blank line or `---` separator and line-oriented items (`- `, `1. ` or pipe-delimited fields).
- Inline Markdown, LaTeX (`$...$`), bare timestamps (`[mm:ss]`) and host-issued evidence markers (`[[e:ID]]`) appear verbatim inside micro-DSL text fields without JSON escaping.
- Parsers process lines incrementally while a fence is unclosed (`closed == false`). A malformed line degrades to plain text; an unknown `<kind>` or over-limit block degrades to a collapsible readable card rather than throwing an error.
- Hard bounds enforced identically by Flutter and Go: each trimmed opening info string and each body has an independent **4 KiB** UTF-8 limit. The body has a **64-line** limit; at most **4** `ui:*` blocks parsed per message or card (excess blocks render as collapsed plain blocks).

### Field and line conventions

The [shared cases](fixtures/ui-fabric/cases.json) encode ordered pairs of field name and value. An empty name denotes an item. Repeated names preserve order. A title may follow the opening language as `title="…"`. In a streaming preview the last unfinished line waits for a newline. A static export retains that line. Body limits exclude the line break immediately before the closing fence. Unknown or excessive blocks export as quoted text. Actions are always omitted. Fences accept up to three leading spaces and close with the same character and at least the opening length. Backtick info strings cannot contain a backtick. Check choices keep escaped pipes and pipes in dollar-delimited inline math. Parameter names retain case.

Steps use numbered `name | detail` items. Cards use `front | back`. Comparisons use `cols`, pipe rows and `verdict`. A check starts at `q`, uses repeated `a` options with a leading star on the correct choice or a free response `answer`, then `why`. Math accepts `tex`, repeated `expr`, `x` ranges, `param name` values with range and step, `mark` coordinates and a `note`. Flow uses `dir` and `A[label] -> B[label]: caption`. A reference uses `kind` and `id` on separate lines or on one line (`kind: quiz id: q42`). The host resolves only authorized results. The [library guide](../../daemon/internal/courses/readme.go) describes storage in v5 Spaces. StudyDocument stays at v9. The [surface contract](0054-intelligent-ui-fabric-surfaces.md) defines the response quota.

### Agent prompt, history compaction and citation integrity

- Base UI Fabric guidance added to the system prompts in [canvas-agent.mjs](../../agent/src/canvas-agent.mjs) and [host.mjs](../../agent/src/host.mjs) stays at or below **280 tokens**. It instructs the model to keep ordinary answers in plain Markdown, emit at most **2** `ui:*` blocks per reply, and avoid `ui:check` when `create_quiz` or `create_canvas_quiz` is called.
- Detailed micro-DSL examples are injected only when the user turn matches an explicit learning intent (derivation, plot, formula sensitivity, comparison, flashcards or quick check) and skipped when the user enables a plain-text preference.
- In `compactFabricHistory()` for [standard chat](../../agent/src/host.mjs) and `conversationMessages()` ([canvas-agent.mjs](../../agent/src/canvas-agent.mjs)), `ui:*` blocks older than the two most recent turns are compacted to single-line semantic summaries (`[已展示交互组件: <title> (ui:<kind>)]`) to preserve the 8 KiB replay budget.
- Grounded citation integrity ([spec 0027](0027-grounded-canvas-answers.md)): `invalidQuotations()` in [canvas-agent.mjs](../../agent/src/canvas-agent.mjs) skips ordinary code fences (`python`, `json`, etc.) but **must not** skip `ui:*` fenced blocks. Literal quoted passages and `[[e:ID]]` markers inside `ui:*` blocks undergo the exact same verification and repair loop as prose.
- `ui:actions` entries may only propose read-only navigation (`seek`, `open_source`) or populate the composer (`ask`) without auto-sending. They cannot trigger writes, tool calls or approval-mode changes.

### Deterministic portable Markdown fallback

- `Converter.Markdown()` in [portable.go](../../daemon/internal/portable/portable.go) intercepts `ui:*` and `ui:ref` fenced blocks while leaving ordinary code fences byte-for-byte unchanged.
- Each supported kind converts deterministically with zero LLM calls: `ui:steps` to heading plus ordered list; `ui:formula` and `ui:plot` to display math plus parameter list; `ui:check` to question, choices and blockquote answer; `ui:cards` and `ui:compare` to GFM tables; `ui:flow` to ordered arrow list (or a Mermaid diagram for simple labels when the Obsidian export preference `obsidian.mermaid` is enabled, off by default); `ui:actions` stripped; `ui:ref` reduced to a concise label.
- Converted body text passes through the existing `coursive://` and `[mm:ss]` link rewriter, honoring `NoDeepLinks` for Notion exports ([spec 0012](0012-obsidian-export.md), [spec 0013](0013-notion-sync.md)).

### Authoring guidance

Use GFM tables, numbered lists and Tier 0 callouts for ordinary structure, and `ui:check` for a short self-test. Flow, steps, compare and cards remain readable and exportable for existing documents. A diagram or simulation requested on the canvas uses a separate [widget proposal](0041-external-mcp-canvas-and-material-bridge.md#widget-proposals). Markdown never executes its source.

[Prompt tests](../../agent/src/ui-fabric.test.mjs) check the authoring vocabulary and cost.

## Plan

1. Align this spec with [0054-intelligent-ui-fabric-surfaces.md](0054-intelligent-ui-fabric-surfaces.md) and publish shared cross-platform fixtures under `docs/specs/fixtures/ui-fabric/cases.json` ([UF-01 #174](https://github.com/WALKERKILLER/Coursive/issues/174)).
2. Implement `agent/src/ui-fabric.mjs` and wire prompt policy, history compaction and citation verification in `canvas-agent.mjs`, `host.mjs` and `canvas-workspace.mjs` ([UF-04 #177](https://github.com/WALKERKILLER/Coursive/issues/177)).
3. Implement `daemon/internal/portable/ui_fallback.go` and connect `portable.go` plus `study_export.dart` to the shared golden fixture suite ([UF-08 #181](https://github.com/WALKERKILLER/Coursive/issues/181)).

## Verification

- Commands: `node scripts/run-gates.mjs`; `(cd agent && npm test && npm run check)`; `(cd daemon && test -z "$(gofmt -l .)" && go vet ./... && go test -count=1 -race ./internal/portable/...)`.
- Scenarios:
  - **PROT-01**: Shared `cases.json` parses identically in Dart and Go across all 8+1 kinds, partial streaming lines, full-width colons and malformed lines.
  - **PROT-02**: Over-limit payloads (> 4 KiB, > 64 lines, > 4 blocks per message) degrade safely without crashes or silent corruption.
  - **PROT-03**: `invalidQuotations()` rejects fabricated quotes inside `ui:steps` / `ui:compare` while exempting `python` code fences; `conversationMessages()` compacts `ui:*` blocks older than 2 turns; base prompt addition measures <= 280 tokens.
  - **PROT-04**: `portable.Converter` exports clean Markdown for Obsidian and Notion (`NoDeepLinks: true`) with zero leftover `ui:*` fences and byte-identical ordinary code blocks.

## Evidence

- [Base prompt measurement](../../agent/scripts/measure-ui-prompt.py) uses `tiktoken` and `cl100k_base`. [Offline CI](../../agent/src/ui-fabric.test.mjs) verifies the measured prompt digest. Remeasure after editing the guidance.
- [Obsidian round trip](../../daemon/internal/library/obsidian_test.go) exercises both diagram settings. Unsafe diagram labels always use the ordered list.

- [Dart parser tests](../../app/test/ui_fabric_parser_test.dart) and [Go portable tests](../../daemon/internal/portable/ui_fallback_test.go) read the same [fixtures](fixtures/ui-fabric/cases.json) for ordered fields, partial lines, limits, ordinary fences and malformed input.
- [Agent policy tests](../../agent/src/ui-fabric.test.mjs) exercise intent examples, ordinary code, the plain preference, proposal evidence and paste receipts. [Canvas runner tests](../../agent/src/canvas-agent.test.mjs) cover history budgets, source buttons and the literal quotation repair loop.
- [Flutter copy and export tests](../../app/test/ui_fabric_fallback_test.dart) verify the shared Markdown projection and exclude interaction state. The Go suite also checks both link policies, missing library files and opt-in flow diagrams.
