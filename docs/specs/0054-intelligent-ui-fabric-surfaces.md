# Intelligent UI Fabric: Flutter renderer, component catalog and sidebar/canvas surfaces

Artifact-Version: 1
Status: Implemented

## Intent

The same Markdown document can appear in three distinct study surfaces inside Coursive: the narrow streaming assistant sidebar or drawer, a freely zoomed study canvas card covered by stylus ink and passage annotations, and the wide fullscreen focus reader. A single naive renderer breaks stylus writing, resets interactive state during streaming rebuilds, or drops canvas frame rates.

This spec defines the client-side rendering architecture, native component catalog, safe pure-Dart math evaluator, surface policies differentiating sidebar and canvas behavior, single-block promotion to the canvas, and non-destructive state persistence. The Markdown-native wire protocol, agent rules and portable export fallback live in [0053-intelligent-ui-fabric-protocol.md](0053-intelligent-ui-fabric-protocol.md). Architectural rationale lives in [decision 0125](../decisions/0125-markdown-native-intelligent-ui-fabric.md) and the full design reference is [intelligent-ui-fabric.md](../intelligent-ui-fabric.md). Tracking epic: [#173](https://github.com/WALKERKILLER/Coursive/issues/173).

Non-goals: introducing WebView as a default widget host; modifying `StudyCard.text` during normal widget interaction; bumping `StudyDocument` beyond format version 9; replacing persistent native quizzes (`create_quiz` / `create_canvas_quiz`) or Spec 0032 L3 Web UI plugins.

## Contract

### Unified Markdown entry and external state store

- [coursive_markdown.dart](../../app/lib/widgets/coursive_markdown.dart) accepts an optional `UiFabricContext? fabric` parameter and routes Tier 0 enhancements and `ui:*` blocks through a host-owned registry. Explicit `codeBuilder` overrides retain ordinary code and the existing gated `coursive-view` path.
- Interactive widget state is never owned solely by ephemeral `gpt_markdown` child `State` objects. It lives in an external `UiFabricStateStore` keyed by `(surfaceOwnerId, blockHash, key)` so streaming token refreshes never reset sliders, step toggles or quiz picks.
- All rendered surfaces use Material 3 tonal surfaces and design tokens from [tokens.dart](../../app/lib/theme/tokens.dart) without nesting `GlassSurface`. A component frame is a translucent `onSurface` tint with an `outlineVariant` hairline and superellipse corners, so it separates from canvas paper, glass panes and pages alike; any `*Container` fill pairs with its `on*Container` text. Icons use the rounded family. All user-visible labels come from [app_zh.arb](../../app/lib/l10n/app_zh.arb).
- Component chrome stays out of text selection. Fields rendered in source order rejoin the host selection; generated labels and reordered content (a sorted table, flow nodes, narrow comparison labels) do not, so passage offsets around a block stay aligned.
- Remote images stay blocked (`allowRemoteImages: false`); external links use the existing `openPlainLink` allowlist (`http`, `https`, `mailto`).

[Shared chat citations](../../app/lib/features/chat/chat_citations.dart) pass unmodified fenced bodies to the component renderer. Evidence conversion runs once per inline field. [Canvas validation](../../daemon/internal/canvas/study_context.go) permits up to 64 additional response entries matching `^_ui\.[0-9a-f]{16}\.[a-z][a-z0-9_]{0,31}$`, each at most 512 UTF-8 bytes, independently of the 32 existing exercise responses of at most 16000 bytes each. Internal state is excluded from plain card text and model context. StudyDocument remains v9. The [library guide](../../daemon/internal/courses/readme.go) describes the stored documents.

### Native component catalog and safe math evaluator

- **Tier 0**: Callout cards (`theorem`, `proof`, `pitfall`, `tip`, `example`, `warning`), collapsible `<details>` disclosures, sortable/filterable GFM tables, and checkable task lists.
- **Tier 1** (8 native widgets):
  - `ui:steps`: progressive step disclosure, progress indicator, inline `CoursiveMarkdown` (LaTeX, `[mm:ss]`, `[[e:ID]]`), and per-step "ask about this step" hook.
  - `ui:formula`: LaTeX display formula via `val_latex_flutter`, bounded parameter sliders, live evaluated output and reset action.
  - `ui:plot`: `CustomPainter` multi-curve plot targeting 60 fps with parameter sliders, coordinate probe, optional markers and P5–P95 quantile Y-axis clamping on extreme values.
  - `ui:check`: 1–3 lightweight inline self-check items with immediate local feedback and rationale (isolated from persistent quiz storage).
  - `ui:cards`: flashcard deck reusing the 3D flip animation from [declarative_renderer.dart](../../app/lib/features/plugins/declarative_renderer.dart) with a reduced-motion fade fallback.
  - `ui:compare`: responsive comparison matrix switching between table layout on wide surfaces and dimension-by-dimension cards on narrow widths (<= 420 dp).
  - `ui:flow`: native directed node layout highlighting upstream/downstream paths and supporting `[mm:ss]` jump chips.
  - `ui:actions`: read-only jump or composer-prefill chips visible only on conversational surfaces.
- **Tier 2 and Plugin Fabric unification**: `ui:ref` binds native `QuizCard`, timelines and active `PluginView` instances without duplicating payloads. The UI Fabric primitives also implement the `chart`, `math`, `mediaRef` and `sourceRef` nodes in [declarative_renderer.dart](../../app/lib/features/plugins/declarative_renderer.dart) ([spec 0032](0032-ui-extension-protocol.md)).
- **Safe math evaluator**: `math_eval.dart` is a pure-Dart recursive-descent parser with zero `eval`. Allowed operations are arithmetic, `^`, unary minus, parentheses, constants (`pi`, `e`) and whitelisted math functions (`sin`, `cos`, `tan`, `asin`, `acos`, `atan`, `sinh`, `cosh`, `tanh`, `exp`, `ln`, `log`, `sqrt`, `abs`, `floor`, `ceil`, `min`, `max`, `clamp`). Hard limits: expression length <= 256 chars, AST depth <= 16, plot samples <= 240 per curve, `NaN`/`Infinity` isolated as curve breaks.

### Sidebar versus canvas surface policies

| Policy dimension | Sidebar drawer & global assistant | Study canvas cards & asides | Fullscreen focus reader |
|---|---|---|---|
| Entry points | [study_drawer_view.dart](../../app/lib/features/study_canvas/study_drawer_view.dart), [assistant_panel.dart](../../app/lib/features/assistant/assistant_panel.dart) | [study_markdown_reader.dart](../../app/lib/features/study_canvas/study_markdown_reader.dart), [study_conversation_card.dart](../../app/lib/features/study_canvas/study_conversation_card.dart) | [md_reader.dart](../../app/lib/widgets/md_reader.dart) |
| Streaming | Progressive incremental render (`closed == false`) | Static rendered document | Static sectioned reader |
| Pointer hit-testing | Interactive for touch/mouse; preserves `SelectionArea` copy | **Stylus-first**: interactive only when `activeTool == StudyTool.select && !pinching && !snapshotting` and pointer is touch/mouse; `pen`, `eraser`, `pan`, `region` and stylus input pass through via `IgnorePointer` | Interactive; preserves passage annotation and aside menu |
| State storage | Ephemeral `UiFabricSessionStore` | Markdown cards persist `_ui.<blockHash>.<key>` in `StudyCard.responses`. Aside conversations keep their session state. The source text stays intact. | Shared with the backing card, or local to a standalone document |
| Allowed widgets | All Tier 0, Tier 1 (including `ui:actions`), Tier 2 | All Tier 0, Tier 1 (auto-hides `ui:actions`), Tier 2 | All Tier 0, Tier 1 except `ui:actions`, Tier 2. Wide readers use columns for plot controls and comparison rows. |
| Zoom LOD | None | When `camera.zoom * card.contentScale < 0.45`, heavy widgets (`ui:plot`, `ui:flow`) render lightweight static summary headers | None |

### Promotion from sidebar to canvas and state hygiene

- Whole-turn "keep on canvas" ([study_drawer_actions.dart](../../app/lib/features/study_canvas/study_drawer_actions.dart)) strips `[[e:...]]`, `[[next:...]]` and `ui:actions` blocks while retaining other `ui:*` blocks in `StudyCard(type: 'text', format: 'markdown')` and migrating the user's active sidebar widget state into `card.responses`.
- Each supported, closed teaching block in a completed sidebar turn, excluding `ui:actions`, offers a single-block "pin to canvas" action that creates one compact Markdown card carrying `# <title>`, the block's Markdown source, turn provenance `sources` anchors, idempotent `generation = studyPinGeneration(session, '$turnId#$blockHash')`, and migrated state in `card.responses`. Pinning pushes one undo entry via `d.checkpoint()`, reveals an already-pinned card instead of duplicating it, and emits the existing `answer_pasted` signal.
- Because widget interaction writes only to `StudyCard.responses`, `_rebaseMarkdownNotes` UTF-16 passage anchors on `card.text` remain intact. Saving a card removes stale `_ui.*` keys from live and serialized responses, including obsolete source, expansion and filter toggles. Source view, compact expansion, sorting and filtering are local controls. Duplicate normalized blocks use their occurrence in document order to distinguish identities. The first keeps the original hash. Daemon validation in [study_context.go](../../daemon/internal/canvas/study_context.go) enforces bounded key count and string lengths on `StudyObject.Responses`.

### Historical teaching blocks

On a canvas, steps start expanded unless a saved choice overrides them. Comparison columns share space according to text length. Flow layouts reserve an outside lane for return edges and scale down to the reader width.

[Component tests](../../app/test/ui_fabric_components_test.dart) cover narrow cyclic layouts and column alignment. [Canvas tests](../../app/test/ui_fabric_canvas_test.dart) cover step expansion, collapse and follow-up questions.

## Plan

1. Build `app/lib/widgets/ui_fabric/` core parser, registry, surface policy, state store and Tier 0 upgrades ([UF-02 #175](https://github.com/WALKERKILLER/Coursive/issues/175)).
2. Implement `ui:steps`, `ui:check`, `ui:compare`, `ui:actions` and wire sidebar drawer and assistant panel ([UF-03 #176](https://github.com/WALKERKILLER/Coursive/issues/176)).
3. Wire canvas cards, asides and fullscreen reader with stylus-first gating, zoom LOD, `StudyCard.responses` persistence, single-block pinning and ask-back chips ([UF-05 #178](https://github.com/WALKERKILLER/Coursive/issues/178)).
4. Implement `math_eval.dart`, `ui:formula` and `ui:plot` ([UF-06 #179](https://github.com/WALKERKILLER/Coursive/issues/179)).
5. Implement `ui:cards`, `ui:flow`, `ui:ref` and unify `DeclarativeRenderer` placeholders ([UF-07 #180](https://github.com/WALKERKILLER/Coursive/issues/180)).

## Verification

- Commands: `(cd app && flutter test && flutter analyze --no-fatal-infos)`; `(cd daemon && go test -count=1 -race ./internal/canvas/...)`; `node scripts/run-gates.mjs`.
- Scenarios:
  - **UI-01**: Streaming rebuilds preserve slider, step and check states in `UiFabricSessionStore`; narrow (340 dp) and wide (680 dp) widths produce zero layout overflow.
  - **UI-02**: Under `StudyTool.pen`, `eraser`, `pan`, `region` or active pinch, canvas UI Fabric widgets intercept zero pointer events and stylus ink draws cleanly over them.
  - **UI-03**: Interacting with canvas widgets persists `_ui.*` keys in `StudyCard.responses` across save/reload while leaving `card.text` byte-identical and passage annotations aligned; orphaned `_ui.*` keys prune on edit.
  - **UI-04**: Single-block pin creates a sourced Markdown card, repeats locate the existing card, and undo removes it cleanly in one step.
  - **UI-05**: `math_eval.dart` rejects malformed, over-length and over-depth expressions and isolates `NaN`/`Infinity`; zoom `< 0.45` activates LOD summary mode; `DeclarativeRenderer` renders `chart`, `math`, `mediaRef` and `sourceRef` without fallback errors.

## Evidence

- [Surface tests](../../app/test/ui_fabric_surfaces_test.dart) render synthetic lessons in the application theme. Set `COURSIVE_FABRIC_SHOTS` to an existing output directory and `COURSIVE_TEST_FONT` to a local HarmonyOS Sans SC font with `FLUTTER_ROOT` pointing at the SDK to reproduce the [glass panel](../images/fabric-sidebar-light.png), [canvas paper](../images/fabric-canvas-dark.png) and [focus reader](../images/fabric-reader-light.png) captures.

- [Standard Markdown controls](../../app/test/ui_fabric_tier0_test.dart) and [streamed chat components](../../app/test/ui_fabric_components_test.dart) exercise both themes, narrow and wide layouts, citation chips, timestamps and local interaction during rebuilds. [Reader tests](../../app/test/study_markdown_reading_test.dart) check passage selection and small tables.
- [Canvas tests](../../app/test/ui_fabric_canvas_test.dart) exercise pen input, lasso and step focus, response persistence and orphan removal. [Drawer tests](../../app/test/canvas_assistant_drawer_test.dart) cover pinning, repeated activation and undo. [Daemon tests](../../daemon/internal/canvas/ui_responses_test.go) verify separate quotas and model context filtering.
- [Math tests](../../app/test/ui_fabric_math_eval_test.dart) check supported operations, rejection limits and undefined results. [Plot and formula tests](../../app/test/ui_fabric_plot_formula_test.dart) check samples, markers, restored sliders and the zoom threshold.
- [Deck, flow and reference tests](../../app/test/ui_fabric_cards_flow_ref_test.dart) exercise keyboard navigation, reduced motion, cyclic graphs, turn-scoped resolution, plugin revocation and native plugin nodes. [Declarative renderer tests](../../app/test/declarative_renderer_test.dart) cover host limits and action routing.
