# Architecture

Coursive organizes multimodal study around a local space. The [product principles](product-philosophy.md) explain the learner-facing boundaries. This reference maps storage, processes and extension points. See [features](features.md) for individual workflows and [decisions](decisions/README.md) for rationale.

## Composition

```text
app (Flutter) ── HTTP + SSE on 127.0.0.1, per-run token ──▶ daemon (Go)
                                                             ├─ library files + rebuildable index
                                                             ├─ jobs: downloads, transcription, courseware parsing
                                                             ├─ credential vault (sealed secrets)
                                                             ├─ plugin store: index, mirrors, installs, consent
                                                             ├─ source providers ── JSON-RPC over stdio ──▶ provider executables
                                                             └─ sync, backup and export
agent host (Node.js) ── HTTP with a per-run token ──▶ daemon (its only data source)
```

The external MCP client exchanges a local descriptor for a catalog session. A learner-authorized canvas and its focus acknowledgment establish a separate workspace grant. The daemon performs confined folder operations, persists undo receipts and verifies evidence. Flutter receives navigation and receipt events and merges receipts with its local edit history. The foreground app owns proposal acceptance and per-file cloud consent. [Bridge contract](specs/0041-external-mcp-canvas-and-material-bridge.md)

The app starts the daemon and the daemon supervises everything else: the agent host when the assistant runtime is installed, and one process per enabled source provider. Home offers import and a blank canvas as soon as the local library opens. Sign-in and model access are optional. On iPadOS the embedded host and system picker replace desktop process launch and file drop. See the [IPA workflow](../.github/workflows/ios-ipa.yml).

The app finds the daemon through `COURSIVE_DAEMON`, `COURSIVE_AGENT` and `COURSIVE_NODE`, then next to its executable, then the development tree ([daemon_service.dart](../app/lib/core/daemon_service.dart)). On Android the same daemon and agent host run in an Ubuntu workspace started with proot from the APK's native library folder ([workspace.dart](../app/lib/core/workspace.dart), [decision 0013](decisions/0013-android-runs-coursive-daemon-in-a-proot-ubuntu-workspace.md), [draft spec](specs/draft-android-app.md)).

## Modules

| Module | Responsibility |
|---|---|
| `app/` | Flutter UI for Linux, Windows, macOS, Android and experimental iPadOS, including library, player, study canvas, assistant, plugin market and settings |
| `daemon/` | Local HTTP API and event stream, library and index, jobs, credential vault, plugin store and source-provider supervision, sync |
| `agent/` | Assistant host: conversations, course-aware tools, scheduled tasks, and agent plugins loaded as Pi extensions |
| `assets/brand/` | Logo master and every platform icon, produced by [export-brand-icons.sh](../scripts/export-brand-icons.sh) |
| `site/` | Public website (Astro, static): an interactive replica of the app, the download page with mirror probing, three languages; deployed to GitHub Pages ([decision 0110](decisions/0110-static-website-with-a-live-app-replica.md)) |
| `scripts/` | Governance gates and repository tooling |

### Ownership and data flow

| Boundary | Durable representation | Reader or writer |
|---|---|---|
| Space | A stable logical ID and an immutable, title-based directory under `spaces/` | [Space records](../daemon/internal/spaces/model.go) own material paths and references. [Decision 0126](decisions/0126-native-spaces.md) covers recovery. |
| Material | Original files in their owner roots and lecture timelines in existing course directories | Folder APIs validate paths and publish independent snapshots. A lecture retains its legacy ID, subtitles and default canvas. |
| Canvas | Revisioned documents, study assets and conversation sidecars | A host-rendered card retains content and source anchors. Plugin renderers are optional. |
| Conversation | Parent-linked session entries and a selected leaf, or active and inactive turns in a canvas sidecar | [Chat controls](../app/lib/features/chat/chat_turn_actions.dart) share navigation. [Session projection](../agent/src/conversation-tree.mjs) selects the visible path. The run marker carries portable references. |
| Attachment | Content-addressed chat blobs, canvas assets or a reference to a library original | [Attachment ownership](decisions/0118-chat-attachment-ownership.md) separates preview and promotion. Only temporary provider requests hydrate file contents. |
| Schedule | Mirrored schedule rows and platform snapshots with local completion and note overrides | [Calendar parsing](../daemon/internal/calendar/calendar.go) and [assignment review](../daemon/internal/lms/assignment_review.go) generate revalidated previews. |
| Discovery | Bundled examples, published signed metadata and installed manifests | [Offline discovery](specs/0048-plugin-discovery.md) describes a package. The existing platform-specific installer verifies and grants access. |

