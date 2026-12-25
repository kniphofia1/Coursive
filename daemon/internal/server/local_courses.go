package server

import (
	"encoding/json"
	"errors"
	"net/http"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/courses"
)

func localCourseError(err error) error {
	if errors.Is(err, canvas.ErrLocalLimit) {
		return apiError{413, err.Error()}
	}
	if errors.Is(err, courses.ErrLocalInvalid) {
		return badRequest(err.Error())
	}
	return err
}

func (s *Server) createLocalCourse(w http.ResponseWriter, r *http.Request) (any, error) {
	var q struct {
		Title   string `json:"title"`
		Teacher string `json:"teacher"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 8192)).Decode(&q); err != nil {
		return nil, badRequest("无法新建课程：课程信息无效")
	}
	c, err := s.Lib.Courses.CreateLocalCourse(r.Context(), q.Title, q.Teacher)
	if err != nil {
		return nil, localCourseError(err)
	}
	s.Bus.Publish("courses_changed", nil)
	return c, nil
}

func (s *Server) importLocalVideo(w http.ResponseWriter, r *http.Request) (any, error) {
	if r.ContentLength > canvas.LocalVideoLimit {
		return nil, localCourseError(canvas.ErrLocalLimit)
	}
	lec, err := s.Lib.Courses.ImportLocalVideo(r.Context(), r.PathValue("id"), r.URL.Query().Get("name"), http.MaxBytesReader(w, r.Body, canvas.LocalVideoLimit+1))
	if err != nil {
		return nil, localCourseError(err)
	}
	s.Bus.Publish("lecture_changed", map[string]string{"lecture_id": lec.ID, "course_id": lec.CourseID})
	s.Bus.Publish("courses_changed", nil)
	return lec, nil
}
