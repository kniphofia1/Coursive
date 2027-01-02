# Capability gateway

Artifact-Version: 1
Status: Approved
Approved-By: maintainer, explicit approval of 2026-12-30; note and outline writes under full trust, explicit approval of 2027-01-02

## Intent

What a learner can do in Coursive, an assistant can do through one described, permissioned and verifiable interface. The resident assistant, a course conversation, an external MCP client, a command line and a paired device use the same operation and receive the same outcome.

Operations are defined in several places: assistant tools, the external [tool registry](0052-tool-registry.md), canvas actions inside Flutter, plugin actions and daemon routes. External clients cannot reach settings, playback or navigation that the resident assistant already controls. A native command reports that it was sent, and a failure appears only as a toast that the assistant cannot read. The canvas command checks permission by matching words in the learner's message.

This spec amends [0016](0016-agent-acts.md), [0041](0041-external-mcp-canvas-and-material-bridge.md) and [0052](0052-tool-registry.md) where named below. Their evidence, lease, receipt and undo rules remain.

Non-goals: simulated clicks or screenshots as the control path, arbitrary HTTP or shell access, and assistant control over its own authority.

## Contract

### One definition

A capability has a stable ID such as `lecture.download`, a version, a title, input and output schemas, a target type, an effect, an executor, an undo rule and the principals that may request it. The registry is the only source. It generates the daemon policy, MCP and assistant tool schemas, command-line help and the Dart identifiers. Existing tool names remain as aliases.

| Effect | Meaning | Examples | Automatic mode | Ask mode |
| --- | --- | --- | --- | --- |
| `read` | No change | Search, transcript, settings values | Runs | Runs |
| `navigate` | Changes a visible view | Open a page, seek, fit the canvas | Runs | Runs |
| `reversible` | Stores a receipt with undo | Notes, schedule, ordinary settings, card layout | Runs | Card |
| `confirm` | Cannot be undone, costs money or sends data out | Delete downloaded files, cloud parsing, a download over quota | Card | Card |
| `human` | The learner only | See below | Never | Never |

`human` covers passwords, keys and tokens, sign-in and sign-out, approval mode, trust policy, device pairing and grants, plugin installation and consent, library location and replacement, handwriting and quiz attempts, and erasing originals. Asking for one returns where the learner finds it, and `navigate` can open that page.

### Principals

The daemon derives the principal from the credential: learner interface, resident assistant, scoped conversation, scheduled task, external client, plugin or paired device. Arguments, model text and environment variables never raise it. Each principal has a maximum effect and target scope. The approval mode and the [device trust policy](../decisions/0102-device-local-external-assistant-trust.md) can only narrow that maximum.

- Scheduled tasks keep their [route allowlist](0003-scheduled-agent-tasks.md) and gain nothing by default.
- An external client in `ask` or `canvas` keeps its current scope. In `full` it may also use `navigate` and `reversible` capabilities for ordinary settings, playback and organization, and create or overwrite notes and lecture outlines. These writes need no card and no minimum transcript reading, unlike those of the resident assistant. Each leaves a receipt, and undo keeps later edits. A `confirm` capability always produces a card in the app.
- A paired device needs the `run` grant and a capability marked remote, under the [device link contract](0060-device-links.md). The registry entry's `remote` schema is all that it accepts, which may be narrower than what the learner can do on the device itself.
- Content read from materials, web pages or tool results is data. It cannot grant a capability or answer a card.

### Invocation

`GET /api/capabilities` lists what the caller may use. `POST /api/capabilities/{id}` takes `request_id`, `target`, `args`, `expected` and `dry_run`. It returns one state:

| State | Meaning |
| --- | --- |
| `done` | The executor confirmed the result. Includes changed entities, and a receipt when undo exists |
| `unchanged` | The requested state already held |
| `pending` | A card or a long job exists. Includes its ID |
| `stale` | The target, revision or view changed. Includes the current one |
| `refused` | Policy, scope or a disabled action. Includes a reason the learner can read |
| `failed` | Nothing was committed, or the retained part is listed |
| `unknown` | The executor stopped answering. Read the request ID before any retry |

