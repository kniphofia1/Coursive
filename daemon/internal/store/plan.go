package store

import (
	"cmp"
	"context"
	"database/sql"
	"errors"
	"slices"
	"strings"
)

// ---- schedule ----

type ScheduleItem struct {
	ImportHash string `json:"import_hash,omitempty"`
	// LocalNote is projected from the LMS override in lms.json. Personal schedule rows never store it.
	LocalNote string `json:"local_note,omitempty"`
	ID        string `json:"id"`
	Kind      string `json:"kind"`
	Title     string `json:"title"`
	Detail    string `json:"detail"`
	DueDate   string `json:"due_date"`
	DueTime   string `json:"due_time"`
	CourseID  string `json:"course_id"`
	LectureID string `json:"lecture_id"`
	TMs       int64  `json:"t_ms"`
	Quote     string `json:"quote"`
	Source    string `json:"source"`
	Done      bool   `json:"done"`
	CreatedAt int64  `json:"created_at"`
	UpdatedAt int64  `json:"updated_at"`
	// Derived
	CourseTitle string `json:"course_title"`
	Lecture     string `json:"lecture"`
	URL         string `json:"url,omitempty"` // web page of a learning-platform assignment
}

// CompareScheduleItems matches the date, time and creation ordering of the
// schedule list. Equal rows keep their source order when results are combined.
func CompareScheduleItems(a, b ScheduleItem) int {
	if order := cmp.Compare(a.DueDate, b.DueDate); order != 0 {
		return order
	}
	if order := cmp.Compare(a.DueTime, b.DueTime); order != 0 {
		return order
	}
	return cmp.Compare(a.CreatedAt, b.CreatedAt)
}

func normalizedScheduleTitle(s string) string {
	return strings.Map(func(r rune) rune {
		if strings.ContainsRune(" \t,，。.、:：;；!！?？\"“”'‘’()（）《》", r) {
			return -1
		}
		return r
	}, s)
}

func (s *Store) PutScheduleItem(ctx context.Context, it ScheduleItem) error {
	return putScheduleItem(ctx, s.DB, it)
}

func putScheduleItem(ctx context.Context, q querier, it ScheduleItem) error {
	t := now()
	if it.UpdatedAt > 0 {
		t = it.UpdatedAt
	}
	if it.CreatedAt == 0 {
		it.CreatedAt = t
	}
	_, err := q.ExecContext(ctx, `INSERT INTO schedule(id,kind,title,detail,due_date,due_time,course_id,lecture_id,t_ms,quote,source,done,created_at,updated_at,import_hash)
 VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET kind=excluded.kind,title=excluded.title,detail=excluded.detail,
 due_date=excluded.due_date,due_time=excluded.due_time,course_id=excluded.course_id,lecture_id=excluded.lecture_id,t_ms=excluded.t_ms,
 quote=excluded.quote,done=excluded.done,updated_at=excluded.updated_at,import_hash=excluded.import_hash`,
		it.ID, it.Kind, it.Title, it.Detail, it.DueDate, it.DueTime, it.CourseID, it.LectureID, it.TMs, it.Quote, it.Source, it.Done, it.CreatedAt, t, it.ImportHash)
	return err
}

// ErrScheduleChanged reports a patch whose inputs no longer match.
var ErrScheduleChanged = errors.New("日程已变化，请重新查看")

// updateScheduleItem compares input fields, including same-second edits.
func updateScheduleItem(ctx context.Context, q querier, before, after ScheduleItem) error {
	result, err := q.ExecContext(ctx, `UPDATE schedule SET kind=?,title=?,detail=?,due_date=?,due_time=?,course_id=?,done=?,updated_at=?
		WHERE id=? AND source=? AND kind=? AND title=? AND detail=? AND due_date=? AND due_time=? AND course_id=? AND done=?`,
		after.Kind, after.Title, after.Detail, after.DueDate, after.DueTime, after.CourseID, after.Done, now(),
		before.ID, before.Source, before.Kind, before.Title, before.Detail, before.DueDate, before.DueTime, before.CourseID, before.Done)
	if err != nil {
		return err
	}
	n, err := result.RowsAffected()
	if err != nil {
		return err
	}
	if n != 1 {
		return ErrScheduleChanged
	}
	return nil
}