The course capability adds teaching weeks, schedule links and optional platform bindings. The [ownership contract](specs/0043-space-ownership.md) keeps materials, canvases and conversations at the same level. The plugin adapter translates a legacy course grant to the corresponding space. Cross-space links carry no implicit rights.

### Host × Plugin

The host owns the canvas toolbar and command panel; plugins contribute to them without adding permanent controls. [Decision 0119](decisions/0119-host-command-surfaces.md) places imports, actions, commands and overlays.

### Module map

| Path | Owns |
| --- | --- |
| `daemon/cmd/coursive-daemon` | Daemon entry point |
| `daemon/internal/server` | HTTP API for the app and the agent — the main seam; the lecture watcher (`watch.go`, [spec 0010](specs/0010-live-refresh.md)); source and plugin-market routes (`sources.go`) and learning-platform routes (`lms.go`); the media relay for streams only the daemon reaches (`relay.go`) |
| `daemon/internal/sources` | Source-provider supervision and JSON-RPC transport, the plugin registry, and market installs verified against the index ([spec 0024](specs/0024-source-provider-plugins.md), [spec 0025](specs/0025-plugin-marketplace.md)) |
| `daemon/internal/pluginfabric` | Plugin Fabric core: canonical manifest parser/validator for [plugin-manifest.v3.schema.json](schemas/plugin-manifest.v3.schema.json), plus the service catalog, `requires`/`provides` resolver, cycle detection, data-boundary consent and the adapters that map the daemon's own ASR, transcript-search and canvas-preview capabilities to services ([spec 0031](specs/0031-plugin-fabric-core.md)) |
| `daemon/internal/pluginbridge` | The Plugin Fabric action bridge: plugin state, declared permission, argument shape, view revision, deadline, idempotency and approval mode for a declarative UI action, answered with one result form or a typed error ([spec 0032](specs/0032-ui-extension-protocol.md)) |
| `daemon/internal/vault` | Sealed secrets under a per-install key, with one namespace per source plugin |
| `daemon/internal/lms` | Learning-platform data from sources with the `lms` capability: cache, notifications, schedule due dates, course links and file downloads |
| `daemon/internal/jobs` | Download, transcription and parse jobs with per-kind concurrency and persistence |
| `daemon/internal/dl` | Segmented, resumable downloader |
| `daemon/internal/asr` | Cloud ASR channels (bcut, JianYing), chunk pool with the optional `local` channel, cooldowns and retries |
| `daemon/internal/localasr` | Local recognition: model catalog with digests and benchmarks, verified resumable installs, sherpa-onnx runner and punctuation realignment ([spec 0009](specs/0009-local-asr-models.md), [decision 0007](decisions/0007-sherpa-onnx-command-line-for-local-asr.md)) |
| `daemon/internal/notify` | In-app notification feed (`notifications.json`), deduplicated by id and published as `notification` events |
| `daemon/internal/mineru` | MinerU courseware parsing client and sealed token |
| `daemon/internal/library` | Assembles services in [dependency order](decisions/0127-domain-ownership.md) |
| `daemon/internal/vault` and `spaces` | Safe publication and receipts, native Space ownership and readable paths |
| `daemon/internal/canvas` | Canvas documents, reading, search, drafts, materials, attachments and scoped conversations ([study workspace](study-canvas.md)) |
| `daemon/internal/courses` | Courses, lectures, parsing, schedules, transcripts, timelines and mirror recovery |
| `daemon/internal/export` | Bundle publication, Markdown, PDF, skills and knowledge exports |
| `daemon/internal/portable` | [Lowers teaching blocks](../daemon/internal/portable/ui_fallback.go) before converting links, timestamps and math for export. Ordinary code stays byte-identical. |
| `daemon/internal/notion` | Notion API client (pacing, retries) and the one-way sync of `export.KnowledgeDocs` with edit detection ([spec 0013](specs/0013-notion-sync.md), [decision 0011](decisions/0011-notion-sync-through-an-internal-integration.md)) |
| `daemon/internal/datasync` | Backup archives, a WebDAV client and the three-way sync of the library and the assistant's portable data ([spec 0014](specs/0014-data-sync-and-backup.md), [decision 0012](decisions/0012-webdav-sync-with-a-shared-manifest.md)) |
| `daemon/internal/datasync/folder*.go` | Course-scoped folder transport, immutable objects, device manifests and portable record merging ([contract](specs/0023-course-folder-sync.md)) |
| `daemon/internal/store` | SQLite schema and FTS index ([schema.sql](../daemon/internal/store/schema.sql)); rebuildable from library files (schedule and activity via their JSON mirrors) |
| `daemon/internal/events` | SSE event fan-out |
| `daemon/internal/agent` | Supervises the Node agent host and proxies `/agent/*` |
| `daemon/internal/agentenv` | Installs Node.js and the agent's npm dependencies into the data directory and prunes what they never read at run time ([spec 0008](specs/0008-assistant-runtime-setup.md)) |
| `daemon/internal/rootfs` | Unpacks the Android workspace's Ubuntu base (`coursive-daemon unpack`), refusing entries that escape it |
| `agent/src/ui-fabric.mjs` | Six lines of assistant guidance, intent examples, older-turn compaction and fence-aware evidence checks ([protocol](specs/0053-intelligent-ui-fabric-protocol.md)) |
| `agent/src/host.mjs` | Agent host: HTTP endpoints, system prompt, sessions |
| `agent/src/sessions.mjs` | Finds and opens conversations whatever library path they recorded, so ones synced from another device open here |
| `agent/src/http.mjs` | Request body reading with the 1 MiB limit and 30 s deadline, HTTP error replies |
| `agent/src/tools.mjs` | Tool groups, `find_tools`, note playbook, write guards |
| `agent/src/models.mjs`, `catalog.mjs` | Providers, model preferences, models.dev metadata ([selection and sign-in](assistant-models.md)) |
| `agent/src/timeline.mjs`, `vision.mjs`, `daemon.mjs` | Outline generation, image bridge for text-only models, daemon client |
| `agent/src/canvas-agent.mjs`, `transcript-review.mjs` | Bounded, user-triggered canvas model runs and non-destructive transcript suggestions |
| `agent/src/usage.mjs` | Usage ledger (`usage.jsonl`): one line per model call, summaries and call paging |
| `agent/src/practice.mjs` | Quiz grounding checks and playbook for `create_quiz` |
| `agent/src/tasks.mjs` | Scheduled tasks: validation, next-run computation, queue and run history (`tasks.json`, `tasks-runs.jsonl`) |
| `agent/src/bot.mjs` | The resident bot: identity (`bot.json`), conversation kinds (`sessions-meta.json`), proposals, consolidation scheduling and checkpoints |
| `agent/src/consolidation-input.mjs` | Selects pending turns within one budget and produces course-scoped transcripts, evidence times and their matching checkpoints |
| `agent/src/memory.mjs` | Bot memory files: paths, limits, sensitive-value guard, hash-checked writes, prompt injection and memory tools |
| `agent/src/operate.mjs` | The bot's app operations: settings registry, operate tools, proposal ops and undo |
| `agent/src/plugins.mjs` | Plugin host: manifests, install state (`plugins.json`), catalogs, loading plugins as Pi extensions, the permission-gated Coursive API, actions |
| `agent/src/capabilities.mjs` | Capability inspector: the read-only `list_capabilities`, `inspect_service` and `inspect_slot` tools over plugin, service and slot state, with permissions, cost and readable failure reasons ([spec 0031](specs/0031-plugin-fabric-core.md)) |
| `agent/plugins/` | Official plugins and their catalog; the [plugin author guide](../agent/plugins/README.md) |
| `app/lib/app.dart` and `app/lib/reference_routes.dart` | Flutter root composition and [study reference dispatch](decisions/0051-compose-study-reference-routes-at-the-app-root.md) |
| `app/lib/core` | daemon client (`api.dart`), daemon discovery and startup, the Android workspace and platform bridge (`workspace.dart`, `android_bridge.dart`, `background_work.dart`), app state, models, study-time tracker (`activity_tracker.dart`), installed plugins and their contributions (`plugins.dart`) |
| `app/lib/features/plugins` | The plugin tab, the native view catalog, and the typed action-bridge client (`plugin_actions.dart`) |
| `app/lib/features/chat` | Session adapters, message rendering, verified evidence, tool and approval cards, actions and composer |
| `app/lib/features/study_canvas` | Canvas rendering, materials, local ink, docked controls, source selection and scoped conversation UI ([controls](drawing-controls.md)) |
| `app/lib/features/<area>` | Screens: activity, assistant, courses, courseware, downloads, home, library, lms, notifications, player, plugins, practice, profile, schedule, settings, setup (Android workspace), sources, usage |
| `app/android/workspace/prepare.py` | Fetches the pinned Termux proot build and builds `libcoursive_daemon.so` and the agent's sources for the APK; [NOTICE](../app/android/workspace/NOTICE) for the shipped programs |
| `app/lib/widgets/ui_fabric` | Markdown block parsing, surface policy, bounded math evaluation, native controls and [portable text](../app/lib/widgets/ui_fabric/fabric_fallback.dart) |
| `app/lib/widgets` | Shared widgets, including the Markdown/LaTeX renderer and reader, statistics charts (`charts.dart`), the activity heatmap (`heatmap.dart`) and the glass navigation of phones (`glass_dock.dart`) and of tablets and desktops (`glass_rail.dart`), and the toast (`toast.dart`) |
| `app/lib/theme` | Material 3 theme, spacing/motion tokens and the glass material for floating chrome (`glass.dart`) |
| `app/lib/l10n` | Interface text: `app_zh.arb` and the `app_localizations*.dart` that `flutter gen-l10n` generates from it, read through the global `l10n` in `l10n.dart` |