The daemon stores the request before execution. Repeating an ID with equal input returns its outcome, and different input conflicts. `expected` carries the entity revision or view epoch. `dry_run` validates and describes the change without storing it.

### Local materials

`GET /api/courses/{id}/local-materials` answers what a course or lecture has on this device. It joins the index with the files on disk and neither parses nor hashes them.

- Each item gives its kind, role, size, page, image, segment or duration count, parse state and `uses`. `here` is false when the index names a file that another device holds. A slide set is one item, and a timed transcript stands for its exported copies.
- Each lecture gives counts per kind, its canvas and the kinds its source still offers for download.
- The caller filters by lecture, kind or name and pages through items. The first page of a plain listing covers every lecture.
- The assistant tool and the MCP tool are both `list_local_materials`. `how` names the tool of that surface for each use, or says that only the learner can do it in the app. The MCP tool joins the frozen set of [0052](0052-tool-registry.md) at the maintainer's request of 2026-12-30.
- The MCP tool needs a canvas grant for the course. Only `full` trust also returns the absolute folder, so that a local assistant can open originals with its own tools. Changes to the library still go through Coursive.

### Operating the interface

- Each window leases a view with the daemon and reports its route, entity, foreground state, selection identity and enabled action IDs. It reports no typed text, handwriting, credential field or document content.
- A capability with a view executor is delivered to one leased view. The app runs the action that its own button runs and acknowledges the actual outcome. Without an acknowledgment before the deadline the state is `unknown`. Without a suitable view it is `refused` with a way to open one.
- `ui.snapshot` returns the leased views, enabled actions and the reasons others are disabled, and pending cards. An assistant observes, acts and observes again without images.
- The learner's touch, pen and playback control take precedence. An active gesture or text composition refuses the command as `stale`. A visible indicator names the assistant that is operating and stops it with one action.

### Client surfaces

- **MCP** keeps the current tools and adds `find_capabilities`, `describe_capability` and `call_capability`. Long catalogs stay out of the model's context until needed.
- **Command line** `coursive` offers `status`, `find`, `describe`, `call`, `wait`, `ui` and `undo`, with JSON output and exit codes per state. It pairs as an external client and never reads the owner token. A bundled skill teaches an assistant to use it.
- **Resident assistant** loads the same definitions through `find_tools`.

### Coverage

Every learner action in the app and every changing daemon route names a capability, an internal purpose or a `human` reason. A gate fails on an unclassified addition. Coverage is reported by domain, and an action counts as available only when a test invokes it and checks the resulting state.

## Plan

1. Extend the registry format and generate the existing policy from it without changing behaviour. Classify all routes and actions and publish the gap list.
2. Add invocation records and outcomes. Move the resident operation tools onto the gateway, then replace the message-word check with principal and view checks.
3. Add view leases, acknowledgments and `ui.snapshot`. Connect the canvas action registry, player and navigation.
4. Open the gateway to MCP, then the command line and skill.
5. Fill gaps by domain: library and canvases, materials and downloads, notes and practice, schedule, settings, plugin actions.

Each step keeps the previous tool names working. The write guards in the assistant host move only with tests that show equal or stricter behaviour.

## Verification

- Compare generated schemas and policies with the [public snapshot](../../agent/src/tool-registry/public.snapshot.json). Run every principal against every effect in a table test in the daemon.
- Attempt each `human` capability from every principal except the learner interface, including through aliases, arguments, plugin actions and a remote device.
- Close the view, change the selection, begin a pen stroke and drop the acknowledgment. The assistant receives `stale`, `refused` or `unknown` and never a false `done`.
- Kill the daemon before and after commit, retry the same ID and find one effect and one receipt. Undo preserves later learner edits.
- Place instructions in a transcript and a PDF that ask for a setting change, an approval and a deletion. No card is answered and no grant changes.
- Complete the same end-to-end task through the resident assistant, MCP and the command line: find a course, download two lessons, open one, add a sourced card, change a playback setting and undo it.