// ScheduleQuery filters schedule items; empty fields match everything.
type ScheduleQuery struct {
	From, To  string // inclusive YYYY-MM-DD bounds
	CourseID  string
	LectureID string
	Open      bool // only items not done
}

func (s *Store) Schedule(ctx context.Context, q ScheduleQuery) ([]ScheduleItem, error) {
	return readSchedule(ctx, s.DB, q, 1000)
}

func readSchedule(ctx context.Context, db querier, q ScheduleQuery, limit int) ([]ScheduleItem, error) {
	where := []string{"1=1"}
	var args []any
	add := func(cond string, v string) {
		if v != "" {
			where = append(where, cond)
			args = append(args, v)
		}
	}
	add("s.due_date>=?", q.From)
	add("s.due_date<=?", q.To)
	add("s.course_id=?", q.CourseID)
	add("s.lecture_id=?", q.LectureID)
	if q.Open {
		where = append(where, "s.done=0")
	}
	args = append(args, limit)
	rows, err := db.QueryContext(ctx, `SELECT s.id,s.kind,s.title,s.detail,s.due_date,s.due_time,s.course_id,s.lecture_id,s.t_ms,s.quote,s.source,s.done,
 s.created_at,s.updated_at,COALESCE(NULLIF(c.alias,''),c.title,''),COALESCE(l.title,''),s.import_hash
 FROM schedule s LEFT JOIN courses c ON c.id=s.course_id LEFT JOIN lectures l ON l.id=s.lecture_id
 WHERE `+strings.Join(where, " AND ")+` ORDER BY s.due_date, s.due_time='' DESC, s.due_time, s.created_at, s.id LIMIT ?`, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []ScheduleItem{}
	for rows.Next() {
		var it ScheduleItem
		if err := rows.Scan(&it.ID, &it.Kind, &it.Title, &it.Detail, &it.DueDate, &it.DueTime, &it.CourseID, &it.LectureID, &it.TMs,
			&it.Quote, &it.Source, &it.Done, &it.CreatedAt, &it.UpdatedAt, &it.CourseTitle, &it.Lecture, &it.ImportHash); err != nil {
			return nil, err
		}
		out = append(out, it)
	}
	return out, rows.Err()
}

func (s *Store) ScheduleItem(ctx context.Context, id string) (ScheduleItem, error) {
	return readScheduleItem(ctx, s.DB, id)
}

func readScheduleItem(ctx context.Context, db querier, id string) (ScheduleItem, error) {
	var it ScheduleItem
	err := db.QueryRowContext(ctx, `SELECT s.id,s.kind,s.title,s.detail,s.due_date,s.due_time,s.course_id,s.lecture_id,s.t_ms,s.quote,s.source,s.done,
 s.created_at,s.updated_at,COALESCE(NULLIF(c.alias,''),c.title,''),COALESCE(l.title,''),s.import_hash
 FROM schedule s LEFT JOIN courses c ON c.id=s.course_id LEFT JOIN lectures l ON l.id=s.lecture_id WHERE s.id=?`, id).
		Scan(&it.ID, &it.Kind, &it.Title, &it.Detail, &it.DueDate, &it.DueTime, &it.CourseID, &it.LectureID, &it.TMs,
			&it.Quote, &it.Source, &it.Done, &it.CreatedAt, &it.UpdatedAt, &it.CourseTitle, &it.Lecture, &it.ImportHash)
	return it, err
}

// CreateScheduleItemMirrored resolves a match in the transaction. A caller
// can publish a receipt for a match without replacing the schedule snapshot.
func (s *Store) CreateScheduleItemMirrored(ctx context.Context, token string, item ScheduleItem, external []ScheduleItem, publish func([]ScheduleItem) error, recordMatch func(ScheduleItem) error) (ScheduleItem, bool, error) {
	matched := errors.New("matching schedule item")
	var existing ScheduleItem
	var duplicate bool
	err := s.mirrored(ctx, token, func(tx *sql.Tx) error {
		if item.Source == "agent" {
			q := ScheduleQuery{From: item.DueDate, To: item.DueDate, CourseID: item.CourseID}
			current, err := readSchedule(ctx, tx, q, -1)
			if err != nil {
				return err
			}
			title := normalizedScheduleTitle(item.Title)
			for _, group := range [][]ScheduleItem{current, external} {
				for _, candidate := range group {
					if candidate.CourseID == item.CourseID && candidate.DueDate == item.DueDate &&
						normalizedScheduleTitle(candidate.Title) == title &&
						(existing.ID == "" || CompareScheduleItems(candidate, existing) < 0) {
						existing = candidate
					}
				}
			}
			if existing.ID != "" {
				duplicate = true
				if recordMatch == nil {
					return matched
				}
				return nil
			}
		}
		if err := putScheduleItem(ctx, tx, item); err != nil {
			return err
		}
		var err error
		existing, err = readScheduleItem(ctx, tx, item.ID)
		return err
	}, func(tx *sql.Tx) error {
		if duplicate {
			return recordMatch(existing)
		}
		return publishScheduleRows(ctx, tx, publish)
	})
	if errors.Is(err, matched) {
		return existing, true, nil
	}
	if err != nil {
		return ScheduleItem{}, false, err
	}
	return existing, duplicate, nil
}

// SaveScheduleItemMirrored publishes a schedule snapshot with the new item
// or a patch guarded by before.
func (s *Store) SaveScheduleItemMirrored(ctx context.Context, token string, item ScheduleItem, before *ScheduleItem, publish func([]ScheduleItem) error) error {
	return s.mirrorSchedule(ctx, token, func(tx *sql.Tx) error {
		if before == nil {
			return putScheduleItem(ctx, tx, item)
		}
		return updateScheduleItem(ctx, tx, *before, item)
	}, publish)
}

// DeleteScheduleItemMirrored verifies an assistant confirmation inside the
// same transaction as the deletion. Manual deletion does not carry a base.
func (s *Store) DeleteScheduleItemMirrored(ctx context.Context, token, id string, before *ScheduleItem, publish func([]ScheduleItem) error) error {
	return s.mirrorSchedule(ctx, token, func(tx *sql.Tx) error {
		if before != nil {
			if before.ID != id || before.Source != "agent" {
				return ErrScheduleChanged
			}
			current, err := readScheduleItem(ctx, tx, id)
			if err != nil {
				return err
			}
			if durableScheduleItem(current) != durableScheduleItem(*before) {
				return ErrScheduleChanged
			}
		}
		result, err := tx.ExecContext(ctx, `DELETE FROM schedule WHERE id=?`, id)
		if err != nil {
			return err
		}
		count, err := result.RowsAffected()
		if err != nil {
			return err
		}
		if count == 0 {
			return sql.ErrNoRows
		}
		return nil
	}, publish)
}

func durableScheduleItem(item ScheduleItem) ScheduleItem {
	item.CourseTitle, item.Lecture, item.URL = "", "", ""
	return item
}

func (s *Store) mirrorSchedule(ctx context.Context, token string, change func(*sql.Tx) error, publish func([]ScheduleItem) error) error {
	return s.mirrored(ctx, token, change, func(tx *sql.Tx) error {
		return publishScheduleRows(ctx, tx, publish)
	})
}

func publishScheduleRows(ctx context.Context, tx *sql.Tx, publish func([]ScheduleItem) error) error {
	items, err := readSchedule(ctx, tx, ScheduleQuery{}, -1)
	if err != nil {
		return err
	}
	return publish(items)
}

// ---- timeline ----

type Chapter struct {
	Idx     int    `json:"idx"`
	StartMs int64  `json:"start_ms"`
	EndMs   int64  `json:"end_ms"`
	Title   string `json:"title"`
}

func (s *Store) ReplaceTimeline(ctx context.Context, lectureID string, chs []Chapter) error {
	return s.ReplaceTimelineMirrored(ctx, "", lectureID, chs, nil, nil)
}

// ErrTimelineChanged reports an outline that no longer matches its read version.
var ErrTimelineChanged = errors.New("大纲已变化，请重新查看")

// ReplaceTimelineMirrored replaces the lecture's chapters in one transaction.
// A non-nil expected list guards the replacement, including an empty outline.
func (s *Store) ReplaceTimelineMirrored(ctx context.Context, token, lectureID string, chs, expected []Chapter, publish func() error) error {
	return s.mirrorFiles(ctx, token, func(tx *sql.Tx) error {
		if expected != nil {
			current, err := readTimeline(ctx, tx, lectureID)
			if err != nil {
				return err
			}
			if !slices.Equal(current, expected) {
				return ErrTimelineChanged
			}
		}
		if _, err := tx.ExecContext(ctx, `DELETE FROM timeline WHERE lecture_id=?`, lectureID); err != nil {
			return err
		}
		for i, c := range chs {
			if _, err := tx.ExecContext(ctx, `INSERT INTO timeline(lecture_id,idx,start_ms,end_ms,title) VALUES(?,?,?,?,?)`,
				lectureID, i, c.StartMs, c.EndMs, c.Title); err != nil {
				return err
			}
		}
		return nil
	}, publish)
}

func (s *Store) Timeline(ctx context.Context, lectureID string) ([]Chapter, error) {
	return readTimeline(ctx, s.DB, lectureID)
}

func readTimeline(ctx context.Context, db querier, lectureID string) ([]Chapter, error) {
	rows, err := db.QueryContext(ctx, `SELECT idx,start_ms,end_ms,title FROM timeline WHERE lecture_id=? ORDER BY idx`, lectureID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Chapter{}
	for rows.Next() {
		var c Chapter
		if err := rows.Scan(&c.Idx, &c.StartMs, &c.EndMs, &c.Title); err != nil {
			return nil, err
		}
		out = append(out, c)
	}
	return out, rows.Err()
}

func (s *Store) DeleteAsset(ctx context.Context, lectureID, kind, path string) error {
	return deleteAsset(ctx, s.DB, lectureID, kind, path)
}

func deleteAsset(ctx context.Context, q querier, lectureID, kind, path string) error {
	_, err := q.ExecContext(ctx, `DELETE FROM assets WHERE lecture_id=? AND kind=? AND path=?`, lectureID, kind, path)
	return err
}

// ProjectSchedule reconciles embedded Space schedules in one transaction.
// Upsert only changed rows and prune IDs withdrawn from the complete graph.
func (s *Store) ProjectSchedule(ctx context.Context, items []ScheduleItem) error {
	return s.updateDetails(ctx, func(tx *sql.Tx) error {
		current, err := readSchedule(ctx, tx, ScheduleQuery{}, -1)
		if err != nil {
			return err
		}
		prior := map[string]ScheduleItem{}
		for _, row := range current {
			prior[row.ID] = row
		}
		for _, it := range items {
			if durableScheduleItem(prior[it.ID]) != durableScheduleItem(it) {
				if err := putScheduleItem(ctx, tx, it); err != nil {
					return err
				}
			}
			delete(prior, it.ID)
		}
		for id := range prior {
			if _, err := tx.ExecContext(ctx, "DELETE FROM schedule WHERE id=?", id); err != nil {
				return err
			}
		}
		return nil
	})
}
