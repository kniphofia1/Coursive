package canvas

import (
	"context"
	"encoding/json"
	"fmt"
	"log/slog"
	"os"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
)

const lastOpenedSQL = `max(
 coalesce((SELECT max(CASE WHEN opened_at<100000000000 THEN opened_at*1000 ELSE opened_at END) FROM canvas_visits WHERE kind=? AND id=?),0),
 coalesce((SELECT CASE WHEN updated_at<100000000000 THEN updated_at*1000 ELSE updated_at END FROM playback WHERE lecture_id=?),0))`

func summaryStamp(root *os.Root, dir string) string {
	var b strings.Builder
	for _, name := range []string{"canvas.json", canvasfiles.Directory, canvasfiles.Directory + "/changes", "study-drafts"} {
		if st, err := root.Lstat(dir + "/" + name); err == nil {
			fmt.Fprintf(&b, "%d:%d", st.ModTime().UnixNano(), st.Size())
		}
		b.WriteByte('/')
	}
	return b.String()
}

func (l *Service) DropSummary(ctx context.Context, id string) error {
	_, err := l.Store.DB.ExecContext(ctx, "DELETE FROM canvas_summary WHERE canvas_id=?", id)
	return err
}

// A projection failure cannot roll back a published file. Leave the old
// stamp so the next reconciliation retries the affected board.
func (l *Service) published(root *os.Root, id string, d *StudyDocument) {
	if err := l.projectSummary(context.Background(), root, id, d); err != nil {
		slog.Warn("canvas index needs repair", "err", err)
	}
}

func (l *Service) projectSummary(ctx context.Context, root *os.Root, id string, d *StudyDocument) error {
	ref, err := l.CanvasRefLocked(ctx, root, id)
	if err == nil && ref.kind == "lecture" && d == nil {
		var saved bool
		saved, err = HasCanvas(root, ref.Dir)
		if err == nil && !saved {
			return l.DropSummary(ctx, id)
		}
	}
	if err == nil && d == nil {
		var doc StudyDocument
		doc, err = ReadStudy(root, ref.Dir)
		d = &doc
	}
	if skippedCanvas(err) {
		return l.DropSummary(ctx, id)
	}
	if err != nil {
		return err
	}
	summary, err := summarize(root, ref, *d)
	if err != nil {
		return err
	}
	packs, _ := json.Marshal(summary.PackIDs)
	_, err = l.Store.DB.ExecContext(ctx, `INSERT OR REPLACE INTO canvas_summary
 (canvas_id,space_id,lecture_id,title,search_title,kind,pack_ids,pinned,card_count,pending_drafts,updated_at,last_opened_at,stamp)
 VALUES(?,?,?,?,?,?,?,?,?,?,?,`+lastOpenedSQL+`,?)`,
		id, ref.space, summary.LectureID, ref.title, strings.ToLower(ref.title), ref.kind, string(packs), ref.pinned, summary.CardCount, summary.PendingDrafts, summary.UpdatedAt, ref.kind, ref.raw, summary.LectureID, summaryStamp(root, ref.Dir))
	return err
}

// ReconcileSummaries runs at open, explicit repair and replication boundaries.
// Snapshot the SQL keys before touching files so writers can use the pool.
func (l *Service) ReconcileSummaries(ctx context.Context, force bool, delta *spaces.ChangeSet) error {
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return err
	}
	defer root.Close()
	g := l.Native.Snapshot()
	pending := map[string]bool{}
	if delta != nil {
		for id := range delta.Canvases {
			pending[id] = true
		}
		for id, b := range g.Canvases {
			if delta.Spaces[b.SpaceID] {
				pending[id] = true
			}
			for _, s := range b.LinkedSpaces {
				if delta.Spaces[s] {
					pending[id] = true
				}
			}
		}
	} else {
		stamps := map[string]string{}
		rows, err := l.Store.DB.QueryContext(ctx, "SELECT canvas_id,stamp FROM canvas_summary")
		if err != nil {
			return err
		}
		defer rows.Close()
		for rows.Next() {
			var id, stamp string
			if err := rows.Scan(&id, &stamp); err != nil {
				return err
			}
			stamps[id] = stamp
			if _, ok := g.Canvases[id]; !ok {
				pending[id] = true
			}
		}
		if err := rows.Err(); err != nil {
			return err
		}
		for id, b := range g.Canvases {
			if force || stamps[id] == "" || stamps[id] != summaryStamp(root, b.Dir(g.Spaces[b.SpaceID])) {
				pending[id] = true
			}
		}
	}
	for id := range pending {
		if err := ctx.Err(); err != nil {
			return err
		}
		unlock := l.Entities.Acquire(l.boardKey(id))
		err := l.projectSummary(ctx, root, id, nil)
		unlock()
		if err != nil {
			return err
		}
	}
	return nil
}

func (l *Service) ListCanvases(ctx context.Context, pack, q string, limit int) ([]CanvasSummary, error) {
	return l.CanvasPage(ctx, pack, q, limit, 0)
}

func (l *Service) CanvasPage(ctx context.Context, pack, q string, limit, offset int) ([]CanvasSummary, error) {
	if limit < 0 || offset < 0 {
		return nil, ErrStudyInvalid
	}
	if limit == 0 {
		limit = -1
	}
	rows, err := l.Store.DB.QueryContext(ctx, `SELECT canvas_id,space_id,lecture_id,title,kind,pack_ids,pinned,card_count,pending_drafts,updated_at,last_opened_at
 FROM canvas_summary WHERE (?1='' OR EXISTS(SELECT 1 FROM json_each(pack_ids) WHERE value=?1))
 AND (?2='' OR instr(search_title,?2)>0)
 ORDER BY pinned DESC,last_opened_at DESC,updated_at DESC,canvas_id LIMIT ?3 OFFSET ?4`, pack, strings.ToLower(strings.TrimSpace(q)), limit, offset)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []CanvasSummary{}
	for rows.Next() {
		var s CanvasSummary
		var packs string
		if err := rows.Scan(&s.ID, &s.SpaceID, &s.LectureID, &s.Title, &s.Kind, &packs, &s.Pinned, &s.CardCount, &s.PendingDrafts, &s.UpdatedAt, &s.OpenedMillis); err != nil {
			return nil, err
		}
		if err := json.Unmarshal([]byte(packs), &s.PackIDs); err != nil {
			return nil, err
		}
		s.LastOpenedAt = s.OpenedMillis / 1000
		out = append(out, s)
	}
	return out, rows.Err()
}
