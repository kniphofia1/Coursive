package server

import (
	"context"
	"encoding/json"
	"errors"
	"maps"
	"net/http"
	"slices"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
)

type courseBinding struct {
	Course string   `json:"course_id"`
	Before []string `json:"previous_courses"`
}

func (s *Server) bindCourse(w http.ResponseWriter, r *http.Request, g appGrant) (any, error) {
	var q struct {
		Course  string `json:"course_id"`
		Request string `json:"request_id"`
	}
	if e := deskBody(w, r, &q); e != nil {
		return nil, e
	}
	if q.Course == "" || g.Canvas == "" {
		return nil, badRequest("需要 canvas_id 和 course_id")
	}
	if _, e := s.St.Course(r.Context(), q.Course); e != nil {
		return nil, apiError{404, "课程不存在"}
	}
	summary, e := s.Lib.Boards.CanvasSummaryOf(r.Context(), g.Canvas)
	if e != nil {
		return nil, e
	}
	if summary.Kind == "lecture" {
		return nil, badRequest("录课画布不能改绑，请打开笔记画布")
	}
	return s.queueLocalWrite(r.Context(), g, "bind_canvas_course", q.Request, courseBinding{q.Course, summary.PackIDs})
}
func (s *Server) applyBindCourse(ctx context.Context, a *appAction) error {
	var q courseBinding
	if json.Unmarshal(a.Input, &q) != nil || q.Course == "" || a.Target == "" {
		return board.ErrStudyInvalid
	}
	changed := !slices.Contains(q.Before, q.Course)
	if changed {
		if err := s.Lib.Boards.CompareCanvasCourses(ctx, a.Target, q.Before, append(slices.Clone(q.Before), q.Course)); err != nil {
			return err
		}
		s.canvasChanged(a.Target)
	}
	a.Receipt = map[string]any{"canvas_id": a.Target, "course_id": q.Course, "previous_courses": q.Before, "changed": changed}
	return nil
}
func (s *Server) undoBindCourse(ctx context.Context, r deskReceipt, receipt map[string]any) ([]string, error) {
	if receipt["changed"] != true {
		return nil, nil
	}
	b, _ := json.Marshal(receipt)
	var q courseBinding
	if json.Unmarshal(b, &q) != nil || q.Course == "" || r.Canvas == "" {
		return nil, board.ErrStudyInvalid
	}
	err := s.Lib.Boards.CompareCanvasCourses(ctx, r.Canvas, append(slices.Clone(q.Before), q.Course), q.Before)
	if errors.Is(err, board.ErrStudyConflict) {
		return []string{r.Canvas}, nil
	}
	if err == nil {
		s.canvasChanged(r.Canvas)
	}
	return nil, err
}

// Only report jobs named in this authorized receipt. Never expose transport
// URLs, exception text or the rest of the download queue to the client.
func (s *Server) actionProgress(ctx context.Context, result map[string]any) map[string]any {
	rec, _ := result["receipt"].(map[string]any)
	raw, _ := json.Marshal(rec["job_ids"])
	var ids []string
	if json.Unmarshal(raw, &ids) != nil || len(ids) == 0 || len(ids) > 128 {
		return result
	}
	out := maps.Clone(result)
	progress := []map[string]any{}
	for _, id := range ids {
		j, e := s.St.Job(ctx, id)
		if e != nil {
			progress = append(progress, map[string]any{"id": id, "state": "unavailable"})
			continue
		}
		progress = append(progress, map[string]any{"id": id, "state": j.State, "progress": j.Progress, "stage": j.Stage})
	}
	out["jobs"] = progress
	return out
}
