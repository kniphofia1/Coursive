# Record schedule creation and exact matches

## Status

Accepted

Class: architecture

## Context and Problem Statement

Creating a schedule item can commit before the assistant records the result. Deduplication by date and title can find the same record on an immediate retry. Renaming, moving or deleting that record makes the match unstable.

## Decision Drivers

One operation card identifies one result. A new result can be a local row or a match to an existing personal or learning-platform row. A match must avoid altering the existing row. Manual creation and stored cards without a receipt use the original API.

## Considered Options

- Continue retrying by deduplication across the current schedule.
- Record the created or matched ID alongside the existing schedule transaction.

## Decision Outcome

New schedule cards share the creation receipt protocol and the schedule's existing matching rules. A creation journals the stable row and the receipt. A match journals only the receipt with the selected ID. The receipt compares the original request digest and resolves the selected ID on replay. The result can be unavailable if the row was hidden, deleted or is still synchronizing. An indexed or portable row without its expected receipt also blocks a second creation.

## Pros and Cons of the Options

Searching by current schedule fields can choose a different result on replay. Recording the exact selection preserves later edits and does not re-create removed data. The receipt remains useful after removal. Independent offline updates still depend on the schedule snapshot's synchronization rules.

## Links

- [Assistant schedule contract](../specs/0037-assistant-course-workspace.md)
- [Schedule creation receipts](../../daemon/internal/courses/schedule_operations.go)
- [Schedule HTTP regressions](../../daemon/internal/server/schedule_operations_test.go)
