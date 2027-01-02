package store

import (
	"context"
	"database/sql"
	"strings"
)

type Segment struct {
	Idx     int    `json:"idx"`
	StartMs int64  `json:"start_ms"`
	EndMs   int64  `json:"end_ms"`
	Text    string `json:"text"`
}

func (s *Store) ReplaceSegments(ctx context.Context, lectureID string, segs []Segment) error {
	return s.mirrored(ctx, "", func(tx *sql.Tx) error { return replaceSegments(ctx, tx, lectureID, segs) }, nil)
}

// IndexTranscript adopts a complete SRT and its declared metadata without
// changing other legacy transcript assets in the lecture.
func (s *Store) IndexTranscript(ctx context.Context, asset Asset, segs []Segment) error {
	return s.mirrored(ctx, "", func(tx *sql.Tx) error {
		if err := putAsset(ctx, tx, asset); err != nil {
			return err
		}
		return replaceSegments(ctx, tx, asset.LectureID, segs)
	}, nil)
}

// ReplaceTranscript commits the searchable segments and their asset together.
// A nil asset removes the transcript.
func (s *Store) ReplaceTranscript(ctx context.Context, token, lectureID string, segs []Segment, asset *Asset, publish func() error) error {
	return s.mirrorFiles(ctx, token, func(tx *sql.Tx) error {
		if err := replaceSegments(ctx, tx, lectureID, segs); err != nil {
			return err
		}
		if err := deleteAssets(ctx, tx, lectureID, "transcript"); err != nil || asset == nil {
			return err
		}
		return putAsset(ctx, tx, *asset)
	}, publish)
}

func replaceSegments(ctx context.Context, tx *sql.Tx, lectureID string, segs []Segment) error {
	if _, err := tx.ExecContext(ctx, `DELETE FROM segments WHERE lecture_id=?`, lectureID); err != nil {
		return err
	}
	st, err := tx.PrepareContext(ctx, `INSERT INTO segments(lecture_id,idx,start_ms,end_ms,text) VALUES(?,?,?,?,?)`)
	if err != nil {
		return err
	}
	defer st.Close()
	for _, g := range segs {
		if _, err := st.ExecContext(ctx, lectureID, g.Idx, g.StartMs, g.EndMs, g.Text); err != nil {
			return err
		}
	}
	return nil
}

func (s *Store) Segments(ctx context.Context, lectureID string, fromMs, toMs int64) ([]Segment, error) {
	if toMs <= 0 {
		toMs = 1 << 62
	}
	rows, err := s.DB.QueryContext(ctx, `SELECT idx,start_ms,end_ms,text FROM segments WHERE lecture_id=? AND end_ms>=? AND start_ms<=? ORDER BY idx`,
		lectureID, fromMs, toMs)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Segment{}
	for rows.Next() {
		var g Segment
		if err := rows.Scan(&g.Idx, &g.StartMs, &g.EndMs, &g.Text); err != nil {
			return nil, err
		}
		out = append(out, g)
	}
	return out, rows.Err()
}

