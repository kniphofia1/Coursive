package server

import (
	"log/slog"
	"net/http"
	"strconv"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// ---- courses ----

func (s *Server) courses(_ http.ResponseWriter, r *http.Request) (any, error) {
	ctx := r.Context()
	cs, err := s.St.Courses(ctx)
	if err != nil {
		return nil, err
	}
	if isScheduled(ctx) || len(s.Sources.SignedIn()) == 0 {
		return s.markRefreshable(cs), nil
	}
	if r.URL.Query().Get("sync") == "1" || len(cs) == 0 {
		if err := s.syncCourses(ctx); err != nil {
			if len(cs) == 0 {
				return nil, err
			}
			slog.Warn("course sync failed, serving cache", "err", err)
		}
		cs, err = s.St.Courses(ctx)
		return s.markRefreshable(cs), err
	}
	s.syncMu.Lock()
	stale := s.courseDone == nil && time.Since(s.lastCourse) > 10*time.Minute
	s.syncMu.Unlock()
	if stale {
		s.spawn(func() { s.refreshCourses(s.lifetime(), true) })
	}
	return s.markRefreshable(cs), nil
}

func (s *Server) markRefreshable(cs []store.Course) []store.Course {
	for i := range cs {
		cs[i].SpaceID = s.courseTarget(cs[i].ID)
		cs[i].Refreshable = s.refreshable(cs[i])
	}
	return cs
}

func (s *Server) patchCourse(_ http.ResponseWriter, r *http.Request) (any, error) {
	var patch map[string]any
	if err := decode(r, &patch); err != nil {
		return nil, err
	}
	if err := s.St.PatchCourse(r.Context(), r.PathValue("id"), patch); err != nil {
		return nil, badRequest(err.Error())
	}
	s.Bus.Publish("courses_changed", nil)
	return s.St.Course(r.Context(), r.PathValue("id"))
}

func (s *Server) lectures(_ http.ResponseWriter, r *http.Request) (any, error) {
	ctx, id := r.Context(), r.PathValue("id")
	ls, err := s.St.Lectures(ctx, id)
	if err != nil {
		return nil, err
	}
	if !isScheduled(ctx) && (r.URL.Query().Get("sync") == "1" || len(ls) == 0) {
		if err := s.syncLectures(ctx, id); err != nil && len(ls) == 0 {
			return nil, err
		}
		if ls, err = s.St.Lectures(ctx, id); err != nil {
			return nil, err
		}
	}
	c, err := s.St.Course(ctx, id)
	if err != nil {
		return nil, err
	}
	c.Refreshable = s.refreshable(c)
	c.SpaceID = s.courseTarget(c.ID)
	g := s.Lib.Native.Snapshot()
	for i := range ls {
		if b, ok := g.Lecture(ls[i].ID); ok {
			ls[i].CanvasID = b.ID
			ls[i].SpaceID = b.SpaceID
		}
	}
	return map[string]any{"course": c, "lectures": ls}, nil
}

func (s *Server) lecture(_ http.ResponseWriter, r *http.Request) (any, error) {
	ctx, id := r.Context(), r.PathValue("id")
	l, err := s.St.Lecture(ctx, id)
	if err != nil {
		return nil, err
	}
	l.CanvasID, err = s.Lib.Boards.CanvasForLecture(ctx, l.ID)
	if err != nil {
		return nil, err
	}
	l.SpaceID = s.courseTarget(l.CourseID)
	c, _ := s.St.Course(ctx, l.CourseID)
	c.SpaceID = l.SpaceID
	assets, _ := s.St.Assets(ctx, id)
	pb, _ := s.St.Playback(ctx, id)
	bms, _ := s.St.Bookmarks(ctx, id)
	notes, _ := s.St.Notes(ctx, "", id)
	var js []store.Job
	all, _ := s.Jobs.List(ctx)
	for _, j := range all {
		if j.LectureID == id {
			js = append(js, j)
		}
	}
	tl, _ := s.St.Timeline(ctx, id)
	attached, err := s.Lib.Courses.LectureAttachments(ctx, l)
	if err != nil {
		return nil, err
	}
	return map[string]any{"lecture": l, "course": c, "assets": assets, "attached_materials": attached, "playback": pb, "bookmarks": bms,
		"notes": notes, "jobs": js, "timeline": tl, "library_root": s.Lib.Root}, nil
}

func (s *Server) transcript(_ http.ResponseWriter, r *http.Request) (any, error) {
	q := r.URL.Query()
	from, _ := strconv.ParseInt(q.Get("from_ms"), 10, 64)
	to, _ := strconv.ParseInt(q.Get("to_ms"), 10, 64)
	return s.St.Segments(r.Context(), r.PathValue("id"), from, to)
}

func (s *Server) playback(_ http.ResponseWriter, r *http.Request) (any, error) {
	var p store.Playback
	if err := decode(r, &p); err != nil {
		return nil, err
	}
	return ok(), s.St.SavePlayback(r.Context(), r.PathValue("id"), p)
}

func (s *Server) addBookmark(_ http.ResponseWriter, r *http.Request) (any, error) {
	var b store.Bookmark
	if err := decode(r, &b); err != nil {
		return nil, err
	}
	b.LectureID = r.PathValue("id")
	id, err := s.St.AddBookmark(r.Context(), b)
	b.ID = id
	return b, err
}
