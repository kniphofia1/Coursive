# Assistant course workspace

Artifact-Version: 1
Status: Approved
Approved-By: local deployment owner, explicit implementation request on 2026-11-26

## Intent

Let the student delegate everyday actions in the Coursive library and on open course pages.

## Contract

The pi host provides Coursive commands for the active course or a course the student names. Tool arguments never select an arbitrary endpoint or a machine path. The application owns permissions, plugin grants and runtime configuration. Other assistant surfaces keep their existing read scopes.

The host stages native commands and library writes in Ask mode. Editing an original, changing several files or records, permanent deletion and external sharing always require user confirmation. A pending or dismissed proposal has no library effects. The confirmation identifies the affected files or records. Generated outlines and their undo check the current chapters and portable text before replacing them. Applying a proposal revalidates the original version, ownership and destination. Material operations follow [0036](0036-course-material-tools.md).

The course tools are `list_course_files`, `read_course_file`, `organize_course_files`, `create_course_folder`, `prepare_course_review` and `pin_course_note`. A personal schedule edit shows the old and new values and checks ownership and the affected fields at apply and undo. Confirmed removal of an assistant-created entry checks the saved confirmation against the current row in the daemon deletion transaction. Revising a note or handout shows changed lines and checks the expected title and body in both directions. Moving a card offers a reverse move while its position matches. Creating a note or folder, pinning a reference, preparing a handout and dispatching a resize or PDF view/page command require a confirmation that describes the limits of chat undo. A new note uses a receipt tied to its confirmation card so retry can recover it without reversing later edits.

Changing or undoing completion for a learning-platform assignment passes the saved schedule fields as `base` with the new `done` value. The daemon checks assignment visibility, title, linked course, deadline and effective completion under the lock that writes the override. Changed assignments return conflict. The regular schedule controls continue to send just `done` or `hidden: false`.

The host reads the exact record with `GET /api/schedule/{id}` when preparing a schedule proposal. Hidden assignments and absent IDs are unavailable. Apply and undo each send the saved `base` through the schedule patch route. Conflicts require preparing a new operation.

New schedule cards use the creation operation endpoint. The receipt records either the new row's stable ID or the exact existing row selected by schedule deduplication. A retry reads that row by ID. A hidden, deleted or unavailable row cannot cause the same card to create another one. When the exact resource recorded for a note, quiz or schedule card is unavailable, the creation status returns HTTP 410. The assistant lets the user dismiss that card.

Course review saves an editable Markdown note under the course’s selected lecture, then pins one reference to it on the chosen lecture canvas. The canonical note and card have stable identities. Retry repairs a missing card, preserves existing content and reports a conflict if the target identity belongs to another object. Card geometry and existing ink remain user-owned. The model organizes course material and writes the explanation using verified source IDs. The host produces the links. The user can change the teaching instructions from assistant preferences. When only part of the course is readable, the handout identifies its coverage.

The host builds a concept outline from the available lecture catalogs and checkpoints each completed chapter under the selected model and its source revisions. Reopening the saved note bypasses generation. Explicit revision presents the proposed change for confirmation against the title and body read. Changing writing preferences can reuse the evidence cache.

## Plan

Register typed pi tools, reuse daemon library commands and route active canvas commands through Flutter’s player and transform handlers.

## Verification

Verify the course review and retry, unchanged student edits, source navigation, declined proposals, unauthorized scope, ordinary settings and player/PDF actions. Compare versions on macOS, Windows and Android. Use fake course data for tests and the student's real course for installed acceptance.

## Evidence

[Note and schedule tests](../../agent/src/workspace-writes.test.mjs), [assignment confirmation tests](../../daemon/internal/server/lms_done_test.go), [agent operation tests](../../agent/src/operate.test.mjs), [source grounding tests](../../agent/src/builtin-skills.test.mjs) and [authenticated library tests](../../daemon/internal/server/course_files_test.go) cover confirmations, course ownership and retry.
