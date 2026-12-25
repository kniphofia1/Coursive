package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"path"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"

	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/lms"
	"github.com/walkerkiller/coursive/daemon/internal/mineru"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// ---- schedule ----

var scheduleKinds = map[string]bool{"homework": true, "exam": true, "activity": true, "deadline": true, "task": true}

func validDate(s string) bool {
	_, err := time.Parse("2006-01-02", s)
	return err == nil
}

func validTime(s string) bool {
	if s == "" {
		return true
	}
	_, err := time.Parse("15:04", s)
	return err == nil
}

func (s *Server) scheduleChanged(id string) {
	s.Bus.Publish("schedule_changed", map[string]string{"id": id})
}

func (s *Server) schedule(_ http.ResponseWriter, r *http.Request) (any, error) {
	q := r.URL.Query()
	sq := store.ScheduleQuery{From: q.Get("from"), To: q.Get("to"), CourseID: q.Get("course_id"),
		LectureID: q.Get("lecture_id"), Open: q.Get("open") == "1"}
	items, err := s.St.Schedule(r.Context(), sq)
	if err != nil {
		return nil, err
	}
	return mergeSchedule(items, s.lmsItems(r.Context(), sq)), nil
}

func (s *Server) scheduleItem(_ http.ResponseWriter, r *http.Request) (any, error) {
	return s.scheduleItemByID(r.Context(), r.PathValue("id"))
}

func (s *Server) scheduleItemByID(ctx context.Context, id string) (store.ScheduleItem, error) {
	if lms.IsItem(id) {
		return s.lmsScheduleItem(ctx, id)
	}
	item, err := s.St.ScheduleItem(ctx, id)
	if errors.Is(err, sql.ErrNoRows) {
		return item, apiError{http.StatusNotFound, "没有这条日程"}
	}
	return item, err
}

func checkItem(it *store.ScheduleItem) error {
	it.Title = strings.TrimSpace(it.Title)
	switch {
	case it.Title == "":
		return badRequest("标题不能为空")
	case utf8.RuneCountInString(it.Title) > 80:
		return badRequest("标题太长（最多 80 字）")
	case !validDate(it.DueDate):
		return badRequest("日期格式应为 YYYY-MM-DD")
	case !validTime(it.DueTime):
		return badRequest("时间格式应为 HH:MM")
	}
	if !scheduleKinds[it.Kind] {
		it.Kind = "task"
	}
	return nil
}

func readScheduleCreation(r *http.Request) (store.ScheduleItem, error) {
	var it store.ScheduleItem
	if err := decode(r, &it); err != nil {
		return it, err
	}
	if err := checkItem(&it); err != nil {
		return it, err
	}
	if it.Source != "agent" {
		it.Source = "user"
	}
	it.CourseID = strings.TrimSpace(it.CourseID)
	if it.TMs == 0 && it.LectureID == "" {
		it.TMs = -1
	}
	it.ID, it.Done, it.CreatedAt, it.UpdatedAt = "", false, 0, 0
	it.CourseTitle, it.Lecture, it.URL = "", "", ""
	return it, nil
}

func (s *Server) scheduleCreationInputs(ctx context.Context, it store.ScheduleItem) (string, []store.ScheduleItem) {
	courseID := it.CourseID
	if it.LectureID != "" && courseID == "" {
		if l, err := s.St.Lecture(ctx, it.LectureID); err == nil {
			courseID = l.CourseID
		}
	}
	if it.Source == "agent" && courseID != "" {
		q := store.ScheduleQuery{From: it.DueDate, To: it.DueDate, CourseID: courseID}
		return courseID, s.lmsItems(ctx, q)
	}
	return courseID, nil
}

func (s *Server) addSchedule(_ http.ResponseWriter, r *http.Request) (any, error) {
	ctx := r.Context()
	it, err := readScheduleCreation(r)
	if err != nil {
		return nil, err
	}
	courseID, external := s.scheduleCreationInputs(ctx, it)
	it.ID, it.CourseID = canvas.NewID(), courseID
	out, duplicate, err := s.Lib.Courses.CreateScheduleItem(ctx, it, external)
	if err != nil {
		return nil, err
	}
	if !duplicate {
		s.scheduleChanged(out.ID)
	}
	return map[string]any{"item": out, "duplicate": duplicate}, nil
}

