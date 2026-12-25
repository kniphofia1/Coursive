package server

import (
	"context"
	"net/http"
	"path"
)

type scheduledRequestKey struct{}

func isScheduled(ctx context.Context) bool {
	return ctx.Value(scheduledRequestKey{}) == true
}

// Match the mux's registered method and route. Future routes stay unavailable
// to unattended runs until their data and side effects have been reviewed.
func scheduledRoute(pattern string) bool {
	switch pattern {
	case "GET /api/courses", "GET /api/courses/{id}/lectures", "GET /api/lectures/{id}",
		"GET /api/lectures/{id}/slides", "GET /api/lectures/{id}/slides/{idx}/image",
		"GET /api/lectures/{id}/timeline", "GET /api/lectures/{id}/transcript",
		"GET /api/lectures/{id}/courseware", "GET /api/lectures/{id}/courseware/text",
		"GET /api/lectures/{id}/courseware/search", "GET /files/{rel...}",
		"GET /api/recent", "GET /api/search", "GET /api/notes", "GET /api/notes/{id}",
		"GET /api/activity", "GET /api/activity/day", "GET /api/quizzes", "GET /api/quizzes/{id}",
		"GET /api/schedule", "GET /api/canvases/{id}/document",
		"POST /api/desk/{kind}/{id}/drafts/{task}":
		return true
	default:
		return false
	}
}

func (s *Server) serveCourseImage(w http.ResponseWriter, r *http.Request, rel string) bool {
	f, err := s.Lib.Courses.OpenCourseImage(rel)
	if err != nil {
		return false
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		return false
	}
	serveContent(w, r, path.Base(rel), st.ModTime(), f)
	return true
}
