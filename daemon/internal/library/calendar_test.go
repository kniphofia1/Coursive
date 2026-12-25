package library

import (
	"errors"
	"strings"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/calendar"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestCalendarReviewIsIdempotent(t *testing.T) {
	l, _ := openLib(t)
	ctx := t.Context()
	event := "BEGIN:VEVENT\r\nUID:seminar\r\nSUMMARY:Reading\r\nDTSTART:20260901T080000Z\r\nEND:VEVENT\r\n"
	parse := func(v string) []store.ScheduleItem {
		rows, e := calendar.Parse("BEGIN:VCALENDAR\r\nVERSION:2.0\r\n"+v+v+"END:VCALENDAR\r\n", time.UTC)
		if e != nil || len(rows) != 1 {
			t.Fatal(rows, e)
		}
		return rows
	}
	check := func(rows []store.ScheduleItem, op string) string {
		p, e := l.ImportCalendar(ctx, rows, "")
		if e != nil || len(p.Changes) != 1 || p.Changes[0].Action != op {
			t.Fatal(p, e)
		}
		return p.Token
	}
	apply := func(rows []store.ScheduleItem, op string) {
		if _, e := l.ImportCalendar(ctx, rows, check(rows, op)); e != nil {
			t.Fatal(e)
		}
	}
	rows := parse(event)
	apply(rows, "add")
	apply(rows, "skip")
	moved := parse(strings.ReplaceAll(event, "080000", "090000"))
	apply(moved, "update")
	apply(moved, "skip")
	token := check(rows, "update")
	old, e := l.Store.ScheduleItem(ctx, rows[0].ID)
	if e != nil {
		t.Fatal(e)
	}
	edit := old
	edit.Detail = "keep my notes"
	if e = l.SaveScheduleItem(ctx, edit, &old); e != nil {
		t.Fatal(e)
	}
	if _, e = l.ImportCalendar(ctx, rows, token); !errors.Is(e, store.ErrScheduleChanged) {
		t.Fatal(e)
	}
	apply(rows, "conflict")
	all, e := l.Store.Schedule(ctx, store.ScheduleQuery{})
	if e != nil || len(all) != 1 || all[0].Detail != edit.Detail || all[0].DueTime != "09:00" {
		t.Fatal(all, e)
	}
}

func TestCalendarSpacesReplayAndShrink(t *testing.T) {
	l, _ := openLib(t)
	ctx := t.Context()
	parse := func(course, count string) []store.ScheduleItem {
		feed := "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VEVENT\r\nUID:lesson\r\nSUMMARY:Class\r\nDTSTART:20260901T080000Z\r\nRRULE:FREQ=WEEKLY;COUNT=" + count + "\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
		rows, err := calendar.ParseInSpace(feed, time.UTC, "scope-"+course, course)
		if err != nil {
			t.Fatal(err)
		}
		return rows
	}
	for _, course := range []string{"a", "b", ""} {
		rows := parse(course, "3")
		preview, err := l.ImportCalendar(ctx, rows, "")
		if err != nil || len(preview.Changes) != 3 {
			t.Fatal(preview, err)
		}
		for _, c := range preview.Changes {
			if c.Action != "add" || c.Item.CourseID != course {
				t.Fatal(c)
			}
		}
		for range 2 {
			if _, err = l.ImportCalendar(ctx, rows, preview.Token); err != nil {
				t.Fatal(err)
			}
		}
	}
	review, err := l.ImportCalendar(ctx, parse("a", "1"), "")
	if err != nil || len(review.Changes) != 3 || review.Changes[1].Action != "stale" || review.Changes[2].Action != "stale" {
		t.Fatal(review, err)
	}
	rows, err := l.Store.Schedule(ctx, store.ScheduleQuery{})
	if err != nil || len(rows) != 9 {
		t.Fatal(rows, err)
	}
}
