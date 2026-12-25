package calendar

import (
	"strings"
	"testing"
	"time"
)

const daylight = `BEGIN:VCALENDAR
VERSION:2.0
BEGIN:VTIMEZONE
TZID:Campus
BEGIN:STANDARD
DTSTART:19701101T020000
TZOFFSETFROM:-0400
TZOFFSETTO:-0500
RRULE:FREQ=YEARLY;BYMONTH=11;BYDAY=1SU
END:STANDARD
BEGIN:DAYLIGHT
DTSTART:19700308T020000
TZOFFSETFROM:-0500
TZOFFSETTO:-0400
RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=2SU
END:DAYLIGHT
END:VTIMEZONE
BEGIN:VEVENT
UID:algebra
DTSTART;TZID=Campus:20260302T090000
RRULE:FREQ=WEEKLY;COUNT=3
EXDATE;TZID=Campus:20260316T090000
SUMMARY:Alge
 bra
END:VEVENT
BEGIN:VEVENT
UID:holiday
DTSTART;VALUE=DATE:20260317
SUMMARY:Holiday
END:VEVENT
END:VCALENDAR
`

func TestTimezonesAndRecurrence(t *testing.T) {
	for _, feed := range []string{daylight, strings.ReplaceAll(daylight, "TZID=Campus", "TZID=America/New_York")} {
		rows, e := Parse(feed, time.UTC)
		if e != nil || len(rows) != 3 || rows[0].Title != "Algebra" || rows[0].DueTime != "14:00" || rows[1].DueTime != "13:00" || rows[1].DueDate != "2026-03-09" || rows[2].DueTime != "" {
			t.Fatal(rows, e)
		}
	}
}
func TestInvalidOrExpensiveFeedFailsClosed(t *testing.T) {
	for _, f := range []string{"no", strings.ReplaceAll(daylight, "TZID=Campus", "TZID=Missing"), strings.ReplaceAll(daylight, "WEEKLY", "SECONDLY")} {
		if _, err := Parse(f, time.UTC); err == nil {
			t.Fatal(f)
		}
	}
}

func TestExceptionsCompareInstants(t *testing.T) {
	feed := strings.Replace(daylight, "EXDATE;TZID=Campus:20260316T090000", "EXDATE;TZID=Asia/Tokyo:20260316T220000", 1)
	extra := "BEGIN:VEVENT\nUID:algebra\nRECURRENCE-ID:20260309T130000Z\nSTATUS:CANCELLED\nEND:VEVENT\n"
	feed = strings.Replace(feed, "END:VCALENDAR", extra+"END:VCALENDAR", 1)
	rows, err := Parse(feed, time.UTC)
	if err != nil || len(rows) != 2 || rows[0].DueTime != "14:00" {
		t.Fatal(rows, err)
	}
	moved := strings.Replace(feed, "STATUS:CANCELLED", "DTSTART;TZID=Asia/Tokyo:20260309T230000", 1)
	rows, err = Parse(moved, time.UTC)
	if err != nil || len(rows) != 3 || rows[1].DueTime != "14:00" {
		t.Fatal(rows, err)
	}
	if _, err = Parse(strings.Replace(daylight, "SUMMARY:Holiday", "SUMMARY:", 1), time.UTC); err == nil || !strings.Contains(err.Error(), "2 个 VEVENT") {
		t.Fatal(err)
	}
}