func (s *Server) patchSchedule(_ http.ResponseWriter, r *http.Request) (any, error) {
	ctx, id := r.Context(), r.PathValue("id")
	if lms.IsItem(id) {
		return s.patchLMSItem(r, id)
	}
	it, err := s.St.ScheduleItem(ctx, id)
	if err != nil {
		return nil, err
	}
	var p struct {
		Base     *store.ScheduleItem `json:"base"`
		Kind     *string             `json:"kind"`
		Title    *string             `json:"title"`
		Detail   *string             `json:"detail"`
		DueDate  *string             `json:"due_date"`
		DueTime  *string             `json:"due_time"`
		CourseID *string             `json:"course_id"`
		Done     *bool               `json:"done"`
	}
	if err := decode(r, &p); err != nil {
		return nil, err
	}
	before := it
	if base := p.Base; base != nil && (base.Source != it.Source || base.Kind != it.Kind || base.CourseID != it.CourseID || base.Title != it.Title || base.DueDate != it.DueDate || base.DueTime != it.DueTime || base.Done != it.Done) {
		return nil, apiError{http.StatusConflict, "日程已变化，请重新查看"}
	}
	set := func(dst *string, v *string) {
		if v != nil {
			*dst = *v
		}
	}
	set(&it.Kind, p.Kind)
	set(&it.Title, p.Title)
	set(&it.Detail, p.Detail)
	set(&it.DueDate, p.DueDate)
	set(&it.DueTime, p.DueTime)
	set(&it.CourseID, p.CourseID)
	if p.Done != nil {
		it.Done = *p.Done
	}
	if err := checkItem(&it); err != nil {
		return nil, err
	}
	if err := s.Lib.Courses.SaveScheduleItem(ctx, it, &before); errors.Is(err, store.ErrScheduleChanged) {
		return nil, apiError{http.StatusConflict, err.Error()}
	} else if err != nil {
		return nil, err
	}
	s.scheduleChanged(id)
	return s.St.ScheduleItem(ctx, id)
}

func (s *Server) deleteSchedule(_ http.ResponseWriter, r *http.Request) (any, error) {
	ctx, id := r.Context(), r.PathValue("id")
	if lms.IsItem(id) {
		if err := s.LMS.Hide(id); err != nil {
			return nil, lmsErr(err)
		}
		s.scheduleChanged(id)
		return ok(), nil
	}
	return s.removeSchedule(ctx, id, nil)
}

func (s *Server) removeSchedule(ctx context.Context, id string, before *store.ScheduleItem) (any, error) {
	if err := s.Lib.Courses.DeleteScheduleItem(ctx, id, before); errors.Is(err, sql.ErrNoRows) {
		return ok(), nil
	} else if errors.Is(err, store.ErrScheduleChanged) {
		return nil, apiError{http.StatusConflict, err.Error()}
	} else if err != nil {
		return nil, err
	}
	s.scheduleChanged(id)
	return ok(), nil
}

func (s *Server) deleteConfirmedSchedule(_ http.ResponseWriter, r *http.Request) (any, error) {
	id := r.PathValue("id")
	var in struct {
		Base json.RawMessage `json:"base"`
	}
	if err := decode(r, &in); err != nil {
		return nil, err
	}
	var fields map[string]json.RawMessage
	var base store.ScheduleItem
	if json.Unmarshal(in.Base, &fields) != nil || json.Unmarshal(in.Base, &base) != nil ||
		base.ID != id || base.Source != "agent" || lms.IsItem(id) {
		return nil, badRequest("删除日程需要有效的助手操作卡")
	}
	for _, field := range []string{"id", "kind", "title", "detail", "due_date", "due_time", "course_id", "lecture_id", "t_ms", "quote", "source", "done", "created_at", "updated_at"} {
		if raw := fields[field]; raw == nil || string(raw) == "null" {
			return nil, badRequest("删除日程需要完整的确认记录")
		}
	}
	return s.removeSchedule(r.Context(), id, &base)
}

// ---- timeline ----

func (s *Server) timeline(_ http.ResponseWriter, r *http.Request) (any, error) {
	return s.St.Timeline(r.Context(), r.PathValue("id"))
}

func (s *Server) putTimeline(_ http.ResponseWriter, r *http.Request) (any, error) {
	return s.writeTimeline(r, false)
}

func (s *Server) putConfirmedTimeline(_ http.ResponseWriter, r *http.Request) (any, error) {
	return s.writeTimeline(r, true)
}