## Seams

- **Daemon HTTP API**: the only interface between the app or the agent host and user data. Routes live in `daemon/internal/server`; a route or JSON field change updates both clients, [api.dart](../app/lib/core/api.dart) and [daemon.mjs](../agent/src/daemon.mjs), in the same change.
- **Plugin manifest**: a plugin is a package whose manifest declares contributions — agent tools and skills, views, actions, and sources — and the permissions they need. The daemon owns install state and consent; each contribution runs in the runtime that owns it ([spec 0025](specs/0025-plugin-marketplace.md)).
- **Source-provider protocol**: versioned JSON-RPC 2.0 over a provider's stdin and stdout. Providers sign in, list courses and lectures, and resolve media; the daemon stores their secrets and performs every download ([spec 0024](specs/0024-source-provider-plugins.md)).
- **Plugin index and mirrors**: a signed `index.json` and a mirror list published from [coursive-plugins](https://github.com/WALKERKILLER/coursive-plugins); mirrors are untrusted transports.
- **Library on disk**: the daemon owns the layout; the index is rebuildable from the library files and is never the source of truth.
- **`coursive://` links**: parsed by `CoursiveRef` in [coursive_markdown.dart](../app/lib/widgets/coursive_markdown.dart), produced by assistant tools, documented for AI tools in [readme.go](../daemon/internal/courses/readme.go).
- **Markdown rendering** runs through [CoursiveMarkdown](../app/lib/widgets/coursive_markdown.dart). [Shared chat](../app/lib/features/chat/chat_citations.dart), the [canvas bridge](../app/lib/features/study_canvas/study_ui_fabric_bridge.dart) and the [reader](../app/lib/widgets/md_reader.dart) supply a [surface policy](specs/0054-intelligent-ui-fabric-surfaces.md). The scanner reads raw Markdown before resolving inline evidence and timestamps. Hosts own navigation, tool references and state. The canvas keeps interaction values in `responses` so source offsets stay valid. Go and Flutter share [export fixtures](specs/fixtures/ui-fabric/cases.json).
- **Plugins**: a plugin is a package with a `coursive` manifest whose agent module is loaded as a Pi extension per conversation ([decision 0005](decisions/0005-plugins-as-pi-extensions-with-declarative-views.md), [spec 0004](specs/0004-plugin-platform.md)). Its tools reach the model through `find_tools` groups `plugin:<id>`; its results are data for views the app draws (`pluginViewBuilders` in [plugin_views.dart](../app/lib/features/plugins/plugin_views.dart)); its contributions appear through `PluginMenuButton` on the note toolbar, lecture side panel, course page and schedule items, and the composer's "+" menu.
- **Plugin Fabric (approved extension)**: plugin pages, typed UI slots, service capabilities and optional executors follow [spec 0031](specs/0031-plugin-fabric-core.md) and [spec 0032](specs/0032-ui-extension-protocol.md); the design rationale is [plugin-fabric.md](plugin-fabric.md) and the decision is [0033](decisions/0033-plugin-fabric-and-ui-extension-protocol.md). The contract audit and migration map are [plugin-fabric-audit.md](plugin-fabric-audit.md), the manifest shape is [plugin-manifest.v3.schema.json](schemas/plugin-manifest.v3.schema.json), the service catalog and resolver live in `daemon/internal/pluginfabric`, and the agent reads capabilities through `agent/src/capabilities.mjs`. The assistant host also supports the existing extension path.
- **Bot and conversation kinds**: the agent host keeps one bot thread and course agents, told apart by `sessions-meta.json` ([decision 0006](decisions/0006-resident-bot-with-file-memory.md), [spec 0007](specs/0007-resident-bot-and-course-agents.md)). Bot memory lives in Markdown files the host injects into prompts; app operations come back as `details.app` (run by `BotOps` in [bot_ops.dart](../app/lib/features/assistant/bot_ops.dart)) or as proposals the host applies through `/agent/proposals/{id}/apply`.
- **`coursive-app://` deep links**: produced by `daemon/internal/portable` for exported Markdown; received by the app over the `coursive/links` method channel (Linux runner, Android `MainActivity`).
- **Release package**: [build.yml](../.github/workflows/build.yml) places `coursive-daemon` and `agent/` next to the app executable (in `Contents/MacOS` and `Contents/Resources` on macOS), matching the discovery order above.
- **Android guest**: every program in the workspace runs through `Workspace.guest` (proot, `env -i`, the files folder bound at its own path, native programs at `/opt/coursive`); paths the daemon reports are valid in the app.

## Invariants

[Native widget cards](decisions/0136-native-widget-cards.md) live in canvas records. The daemon validates source, responses, edits and undo. The assistant host proposes artwork and interactive examples. The drawer keeps these changes pending for review. Flutter draws sanitized SVG directly. It activates at most one offline HTML view, isolated from the daemon and plugin sessions. The [host contract](specs/0032-ui-extension-protocol.md#offline-canvas-host) limits messages to local state, layout and validated study destinations.

- Credentials never leave the daemon unsealed, and nothing logs or returns them.
- The core contains no knowledge of a specific institution or course platform.
- [Model access](specs/0044-provider-access.md) is device-specific. Subscription failures cannot fall through to a paid key.
- [Branch changes](specs/0045-chat-branches.md) do not run tools. [Attachment collection](specs/0046-chat-attachments.md) excludes published originals and waits for a complete exchange.
- Long-running daemon work takes a `context.Context` and stops on cancellation; asynchronous Flutter callbacks check `mounted` before touching `BuildContext`.

## Conventions

- New behavior goes on documented extension points; a decision record is required when a core-flow change chooses among meaningful alternatives.
- Explicit > implicit at boundaries: defaulting is an explicit step in the owning implementation, never a hidden fallback.
- UI spacing, shape and motion come from `app/lib/theme/tokens.dart` rather than literals.
- Glass (`GlassSurface`) is reserved for chrome that floats over content: the phone dock and its assistant button, the tablet and desktop rail, canvas docks, the canvas composer and shelf, and the toast. Pages, cards and lists stay tonal Material 3 surfaces. On phones the dock floats over the tab's root page, shrinks to the current tab while the page scrolls down and hides on pushed pages and while the keyboard is open. Its selection is a lens inset 4 dp in the pill with the pill's corner less the inset, so the two stay concentric; pressing and sliding along the dock carries the lens under the finger with a tick per tab and selects on release. Root pages add `MediaQuery.paddingOf(context).bottom` to their last scroll padding so content clears the dock. The rail pins its leading and trailing controls; on short windows the brand hides, then labels give way to tooltips, then destinations scroll with a fade at the edge that has more. Which pages it shows, and in what tiers, follows [decision 0120](decisions/0120-navigation-tiers.md).
- Brief feedback is a glass toast (`showToast`, [decision 0124](decisions/0124-glass-toast.md)), never a Material snackbar. `ToastHost` in the app builder keeps one pill above every route, dialog and sheet, hanging from the top edge of every window (below the status bar on phones, clear of the dock). Each toast has a kind (info, success, warning, error) that sets its colours, how long it stays and its badge: an M3 Expressive shape from `organic_shapes.dart` with a glyph drawn in place, both animated once as the toast arrives; a new toast replaces the current one in place and counts repeats. Hovering, dragging or opening a long message pauses it; swiping it up or sideways dismisses it, and pulling it down opens a cut-off message. Tests find it with `test/support/toasts.dart`.
- User-visible text comes from `app/lib/l10n/app_zh.arb` (`l10n.<key>`, placeholders for values) rather than string literals in widgets; edit the ARB file and run `flutter gen-l10n`. Copy names UI elements and paths in 「」, starts failures with 无法, and calls this device 本机.

## Change procedure

1. Trace the current owners of the flow you change.
2. For a risk-boundary change, obtain an Approved spec in [docs/specs/](../docs/specs/).
3. Record durable design choices in [docs/decisions/](../docs/decisions/) when genuine alternatives exist.
4. Update this document and the owning module docs in the same change.
5. Run the gates; add the smallest sufficient evidence for the behavior and risk, not tests for line count.
