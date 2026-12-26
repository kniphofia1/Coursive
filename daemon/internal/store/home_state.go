package store

import (
	"context"
	"database/sql"
	"regexp"
	"strings"
	"time"
	"unicode"
	"unicode/utf8"
)

type CoursePref struct {
	Pinned    bool   `json:"pinned"`
	Hidden    bool   `json:"hidden"`
	Alias     string `json:"alias"`
	Color     string `json:"color"`
	UpdatedAt int64  `json:"updated_at"`
}

var courseColor = regexp.MustCompile(`^#[0-9a-fA-F]{6}$`)

func validCourseField(key string, v any) bool {
	switch key {
	case "pinned", "hidden":
		_, ok := v.(bool)
		return ok
	case "alias":
		a, ok := v.(string)
		return ok && utf8.RuneCountInString(a) <= 256 && strings.IndexFunc(a, unicode.IsControl) < 0
	case "color":
		c, ok := v.(string)
		return ok && (c == "" || courseColor.MatchString(c))
	}
	return false
}

func (s *Store) exportHomeState(ctx context.Context, st *UserState) error {
	rows, err := s.DB.QueryContext(ctx, `SELECT canvas_id,kind,id,CASE WHEN opened_at<100000000000 THEN opened_at*1000 ELSE opened_at END FROM canvas_visits ORDER BY kind,id`)
	if err != nil {
		return err
	}
	defer rows.Close()
	for rows.Next() {
		var v CanvasVisit
		if err := rows.Scan(&v.CanvasID, &v.Kind, &v.ID, &v.OpenedAt); err != nil {
			return err
		}
		st.CanvasVisits = append(st.CanvasVisits, v)
	}
	if err := rows.Err(); err != nil {
		return err
	}
	rows.Close()
	rows, err = s.DB.QueryContext(ctx, `SELECT id,pinned,hidden,alias,color,MAX(prefs_updated_at,1) FROM courses WHERE prefs_updated_at>0 OR pinned OR hidden OR alias<>'' OR color<>''`)
	if err != nil {
		return err
	}
	defer rows.Close()
	st.CoursePrefs = map[string]CoursePref{}
	for rows.Next() {
		var id string
		var p CoursePref
		if err := rows.Scan(&id, &p.Pinned, &p.Hidden, &p.Alias, &p.Color, &p.UpdatedAt); err != nil {
			return err
		}
		st.CoursePrefs[id] = p
	}
	return rows.Err()
}

func mergeHomeState(ctx context.Context, tx *sql.Tx, in UserState) (bool, error) {
	changed := false
	ceiling := time.Now().Add(24 * time.Hour).UnixMilli()
	for _, v := range in.CanvasVisits {
		if v.CanvasID == "" || len(v.CanvasID) > 1024 || strings.ContainsAny(v.CanvasID, "\x00\r\n") || (v.Kind != "lecture" && v.Kind != "notebook") || v.ID == "" || len(v.ID) > 256 || strings.ContainsAny(v.ID, "/\\\x00\r\n") || v.OpenedAt <= 0 {
			continue
		}
		if v.OpenedAt < 100000000000 {
			v.OpenedAt *= 1000
		}
		if v.OpenedAt > ceiling {
			continue
		}
		res, err := tx.ExecContext(ctx, `INSERT INTO canvas_visits(canvas_id,kind,id,opened_at) VALUES(?,?,?,?) ON CONFLICT(canvas_id) DO UPDATE SET opened_at=excluded.opened_at WHERE excluded.opened_at>CASE WHEN canvas_visits.opened_at<100000000000 THEN canvas_visits.opened_at*1000 ELSE canvas_visits.opened_at END `, v.CanvasID, v.Kind, v.ID, v.OpenedAt)
		if err != nil {
			return false, err
		}
		n, err := res.RowsAffected()
		if err != nil {
			return false, err
		}
		if n > 0 {
			if _, err := tx.ExecContext(ctx, `UPDATE canvas_summary SET last_opened_at=max(last_opened_at,?) WHERE kind=? AND (canvas_id=? OR (lecture_id<>'' AND lecture_id=?))`, v.OpenedAt, v.Kind, v.ID, v.ID); err != nil {
				return false, err
			}
		}
		changed = changed || n > 0
	}
	for id, p := range in.CoursePrefs {
		if id == "" || len(id) > 256 || strings.ContainsAny(id, "/\\\x00\r\n") || p.UpdatedAt <= 0 || p.UpdatedAt > ceiling || !validCourseField("alias", p.Alias) || !validCourseField("color", p.Color) {
			continue
		}
		res, err := tx.ExecContext(ctx, `UPDATE courses SET pinned=?,hidden=?,alias=?,color=?,prefs_updated_at=? WHERE id=? AND prefs_updated_at<?`, p.Pinned, p.Hidden, p.Alias, p.Color, p.UpdatedAt, id, p.UpdatedAt)
		if err != nil {
			return false, err
		}
		n, err := res.RowsAffected()
		if err != nil {
			return false, err
		}
		if n > 0 {
			if err := savePreferences(ctx, tx, id); err != nil {
				return false, err
			}
		}
		changed = changed || n > 0
	}
	return changed, nil
}

func savePreferences(ctx context.Context, tx *sql.Tx, id string) error {
	_, err := tx.ExecContext(ctx, `INSERT OR REPLACE INTO learning.course_preferences SELECT id,pinned,hidden,alias,color,prefs_updated_at FROM courses WHERE id=?`, id)
	return err
}

// RestorePreferences applies persisted choices only to known courses.
func (s *Store) RestorePreferences(ctx context.Context) error {
	_, err := s.DB.ExecContext(ctx, `UPDATE courses AS c SET pinned=p.pinned, hidden=p.hidden, alias=p.alias, color=p.color, prefs_updated_at=p.updated_at
 FROM learning.course_preferences AS p WHERE c.id=p.id AND c.prefs_updated_at<p.updated_at`)
	return err
}