func (s *Server) writeTimeline(r *http.Request, confirmed bool) (any, error) {
	ctx, id := r.Context(), r.PathValue("id")
	var in struct {
		Base     []store.Chapter `json:"base"`
		Chapters []store.Chapter `json:"chapters"`
		Text     string          `json:"text"` // skill format, used when chapters is empty
	}
	if err := decode(r, &in); err != nil {
		return nil, err
	}
	if confirmed && in.Base == nil {
		return nil, badRequest("保存大纲需要原来的章节版本")
	}
	chs := in.Chapters
	if len(chs) == 0 {
		chs = courses.ParseTimeline(in.Text)
	}
	var out []store.Chapter
	var err error
	if confirmed {
		out, err = s.Lib.Courses.SaveTimelineIfCurrent(ctx, id, chs, in.Base)
	} else {
		out, err = s.Lib.Courses.SaveTimeline(ctx, id, chs)
	}
	if errors.Is(err, store.ErrTimelineChanged) {
		return nil, apiError{http.StatusConflict, err.Error()}
	}
	if err != nil {
		return nil, badRequest(err.Error())
	}
	s.publishLecture(ctx, id, "timeline")
	return out, nil
}

func (s *Server) deleteTimeline(_ http.ResponseWriter, r *http.Request) (any, error) {
	ctx, id := r.Context(), r.PathValue("id")
	if err := s.Lib.Courses.DeleteTimeline(ctx, id); err != nil {
		return nil, err
	}
	s.publishLecture(ctx, id, "timeline")
	return ok(), nil
}

func (s *Server) publishLecture(ctx context.Context, id, what string) {
	l, _ := s.St.Lecture(ctx, id)
	s.Bus.Publish("lecture_changed", map[string]string{"lecture_id": id, "course_id": l.CourseID, "what": what})
}

// ---- courseware ----

type coursewareView struct {
	Path      string            `json:"path"`
	Name      string            `json:"name"`
	Bytes     int64             `json:"bytes"`
	CreatedAt int64             `json:"created_at"`
	Uploaded  bool              `json:"uploaded"`
	Parse     *canvas.ParseInfo `json:"parse"`
}

func (s *Server) courseware(_ http.ResponseWriter, r *http.Request) (any, error) {
	as, err := s.Lib.Courses.Courseware(r.Context(), r.PathValue("id"))
	if err != nil {
		return nil, err
	}
	out := []coursewareView{}
	for _, a := range as {
		m := canvas.CoursewareInfo(a)
		out = append(out, coursewareView{Path: a.Path, Name: m.Name, Bytes: a.Bytes, CreatedAt: a.CreatedAt, Uploaded: m.Uploaded, Parse: m.Parse})
	}
	if rel := r.URL.Query().Get("former_path"); rel != "" {
		if a, ok := s.Lib.Courses.FormerLectureCourseware(r.Context(), r.PathValue("id"), rel); ok {
			m := canvas.CoursewareInfo(a)
			return []coursewareView{{Path: a.Path, Name: m.Name, Bytes: a.Bytes, CreatedAt: a.CreatedAt, Uploaded: m.Uploaded, Parse: m.Parse}}, nil
		}
		return []coursewareView{}, nil
	}
	return out, nil
}

// uploadCourseware takes the raw file as the request body (?name=file.pdf).
func (s *Server) uploadCourseware(_ http.ResponseWriter, r *http.Request) (any, error) {
	ctx, id := r.Context(), r.PathValue("id")
	name := strings.TrimSpace(r.URL.Query().Get("name"))
	if name == "" {
		return nil, badRequest("缺少文件名")
	}
	a, err := s.Lib.Courses.ImportCourseware(ctx, id, name, r.Body, mineru.MaxBytes)
	if err != nil {
		return nil, badRequest(err.Error())
	}
	var queued bool
	if s.MinerU != nil && s.MinerU.AutoParse() && r.URL.Query().Get("parse") != "0" {
		_, err := s.Jobs.EnqueueAutoParse(ctx, id)
		queued = err == nil
	}
	s.publishLecture(ctx, id, "courseware")
	m := canvas.CoursewareInfo(a)
	return map[string]any{"file": coursewareView{Path: a.Path, Name: m.Name, Bytes: a.Bytes, Uploaded: true}, "parse_queued": queued}, nil
}

func (s *Server) deleteCourseware(_ http.ResponseWriter, r *http.Request) (any, error) {
	ctx, id := r.Context(), r.PathValue("id")
	freed, err := s.Lib.Courses.RemoveCourseware(ctx, id, r.URL.Query().Get("path"))
	if err != nil {
		return nil, badRequest(err.Error())
	}
	s.publishLecture(ctx, id, "courseware")
	return map[string]any{"ok": true, "freed": freed}, nil
}