// DisorderedTranscripts lists lectures with a segment that ends before it
// starts or starts over a second before the one preceding it.
func (s *Store) DisorderedTranscripts(ctx context.Context) ([]string, error) {
	rows, err := s.DB.QueryContext(ctx, `SELECT DISTINCT lecture_id FROM (
 SELECT lecture_id, start_ms, end_ms, LAG(start_ms) OVER (PARTITION BY lecture_id ORDER BY idx) AS prev FROM segments)
 WHERE end_ms + 1000 < start_ms OR start_ms + 1000 < prev`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	var out []string
	for rows.Next() {
		var id string
		if err := rows.Scan(&id); err != nil {
			return nil, err
		}
		out = append(out, id)
	}
	return out, rows.Err()
}

// ---- search ----

const maxSearchLimit = 200

type Hit struct {
	Kind        string `json:"kind"` // segment | note
	CourseID    string `json:"course_id"`
	CourseTitle string `json:"course_title"`
	LectureID   string `json:"lecture_id"`
	Lecture     string `json:"lecture"`
	NoteID      string `json:"note_id,omitempty"`
	StartMs     int64  `json:"start_ms"`
	Snippet     string `json:"snippet"`
}

// Search runs full-text search over transcripts and notes. The trigram
// tokenizer needs >=3 characters; shorter queries use a literal substring.
func (s *Store) Search(ctx context.Context, q, courseID string, limit int) ([]Hit, error) {
	q = strings.TrimSpace(q)
	if q == "" {
		return []Hit{}, nil
	}
	if limit <= 0 {
		limit = 50
	} else if limit > maxSearchLimit {
		limit = maxSearchLimit
	}
	var segSQL, noteSQL string
	var segArgs, noteArgs []any
	if len([]rune(q)) >= 3 {
		match := `"` + strings.ReplaceAll(q, `"`, `""`) + `"`
		segSQL = `SELECT g.lecture_id AS lecture_id,g.start_ms AS start_ms,snippet(segments_fts,0,'«','»','…',24) AS snip FROM segments_fts f JOIN segments g ON g.rowid=f.rowid WHERE segments_fts MATCH ?`
		noteSQL = `SELECT n.id AS id,n.course_id AS course_id,n.lecture_id AS lecture_id,snippet(notes_fts,1,'«','»','…',24) AS snip FROM notes_fts f JOIN notes n ON n.rowid=f.rowid WHERE notes_fts MATCH ?`
		segArgs, noteArgs = []any{match}, []any{match}
	} else {

		segSQL = `SELECT g.lecture_id AS lecture_id,g.start_ms AS start_ms,g.text AS snip FROM segments g WHERE instr(lower(g.text),lower(?))>0`
		noteSQL = `SELECT n.id AS id,n.course_id AS course_id,n.lecture_id AS lecture_id,substr(n.body,1,120) AS snip FROM notes n WHERE instr(lower(n.title),lower(?))>0 OR instr(lower(n.body),lower(?))>0`
		segArgs, noteArgs = []any{q}, []any{q, q}
	}
	out := make([]Hit, 0, 32)
	rows, err := s.DB.QueryContext(ctx, `SELECT x.lecture_id, x.start_ms, x.snip, l.course_id, COALESCE(c.title,''), l.title
 FROM (`+segSQL+`) AS x JOIN lectures l ON l.id=x.lecture_id LEFT JOIN courses c ON c.id=l.course_id
 WHERE (?='' OR l.course_id=?) LIMIT ?`, append(segArgs, courseID, courseID, limit)...)
	if err != nil {
		return nil, err
	}
	for rows.Next() {
		var h Hit
		h.Kind = "segment"
		if err := rows.Scan(&h.LectureID, &h.StartMs, &h.Snippet, &h.CourseID, &h.CourseTitle, &h.Lecture); err != nil {
			rows.Close()
			return nil, err
		}
		out = append(out, h)
	}
	if err := rows.Err(); err != nil {
		rows.Close()
		return nil, err
	}
	if err := rows.Close(); err != nil {
		return nil, err
	}
	rows, err = s.DB.QueryContext(ctx, `SELECT x.id,x.course_id,x.lecture_id,x.snip,COALESCE(c.title,''),COALESCE(l.title,'')
 FROM (`+noteSQL+`) AS x LEFT JOIN courses c ON c.id=x.course_id LEFT JOIN lectures l ON l.id=x.lecture_id
 WHERE (?='' OR x.course_id=?) LIMIT ?`, append(noteArgs, courseID, courseID, limit)...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	for rows.Next() {
		var h Hit
		h.Kind = "note"
		if err := rows.Scan(&h.NoteID, &h.CourseID, &h.LectureID, &h.Snippet, &h.CourseTitle, &h.Lecture); err != nil {
			return nil, err
		}
		out = append(out, h)
	}
	return out, rows.Err()
}
