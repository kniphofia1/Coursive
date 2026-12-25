# Review calendar and assignment changes

Artifact-Version: 1
Status: Implemented
Review: Requested behavior pending upstream review.

## Intent

A learner can start offline with one create button, import calendar events or review changes to linked assignments. Suggested dates from study materials continue to require confirmation.

## Contract

Preview and confirm use the same request. Confirmation includes the preview digest and recomputes the diff against current state. A stale preview fails. Calendar events belong to Personal or the selected course. Store the UID digest and occurrence ordinal in the ID. Maintain a separate imported-field hash alongside the existing user source and mirror it in schedule.json. A local edit wins on conflict. Re-import preserves completion. Import does not delete absent calendar entries.

Assignment IDs stay scoped to the source. Read through the existing LMS provider. A successful empty assignment list can cancel a deadline. Keep local notes on reschedule, preserve a cancelled item with a note as a conflict and retain cached data on a failed course read. No remote mutation is performed.

Each calendar row is keyed by canonical Personal or course space, UID and occurrence index. Recurrence expands on the DTSTART wall clock. UTC and TZID exceptions are compared as instants. Floating exceptions inherit the master zone. The importer stores wall time in the device zone at import. A later device zone change leaves stored times alone until a fresh preview is applied. Date-only events retain their source day.

A shorter series labels surplus instances as obsolete and keeps them. A changed UID is a new series. Invalid event content reports its one-based VEVENT position. Replay of the approved token is a no-op while the recorded result remains current. LMS local notes are persisted in the local override file. Both clients use the same guarded note edit route.

## Plan

Use [go-ical](../../daemon/third_party/go-ical.LICENSE) for parsing and [rrule-go](../../daemon/third_party/rrule-go.LICENSE) for recurrence. Both dependencies carry MIT notices. Convert wall time through IANA or VTIMEZONE transitions. The 2 MiB limit and 1,000 occurrences bound previews. Open-ended series span two years from their first date. Subdaily frequencies are unsupported.

## Verification

Check local edits between preview and confirmation, repeated imports, daylight saving transitions, changes in deadlines and assignment cancellation.

## Evidence

[Calendar](../../daemon/internal/calendar/calendar_test.go), [mirror](../../daemon/internal/library/calendar_test.go), [simulated LMS](../../daemon/internal/lms/assignment_review_test.go) and [empty page](../../app/test/schedule_import_test.dart).
