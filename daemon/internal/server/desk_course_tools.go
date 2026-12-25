package server

import (
	"context"
	"encoding/json"
	"net/http"
	"slices"
	"strings"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
)

type deskCourseInput struct {
	Title       string `json:"title"`
	Course      string `json:"course_id,omitempty"`
	Term        string `json:"term,omitempty"`
	Description string `json:"description,omitempty"`
	Date        string `json:"date,omitempty"`
	Order       *int   `json:"order,omitempty"`
	Request     string `json:"request_id,omitempty"`
}

func (s *Server) courseTool(w http.ResponseWriter, r *http.Request, g appGrant, name string) (any, error) {
	var q deskCourseInput
	if e := deskBody(w, r, &q); e != nil {
		return nil, e
	}
	if strings.TrimSpace(q.Title) == "" || len([]rune(q.Title)) > 200 {
		return nil, board.ErrStudyInvalid
	}
	if name == "create_course" {
		if g.View != "" || q.Course != "" || q.Date != "" || q.Order != nil {
			return nil, board.ErrStudyInvalid
		}
	} else {
		if q.Term != "" || q.Description != "" || q.Course == "" || q.Date != "" && !validDate(q.Date) {
			return nil, board.ErrStudyInvalid
		}
		if g.Canvas != "" {
			if e := s.checkCourse(r.Context(), g.Canvas, q.Course); e != nil {
				return nil, e
			}
		}
		if _, e := s.St.Course(r.Context(), q.Course); e != nil {
			return nil, apiError{404, "课程不存在"}
		}
	}
	nonce := q.Request
	q.Request = ""
	return s.queueLocalWrite(r.Context(), g, name, nonce, q)
}
func (s *Server) applyDeskCourse(ctx context.Context, a *appAction) error {
	var q deskCourseInput
	if e := json.Unmarshal(a.Input, &q); e != nil {
		return e
	}
	if a.Name == "create_course" {
		c, e := s.Lib.Courses.CreateDeskCourse(ctx, a.ID, q.Title, q.Term, q.Description)
		if e != nil {
			return e
		}
		image, e := s.Lib.Courses.DeskCreationImage(ctx, "course", c.ID)
		if e != nil {
			return e
		}
		a.Receipt = map[string]any{"created_hash": image, "course_id": c.ID, "title": c.Title}
	} else {
		l, e := s.Lib.Courses.CreateDeskLecture(ctx, a.ID, q.Course, q.Title, q.Date, q.Order)
		if e != nil {
			return e
		}
		image, e := s.Lib.Courses.DeskCreationImage(ctx, "lecture", l.ID)
		if e != nil {
			return e
		}
		a.Receipt = map[string]any{"created_hash": image, "lecture_id": l.ID, "course_id": l.CourseID, "order": l.Order}
	}
	if s.Bus != nil {
		s.Bus.Publish("library_changed", a.Receipt)
	}
	return nil
}
func (s *Server) attachLectureMaterials(w http.ResponseWriter, r *http.Request, g appGrant) (any, error) {
	var in struct {
		Lecture string   `json:"lecture_id"`
		Paths   []string `json:"paths"`
		Kinds   []string `json:"kinds"`
		Request string   `json:"request_id"`
	}
	if e := deskBody(w, r, &in); e != nil {
		return nil, e
	}
	if len(in.Kinds) > 0 && len(in.Kinds) != len(in.Paths) {
		return nil, board.ErrStudyInvalid
	}
	for _, k := range in.Kinds {
		if !slices.Contains([]string{"material", "courseware", "slides", "video", "audio", "transcript"}, k) {
			return nil, board.ErrStudyInvalid
		}
	}
	lec, e := s.St.Lecture(r.Context(), in.Lecture)
	if e != nil {
		return nil, apiError{404, "课时不存在"}
	}
	canvas, e := s.Lib.Boards.CanvasForLecture(r.Context(), lec.ID)
	if e != nil {
		return nil, e
	}
	if g.Canvas != "" && g.Canvas != canvas {
		return nil, apiError{403, "请使用课时画布授权"}
	}
	if len(in.Paths) < 1 || len(in.Paths) > 32 {
		return nil, board.ErrStudyLimit
	}
	g.Canvas = canvas
	src, e := board.PlanDeskImport(r.Context(), in.Paths, s.deskPrivateRoots())
	if e != nil {
		return nil, e
	}
	q := deskFolderInput{Canvas: g.Canvas, Paths: in.Paths, Kinds: in.Kinds, Subdir: "课件/" + board.Sanitize(lec.Title, "课时") + " (" + board.Sanitize(lec.ID, "id") + ")"}
	a, e := s.registerAppAction(g, "attach_lecture_materials", in.Request, q)
	if e != nil {
		return nil, e
	}
	a.ImportSources = src
	if a.State == "pending" {
		if s.bridge.trust.Mode == "full" {
			if e = s.applyDeskFolder(r.Context(), a); e != nil {
				return nil, e
			}
		} else {
			s.publishAction(a)
		}
	}
	return s.actionStatus(a), nil
}
