# Product philosophy

Coursive is a local-first, multimodal study workspace. Start with something worth learning, keep the source close to the work and leave a route back from an experiment. The learner owns the materials, chooses a model when assistance is useful and decides what to keep.

## Six product principles

1. **Begin with the first object.** A paper, a word list, an audio clip or an empty canvas is enough to start. Personal Space is implicit.
2. **Keep provenance visible.** A quotation links to its passage. A transcript links to time. A card keeps its source when moved.
3. **Let learners arrange ideas.** A canvas connects writing, pages, diagrams, conversations and retrieval practice without prescribing a course structure.
4. **Make the assistant inspectable.** Show selected context, attachments, progress and proposed writes. Let the learner interrupt and revisit answers.
5. **Preserve the choice to change direction.** Keep alternate branches, expose supported undo actions and warn before a change affects linked work.
6. **Keep extensions optional.** Preview the interaction and permissions before installing. A saved card retains readable content when its renderer disappears.

## Space model

A space owns three peer collections. Materials hold originals and composite resources. Canvases arrange cards, ink and connections. Conversations retain questions, branches and evidence. A course adds teaching weeks, a timetable, session metadata and optional learning-platform bindings. A lecture is a timeline material with video, subtitles, courseware and a default canvas. One space can refer to another space's work without acquiring its permissions.

An unassigned notebook belongs to Personal Space. Moving ownership keeps its identity. Archiving preserves the collection, trash allows restoration and dissolution returns the assets to Personal Space. See the [ownership contract](specs/0043-space-ownership.md).

## Six architectural commitments

1. **Make files recoverable.** Keep originals and portable records in the learner's storage. Rebuild derived indexes from those records.
2. **Resolve stable identities.** Translate legacy course and notebook identities at the boundary. Publish ownership changes atomically.
3. **Separate storage from interpretation.** The daemon controls files and credentials. A model request receives only the context assembled for that interaction.
4. **Persist decisions.** Use run identifiers, revision checks, approvals and receipts for writes. Selecting a conversation branch never applies or reverses a tool call.
5. **Bound every extension.** Verify distribution metadata and packages, check the runtime and require consent for privileges. An old course grant stays within its course.
6. **Tolerate partial delivery.** Keep unresolved references visible, retry reads and delay collection until a complete synchronization round and a grace period.

## Eight extension types

| Type | Typical entry | Effect |
|---|---|---|
| Assistant workflow (Skill) | Chat composer | Guide a proof through a sequence of questions |
| Card | Canvas | Review a prompt and reveal its answer |
| View | Reader | Navigate a document by chapter |
| Selection action | Text selection | Look up a term without losing the sentence |
| Source | Material import | Connect a course or import linked media |
| Compute service | Page reader | Produce searchable text from a scan |
| Automation | Settings | Collect due work at a chosen time |
| Connector | Share menu | Send approved fields to another service |

These are discovery categories. One package can contribute several capabilities. The [gallery contract](specs/0048-plugin-discovery.md) distinguishes examples from available packages.

## Five non-goals

1. Requiring a hosted account or a connected campus platform to read local files.
2. Treating a video session as the prerequisite for learning.
3. Running a model, purchasing API usage or publishing work without a learner's choice.
4. Executing a preview or granting a plugin access to the entire library by default.
5. Promising that conversation navigation reverses external changes or that a disconnected device has received a file.

See [architecture](architecture.md) for process boundaries and [overview](overview.md) for the documentation map.