// coursewareText returns a slice of a parsed courseware file's Markdown,
// for the assistant.
func (s *Server) coursewareText(_ http.ResponseWriter, r *http.Request) (any, error) {
	ctx, id, q := r.Context(), r.PathValue("id"), r.URL.Query()
	as, err := s.Lib.Courses.Courseware(ctx, id)
	if err != nil {
		return nil, err
	}
	former, hasFormer := s.Lib.Courses.FormerLectureCourseware(ctx, id, q.Get("path"))
	if hasFormer {
		as = append(as, former)
	}
	for _, a := range as {
		m := canvas.CoursewareInfo(a)
		if a.Path != q.Get("path") && m.Name != q.Get("path") && (!hasFormer || a.Path != former.Path) {
			continue
		}
		root, err := os.OpenRoot(s.Lib.Root)
		if err != nil {
			return nil, err
		}
		defer root.Close()
		f, _, err := m.OpenParsedMarkdown(ctx, root, a.Path)
		if errors.Is(err, canvas.ErrCoursewareUnparsed) {
			return nil, badRequest(err.Error())
		}
		if err != nil {
			return nil, studyError(err)
		}
		defer f.Close()
		b, err := io.ReadAll(f)
		if err != nil {
			return nil, err
		}
		off, _ := strconv.Atoi(q.Get("offset"))
		n, _ := strconv.Atoi(q.Get("max"))
		if n <= 0 || n > 20000 {
			n = 12000
		}
		text, end, size, err := canvas.UTF16Range(string(b), off, n)
		if err != nil {
			return nil, studyError(err)
		}
		return map[string]any{"name": m.Name, "pages": m.Parse.Pages, "total": size, "offset": off, "next": end,
			"more": end < size, "text": text, "dir": path.Dir(m.Parse.MD)}, nil
	}
	return nil, apiError{http.StatusNotFound, "没有这个课件"}
}

// ---- MinerU ----

func (s *Server) mineruStatus(http.ResponseWriter, *http.Request) (any, error) {
	return s.MinerU.Status(), nil
}

func (s *Server) putMinerU(_ http.ResponseWriter, r *http.Request) (any, error) {
	var in struct {
		Token   *string         `json:"token"`
		Options *mineru.Options `json:"options"`
		Auto    *bool           `json:"auto"`
	}
	if err := decode(r, &in); err != nil {
		return nil, err
	}
	if err := s.MinerU.Update(in.Token, in.Options, in.Auto); err != nil {
		return nil, err
	}
	return s.MinerU.Status(), nil
}

func (s *Server) testMinerU(_ http.ResponseWriter, r *http.Request) (any, error) {
	ctx, cancel := context.WithTimeout(r.Context(), 20*time.Second)
	defer cancel()
	if err := s.MinerU.Test(ctx); err != nil {
		return map[string]any{"ok": false, "error": err.Error()}, nil
	}
	return map[string]any{"ok": true, "status": s.MinerU.Status()}, nil
}

// searchCourseware searches the parsed courseware of a lecture, or of its
// whole course with scope=course.
func (s *Server) classroomPagePreview(_ http.ResponseWriter, r *http.Request) (any, error) {
	q := r.URL.Query()
	page, _ := strconv.Atoi(q.Get("page"))
	out, err := s.Lib.Boards.PreviewClassroomPage(r.Context(), r.PathValue("id"), q.Get("file"), q.Get("rev"), page)
	return out, studyError(err)
}

func (s *Server) displayedCoursewarePage(_ http.ResponseWriter, r *http.Request) (any, error) {
	text := r.URL.Query().Get("visible")
	if len(text) == 0 || len(text) > 8192 {
		return nil, badRequest("快照文字长度无效")
	}
	match, err := s.Lib.Boards.DisplayedPDFPage(r.Context(), r.PathValue("id"), text)
	return map[string]any{"match": match}, studyError(err)
}

func (s *Server) searchCourseware(_ http.ResponseWriter, r *http.Request) (any, error) {
	ctx, id, q := r.Context(), r.PathValue("id"), r.URL.Query()
	ids := []string{id}
	if q.Get("scope") == "course" {
		l, err := s.St.Lecture(ctx, id)
		if err != nil {
			return nil, err
		}
		ls, err := s.St.Lectures(ctx, l.CourseID)
		if err != nil {
			return nil, err
		}
		ids = ids[:0]
		for _, x := range ls {
			ids = append(ids, x.ID)
		}
	}
	limit, _ := strconv.Atoi(q.Get("limit"))
	if limit <= 0 || limit > 30 {
		limit = 8
	}
	return s.Lib.Boards.SearchCourseware(ctx, ids, q.Get("q"), limit)
}