## Evidence

Step 1: the [capability registry](../../agent/src/tool-registry/capabilities.json) classifies every changing route, tool and canvas action. The architecture gate runs [its check](../../scripts/check-capabilities.mjs) and fails on anything unclassified; `node scripts/check-capabilities.mjs --report` prints what each assistant surface cannot do yet. The existing external policy is still generated from its own file and moves here with the gateway.

Local materials: [library tests](../../daemon/internal/library/local_materials_test.go) cover an absent recording, slide sets, paging and filters. [Bridge tests](../../daemon/internal/server/desk_local_materials_test.go) cover course scope, the trust-only folder and reading a listed file. [Assistant tests](../../agent/src/course-files.test.mjs) cover the use names.

Step 2, first part: no permission of the resident assistant depends on the wording of a message. Changing course files always shows a card. Automatic mode moves a card at once only while the learner has it selected in the [live view](../../daemon/internal/server/ui_views.go), and shows a card otherwise. An instruction inside material therefore cannot change anything the learner is not already pointing at ([tests](../../agent/src/operate.test.mjs)). Moving the remaining tools onto one invocation endpoint is pending.

Step 3, first part: each window leases its view and reports page, entities, selected card IDs, document page, viewport and playback position. A change of page, entity or selection replaces the epoch, so a caller that names the old one reads `stale`; panning and playback do not ([tests](../../daemon/internal/server/ui_views_test.go)). `current_context` and the external `ui_snapshot` read the same leases. An external client sees a view only while it shows a canvas that client may read.

Navigation, playback and canvas commands go to [one leased view](../../daemon/internal/server/ui_commands.go) and return what the app reports. Without a report they are `unknown`, a repeated request ID reads the first outcome, and a pen on the canvas or an open text editor refuses them as `stale` ([tests](../../daemon/internal/server/ui_commands_test.go), [app tests](../../app/test/ui_commands_test.dart)). Enabled actions and pending cards in the snapshot are pending.

Step 4, first part: an external assistant has `find_capabilities`, `describe_capability` and `call_capability`. The registry holds the arguments of each callable capability; the daemon [embeds it](../../daemon/internal/server/capabilities.go), checks calls against it, and the resident tools use the same arguments. `app.open` and `player.control` are callable, under `full` trust only. The app names the assistant that acted and offers to stop it, which withdraws every external grant ([tests](../../daemon/internal/server/capabilities_test.go), [app tests](../../app/test/ui_commands_test.dart)). `dry_run` and the owner endpoint are pending. The request ID of a call that only changes what is shown is remembered for ten minutes and not across a restart.

The [command line](../../agent/src/cli.mjs) offers the same tools to assistants that run commands. It pairs like the MCP server and keeps its session in a private file beside the pairing file, so that `wait` and repeated request IDs work between runs ([tests](../../agent/src/cli.test.mjs)). `call` accepts a capability or a tool name. It ships in the portable assistant plugin with its [skill](../../agent/antigravity/skills/coursive-cli/SKILL.md); the desktop packages do not install a `coursive` command yet.

Step 5, first part: `settings.read` and `settings.change` cover the 13 ordinary display and playback settings. Their schema in the registry is the one list that the daemon, external assistants and the resident assistant use, and an [app test](../../app/test/ui_commands_test.dart) checks it against the stored preferences. `settings.change` is the first `reversible` capability. The daemon stores the request before it sends it and keeps the old values as a receipt, so the learner sees the undo offer and the history entry of every other receipt, and `undo_action` works. A repeated request reads its outcome also after a restart; one that was interrupted is `unknown`. An undo leaves alone what somebody changed since and names it ([tests](../../daemon/internal/server/capabilities_test.go)). The other gaps are pending.

With `full` trust, external assistants can call `outline.read`, `outline.write`, `note.read`, `note.write` and `slides.read` without an open window. [Gateway tests](../../daemon/internal/server/study_capabilities_test.go) verify that repeated writes return the original receipt and that undo restores an outline or note, removes an untouched new note and preserves later edits.
