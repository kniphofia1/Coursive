package store

import (
	"context"
	"database/sql"
	"encoding/json"
	"strings"
)

// UnifiedHit is one search result. Tier ranks the canvas's own course first.
type UnifiedHit struct {
	Kind        string `json:"kind"`
	Tier        int    `json:"tier"`
	CanvasID    string `json:"canvas_id,omitempty"`
	CanvasTitle string `json:"canvas_title,omitempty"`
	CardID      string `json:"card_id,omitempty"`
	PackID      string `json:"pack_id,omitempty"`
	LectureID   string `json:"lecture_id,omitempty"`
	NoteID      string `json:"note_id,omitempty"`
	Path        string `json:"path,omitempty"`
	Title       string `json:"title"`
	Snippet     string `json:"snippet"`
	StartMs     *int64 `json:"start_ms,omitempty"`
	EndMs       *int64 `json:"end_ms,omitempty"`
	Page        int    `json:"page,omitempty"`
	Offset      int    `json:"offset,omitempty"`
}

// UnifiedSearch matches transcripts, notes and course material names; hits in
// pack come first.
func (s *Store) UnifiedSearch(ctx context.Context, q, pack string, limit int) ([]UnifiedHit, error) {
	return s.SearchInScope(ctx, q, pack, limit, nil, nil)
}

// SearchInScope applies the authorized courses and requested kinds before ranking.
// A nil course slice selects the normal global search; an empty slice selects none.
func (s *Store) SearchInScope(ctx context.Context, q, pack string, limit int, courses, kinds []string) ([]UnifiedHit, error) {
	match := "\"" + strings.ReplaceAll(q, "\"", "\"\"") + "\""
	segWhere := "g.rowid IN (SELECT rowid FROM segments_fts WHERE segments_fts MATCH :match)"
	noteWhere := "n.rowid IN (SELECT rowid FROM notes_fts WHERE notes_fts MATCH :match)"
	if len([]rune(q)) < 3 {
		// The trigram index needs three characters.
		segWhere = "instr(lower(g.text),lower(:query))>0"
		noteWhere = "instr(lower(n.title||' '||n.body),lower(:query))>0"
	}
	query := `WITH hits(kind,tier,pack_id,lecture_id,note_id,path,title,snippet,start_ms,end_ms) AS (
 SELECT 'transcript',CASE WHEN l.course_id=:pack THEN 3 ELSE 4 END,l.course_id,l.id,'','',l.title,g.text,g.start_ms,g.end_ms
 FROM segments g JOIN lectures l ON l.id=g.lecture_id WHERE ` + segWhere + `
 UNION ALL SELECT 'note',CASE WHEN n.course_id=:pack THEN 3 ELSE 4 END,n.course_id,n.lecture_id,n.id,'',n.title,n.body,NULL,NULL
 FROM notes n WHERE ` + noteWhere + `
 UNION ALL SELECT 'courseware',CASE WHEN l.course_id=:pack THEN 3 ELSE 4 END,l.course_id,l.id,'',a.path,COALESCE(json_extract(a.meta_json,'$.name'),a.path),'',NULL,NULL
 FROM assets a JOIN lectures l ON l.id=a.lecture_id WHERE a.kind IN ('courseware','material') AND instr(lower(a.path||' '||COALESCE(json_extract(a.meta_json,'$.name'),'')),lower(:query))>0
 )
 SELECT kind,tier,pack_id,lecture_id,note_id,path,title,substr(snippet,max(1,instr(lower(snippet),lower(:query))-32),180),start_ms,end_ms
 FROM hits WHERE (:courses='null' OR pack_id IN (SELECT value FROM json_each(:courses))) AND (:kinds='null' OR kind IN (SELECT value FROM json_each(:kinds))) ORDER BY tier,CASE WHEN instr(lower(title),lower(:query))>0 THEN 0 ELSE 1 END,kind,title,start_ms LIMIT :limit`
	if len(kinds) == 0 {
		kinds = nil
	}
	allowed, _ := json.Marshal(courses)
	types, _ := json.Marshal(kinds)
	args := []any{sql.Named("courses", string(allowed)), sql.Named("kinds", string(types)), sql.Named("pack", pack), sql.Named("query", q), sql.Named("limit", limit)}
	if len([]rune(q)) >= 3 {
		args = append(args, sql.Named("match", match))
	}
	rows, err := s.DB.QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	hits := []UnifiedHit{}
	for rows.Next() {
		var h UnifiedHit
		if err = rows.Scan(&h.Kind, &h.Tier, &h.PackID, &h.LectureID, &h.NoteID, &h.Path, &h.Title, &h.Snippet, &h.StartMs, &h.EndMs); err != nil {
			return nil, err
		}
		hits = append(hits, h)
	}
	return hits, rows.Err()
}
