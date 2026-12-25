package server

import (
	"bytes"
	"context"
	"encoding/json"
	"io"
	"net/http"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
)

// Called with bridge.mu held. A catalog credential alone never grants content access.
func (s *Server) trustedDeskTarget(ctx context.Context, canvas string) bool {
	p := s.bridge.trust
	if id, course := s.Lib.Boards.SpaceCourse(canvas); course {
		return id != "" && (p.Mode == "full" || p.Mode == "canvas" && p.Course == id)
	}
	return canvas != "" && (p.Mode == "full" || p.Mode == "canvas" && (p.Canvas == canvas || p.Course != "" && s.checkCourse(ctx, canvas, p.Course) == nil))
}

func (s *Server) resolveDeskTarget(w http.ResponseWriter, r *http.Request, g appGrant) (appGrant, error) {
	var body map[string]json.RawMessage
	if e := deskBody(w, r, &body); e != nil {
		return g, e
	}
	if body == nil {
		return g, board.ErrStudyInvalid
	}
	target := g.Canvas
	courseScope := false
	if raw, ok := body["canvas_id"]; ok {
		if json.Unmarshal(raw, &target) != nil || target == "" {
			return g, board.ErrStudyInvalid
		}
	}
	if g.View != "" {
		if target != g.Canvas {
			return g, apiError{403, "目标画布超出此授权"}
		}
	} else {
		if target == "" {
			if r.PathValue("tool") == "read_quiz_results" && s.bridge.trust.Mode != "ask" {
				var id string
				if json.Unmarshal(body["quiz_id"], &id) == nil {
					if q, e := s.St.Quiz(r.Context(), id); e == nil {
						target = q.CanvasID
						if target == "" && q.LectureID != "" {
							var err error
							target, err = s.Lib.Boards.CanvasForLecture(r.Context(), q.LectureID)
							if err != nil {
								return g, err
							}
						}
					}
				}
			}
			if target == "" && s.bridge.trust.Mode != "ask" {
				var course, lesson string
				if raw, ok := body["course_id"]; ok && json.Unmarshal(raw, &course) != nil {
					return g, board.ErrStudyInvalid
				}
				if raw, ok := body["lecture_id"]; ok && json.Unmarshal(raw, &lesson) != nil {
					return g, board.ErrStudyInvalid
				}
				if lesson != "" {
					var err error
					target, err = s.Lib.Boards.CanvasForLecture(r.Context(), lesson)
					if err != nil {
						return g, err
					}
				} else if course != "" {
					name := r.PathValue("tool")
					courseScope = body["card_id"] == nil && (name == "list_quizzes" || name == "read_learning_memory" || name == "note_learning_progress") && s.trustedDeskTarget(r.Context(), s.courseTarget(course))
					if courseScope {
						if _, e := s.St.Course(r.Context(), course); e != nil {
							return g, apiError{404, "课程不存在"}
						}
						target = s.courseTarget(course)
					} else if rows, e := s.Lib.Boards.ListCanvases(r.Context(), course, "", 0); e == nil {
						for _, c := range rows {
							if s.trustedDeskTarget(r.Context(), c.ID) {
								target = c.ID
								break
							}
						}
					}
				}
			}
			if target == "" {
				target = s.focusCanvas(s.activeDesk())
			}
			if (target == "" || !s.trustedDeskTarget(r.Context(), target)) && s.bridge.trust.Mode == "canvas" {
				target = s.bridge.trust.Canvas
			}
		}
		if !s.trustedDeskTarget(r.Context(), target) {
			return g, apiError{403, "目标画布尚未授权"}
		}
		if !courseScope {
			if _, e := s.Lib.Boards.CanvasSummaryOf(r.Context(), target); e != nil {
				return g, e
			}
		}
		g.Canvas, g.Task, g.Headless = target, digest([]byte(g.Session + "|" + target))[:32], true
		g.Caps |= workspaceContent
	}
	if s.deskPolicyFor(r.PathValue("tool")).stripTarget {
		delete(body, "canvas_id")
	}
	b, e := json.Marshal(body)
	if e != nil {
		return g, e
	}
	r.Body = io.NopCloser(bytes.NewReader(b))
	return g, nil
}

// The opaque pin binds the view to a specific Space, even after a move.
func (s *Server) targetPin(canvas string) string {
	g := s.Lib.Native.Snapshot()
	return digest([]byte(g.Format.LibraryID + "\x00" + g.Canvases[canvas].SpaceID + "\x00" + canvas))
}
