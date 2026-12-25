package store

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
)

type CalendarChange struct {
	Action string        `json:"action"`
	Item   ScheduleItem  `json:"item"`
	Before *ScheduleItem `json:"before,omitempty"`
}
type CalendarReview struct {
	Token   string           `json:"token"`
	Changes []CalendarChange `json:"changes"`
}

func calendarDigest(v any) string {
	b, _ := json.Marshal(v)
	return fmt.Sprintf("%x", sha256.Sum256(b))
}
func calendarSource(row ScheduleItem) string {
	return "ics:" + calendarDigest([]string{row.Title, row.Kind, row.Detail, row.CourseID, row.DueDate, row.DueTime})
}
func calendarPreview(ctx context.Context, db querier, rows []ScheduleItem) (CalendarReview, error) {
	out := CalendarReview{Changes: []CalendarChange{}}
	series := map[string]bool{}
	incoming := map[string]bool{}
	for _, row := range rows {
		if i := strings.LastIndexByte(row.ID, '-'); i > 3 {
			series[row.ID[:i]] = true
		}
		incoming[row.ID] = true
		if !strings.HasPrefix(row.ID, "ics-") {
			return out, ErrScheduleChanged
		}
		row.Source = "user"
		row.ImportHash = calendarSource(row)
		change := CalendarChange{Item: row, Action: "add"}
		before, err := readScheduleItem(ctx, db, row.ID)
		if err == nil {
			change.Before = &before
			change.Item.Done = before.Done
			change.Item.CreatedAt = before.CreatedAt
			switch {
			case row.ImportHash == before.ImportHash:
				change.Action = "skip"
			case before.ImportHash != calendarSource(before):
				change.Action = "conflict"
			default:
				change.Action = "update"
			}
		} else if !errors.Is(err, sql.ErrNoRows) {
			return out, err
		}
		out.Changes = append(out.Changes, change)
	}
	// A smaller recurrence is advisory only. Never infer that an absent
	// series or a changed UID authorizes removal.
	if len(series) > 0 {
		prior, err := readSchedule(ctx, db, ScheduleQuery{}, -1)
		if err != nil {
			return out, err
		}
		for _, item := range prior {
			i := strings.LastIndexByte(item.ID, '-')
			if i > 3 && series[item.ID[:i]] && !incoming[item.ID] && strings.HasPrefix(item.ImportHash, "ics:") {
				out.Changes = append(out.Changes, CalendarChange{Action: "stale", Item: item})
			}
		}
	}
	out.Token = calendarDigest(out.Changes)
	return out, nil
}
func (s *Store) CalendarPreview(ctx context.Context, rows []ScheduleItem) (CalendarReview, error) {
	return calendarPreview(ctx, s.DB, rows)
}

// A receipt pairs the exact approved token with the resulting preview
// digest. An intervening local edit changes that digest and must still fail.
func (s *Store) CalendarApplied(ctx context.Context, expected, current string) (bool, error) {
	var result string
	err := s.DB.QueryRowContext(ctx, "SELECT value FROM meta WHERE key=?", "calendar.applied."+expected).Scan(&result)
	if errors.Is(err, sql.ErrNoRows) {
		return false, nil
	}
	return current == result, err
}

// Rebuild the diff inside the mirror transaction so a stale preview cannot
// overwrite a local edit made after the file picker returned.
func (s *Store) ApplyCalendar(ctx context.Context, token string, rows []ScheduleItem, expected string, publish func([]ScheduleItem) error) error {
	return s.mirrorSchedule(ctx, token, func(tx *sql.Tx) error {
		review, e := calendarPreview(ctx, tx, rows)
		if e != nil {
			return e
		}
		if review.Token != expected {
			return ErrScheduleChanged
		}
		for _, change := range review.Changes {
			switch change.Action {
			case "add", "update":
				if e = putScheduleItem(ctx, tx, change.Item); e != nil {
					return e
				}

			}
		}
		after, e := calendarPreview(ctx, tx, rows)
		if e != nil {
			return e
		}
		_, e = tx.ExecContext(ctx, "INSERT OR REPLACE INTO meta(key,value) VALUES(?,?)", "calendar.applied."+expected, after.Token)
		return e
	}, publish)
}
