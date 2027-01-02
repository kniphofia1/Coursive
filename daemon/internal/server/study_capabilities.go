package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"math"
	"net/http"
	"os"
	"slices"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// The registry checks which fields each study operation accepts. Omitted note
// fields leave the corresponding text alone, even when the other is cleared.
type studyArgs struct {
	CourseID      string   `json:"course_id"`
	LectureID     string   `json:"lecture_id"`
	NoteID        string   `json:"note_id"`
	Title         *string  `json:"title"`
	Body          *string  `json:"body"`
	ExpectedTitle *string  `json:"expected_title"`
	ExpectedBody  *string  `json:"expected_body"`
	LocalOnly     bool     `json:"local_only"`
	AtSec         *float64 `json:"at_sec"`
	Text          string   `json:"text"`
	Chapters      []struct {
		StartSec int64  `json:"start_sec"`
		Title    string `json:"title"`
		Summary  string `json:"summary"`
	} `json:"chapters"`
}

type outlineValues struct {
	LectureID string          `json:"lecture_id"`
	Chapters  []store.Chapter `json:"chapters"`
}

// Keep undo snapshots out of the public result returned by get_action_status.
type outlineChange struct {
	LectureID         string
	Previous, Written []store.Chapter
}

type noteChange struct {
	ID, CourseID, LectureID string
	Title, BodyHash         string
	Previous                *noteText `json:",omitempty"`
}

type noteText struct {
	Title, Body string
}

func (out *capabilityOutcome) done(values any) error {
	var err error
	out.State = "done"
	out.Values, err = json.Marshal(values)
	return err
}

func (s *Server) runStudyCapability(r *http.Request, g appGrant, id string, raw []byte, rec deskReceipt, out *capabilityOutcome) error {
	var q studyArgs
	if json.Unmarshal(raw, &q) != nil {
		return badRequest("学习资料参数无效")
	}
	ctx := r.Context()
	missing := func(key string, err error) error {
		if errors.Is(err, sql.ErrNoRows) {
			out.Reason = "找不到 " + key + " 指向的内容"
			return nil
		}
		return err
	}
	if q.CourseID != "" {
		if _, err := s.St.Course(ctx, q.CourseID); err != nil {
			return missing("course_id", err)
		}
	}
	var lecture store.Lecture
	var err error
	if q.LectureID != "" {
		lecture, err = s.St.Lecture(ctx, q.LectureID)
		if err != nil {
			return missing("lecture_id", err)
		}
		if q.CourseID != "" && q.CourseID != lecture.CourseID {
			out.Reason = "课次与目标课程不匹配"
			return nil
		}
	}
	var note store.Note
	if q.NoteID != "" {
		note, err = s.St.Note(ctx, q.NoteID)
		if err != nil {
			return missing("note_id", err)
		}
		if q.LectureID != "" && q.LectureID != note.LectureID || q.CourseID != "" && q.CourseID != note.CourseID {
			out.Reason = "笔记与目标课程或课次不匹配"
			return nil
		}
	}
	switch id {
	case "outline.read", "outline.write":
		prev, err := s.St.Timeline(ctx, lecture.ID)
		if err != nil {
			return err
		}
		if id == "outline.read" {
			return out.done(outlineValues{lecture.ID, prev})
		}
		return s.writeOutline(ctx, q, lecture, prev, rec, out)
	case "note.read":
		if q.NoteID != "" {
			return out.done(struct {
				Note store.Note `json:"note"`
			}{note})
		}
		if q.CourseID == "" && q.LectureID == "" {
			out.Reason = "请提供 note_id、course_id 或 lecture_id"
			return nil
		}
		notes, err := s.St.Notes(ctx, q.CourseID, q.LectureID)
		if err != nil {
			return err
		}
		return out.done(struct {
			Notes []store.Note `json:"notes"`
		}{notes})
	case "note.write":
		return s.writeStudyNote(ctx, q, lecture, note, rec, out)
	case "slides.read":
		return s.readStudySlides(r, g, q, out)
	}
	return badRequest("没有这项学习操作")
}

func checkStudyReceiptSize(rec deskReceipt, preview json.RawMessage) error {
	rec.Applied = time.Now().UnixNano()
	b, err := json.Marshal(rec)
	if err != nil {
		return err
	}
	// Reserve the exact envelope added by finishChange (state, receipt_id and values).
	if len(b)+len(preview)+128+len(rec.ID) > 2<<20 {
		return canvas.ErrStudyLimit
	}
	return nil
}

func (s *Server) writeOutline(ctx context.Context, q studyArgs, lecture store.Lecture, prev []store.Chapter, rec deskReceipt, out *capabilityOutcome) error {
	var chapters []store.Chapter
	for _, item := range q.Chapters {
		if item.StartSec > (math.MaxInt64-60000)/1000 {
			return badRequest("start_sec 的值无效")
		}
		title := strings.TrimSpace(item.Title)
		if summary := strings.TrimSpace(item.Summary); title != "" && summary != "" {
			title += " — " + summary
		}
		chapters = append(chapters, store.Chapter{StartMs: item.StartSec * 1000, Title: strings.Join(strings.Fields(title), " ")})
	}
	if len(chapters) == 0 {
		chapters = courses.ParseTimeline(q.Text)
	}
	next, err := s.Lib.Courses.LectureTimeline(ctx, lecture, chapters)
	if err != nil {
		out.Reason = err.Error()
		return nil
	}
	if slices.Equal(next, prev) {
		out.State = "unchanged"
		return nil
	}
	rec.Outline = &outlineChange{lecture.ID, prev, next}
	preview, err := json.Marshal(outlineValues{lecture.ID, next})
	if err != nil {
		return err
	}
	if err := checkStudyReceiptSize(rec, preview); err != nil {
		return err
	}
	if err := s.openReceipt(ctx, &rec); err != nil {
		return err
	}
	written, err := s.Lib.Courses.SaveTimelineIfCurrent(ctx, lecture.ID, chapters, prev)
	if err != nil {
		return s.studyWriteError(rec.ID, out, err)
	}
	rec.Outline.Written = written
	s.outlineChanged(ctx, lecture.ID)
	out.Receipt = rec.ID
	if err := out.done(outlineValues{lecture.ID, written}); err != nil {
		return err
	}
	return s.finishChange(rec, nil, out.Values)
}

func (s *Server) outlineChanged(ctx context.Context, id string) {
	s.publishLecture(ctx, id, "timeline")
	if s.Data != nil {
		s.Data.Soon(s.Ctx)
	}
}

func (s *Server) writeStudyNote(ctx context.Context, q studyArgs, lecture store.Lecture, old store.Note, rec deskReceipt, out *capabilityOutcome) error {
	n := old
	if q.NoteID == "" {
		if (q.CourseID == "" && q.LectureID == "") || q.Title == nil || q.Body == nil {
			out.Reason = "新建笔记需要 course_id 或 lecture_id，以及 title 和 body"
			return nil
		}
		if q.ExpectedTitle != nil || q.ExpectedBody != nil {
			out.Reason = "校验原笔记需要 note_id"
			return nil
		}
		courseID := q.CourseID
		if lecture.ID != "" {
			courseID = lecture.CourseID
		}
		n = store.Note{ID: canvas.NewID(), CreateOnly: true, CourseID: courseID, LectureID: q.LectureID, Source: "agent"}
	} else {
		if q.Title == nil && q.Body == nil {
			out.Reason = "编辑笔记需要 title 或 body"
			return nil
		}
		if q.ExpectedTitle != nil && *q.ExpectedTitle != old.Title || q.ExpectedBody != nil && *q.ExpectedBody != old.Body {
			out.State, out.Reason = "stale", "笔记已变化，请重新查看"
			return nil
		}
	}
	if q.Title != nil {
		n.Title = *q.Title
	}
	if q.Body != nil {
		n.Body = *q.Body
	}
	n = courses.NormalizeNote(n)
	if !n.CreateOnly && n.Title == old.Title && n.Body == old.Body {
		out.State = "unchanged"
		return nil
	}
	// The written body is only compared. Keeping its digest leaves room for
	// the original Markdown even when JSON escaping expands both bodies.
	rec.Note = &noteChange{ID: n.ID, CourseID: n.CourseID, LectureID: n.LectureID, Title: n.Title, BodyHash: digest([]byte(n.Body))}
	if !n.CreateOnly {
		rec.Note.Previous = &noteText{old.Title, old.Body}
		n.BaseTitle, n.BaseBody = &old.Title, &old.Body
	}
	preview, err := json.Marshal(map[string]string{"note_id": n.ID, "course_id": n.CourseID, "lecture_id": n.LectureID, "title": n.Title})
	if err != nil {
		return err
	}
	if err := checkStudyReceiptSize(rec, preview); err != nil {
		return err
	}
	if err := s.openReceipt(ctx, &rec); err != nil {
		return err
	}
	saved, err := s.Lib.Courses.SaveNote(ctx, n)
	if err != nil {
		return s.studyWriteError(rec.ID, out, err)
	}
	rec.Note.ID, rec.Note.CourseID = saved.ID, saved.CourseID
	s.notesChanged(saved)
	out.Receipt = rec.ID
	if err := out.done(map[string]string{"note_id": saved.ID, "course_id": saved.CourseID, "lecture_id": saved.LectureID, "title": saved.Title}); err != nil {
		return err
	}
	return s.finishChange(rec, nil, out.Values)
}

func (s *Server) studyWriteError(id string, out *capabilityOutcome, err error) error {
	if errors.Is(err, canvas.ErrStudyConflict) || errors.Is(err, store.ErrTimelineChanged) {
		out.State, out.Reason = "stale", "内容已变化，请重新查看"
		return s.discardReceipt(id)
	}
	return err
}

func (s *Server) undoStudyChange(ctx context.Context, rec deskReceipt) ([]string, error) {
	var err error
	var title string
	switch rec.Name {
	case "outline.write":
		c := rec.Outline
		if c == nil {
			return nil, canvas.ErrStudyInvalid
		}
		title = "课程大纲"
		err = s.Lib.Courses.RestoreTimelineIfCurrent(ctx, c.LectureID, c.Previous, c.Written)
		if err == nil {
			s.outlineChanged(ctx, c.LectureID)
		}
	case "note.write":
		c := rec.Note
		if c == nil || c.ID == "" || c.BodyHash == "" {
			return nil, canvas.ErrStudyInvalid
		}
		title = c.Title
		err = s.undoStudyNote(ctx, c)
	default:
		return nil, canvas.ErrStudyInvalid
	}
	if errors.Is(err, canvas.ErrStudyConflict) || errors.Is(err, store.ErrTimelineChanged) {
		return []string{title}, nil
	}
	return nil, err
}

func (s *Server) undoStudyNote(ctx context.Context, c *noteChange) error {
	current, err := s.St.Note(ctx, c.ID)
	if errors.Is(err, sql.ErrNoRows) {
		if c.Previous != nil {
			return canvas.ErrStudyConflict
		}
		return nil
	}
	if err != nil {
		return err
	}
	if current.CourseID != c.CourseID || current.LectureID != c.LectureID || current.Title != c.Title || digest([]byte(current.Body)) != c.BodyHash {
		return canvas.ErrStudyConflict
	}
	if c.Previous == nil {
		err = s.Lib.Courses.DeleteNoteIfCurrent(ctx, current)
		if errors.Is(err, sql.ErrNoRows) {
			return nil
		}
		if err == nil {
			s.noteDeleted(current.ID)
		}
		return err
	}
	n := current
	n.BaseTitle, n.BaseBody = &current.Title, &current.Body
	n.Title, n.Body = c.Previous.Title, c.Previous.Body
	saved, err := s.Lib.Courses.SaveNote(ctx, n)
	if err == nil {
		s.notesChanged(saved)
	}
	return err
}

// A source URL can carry a credential. Only local files have a public path.
type studySlide struct {
	Idx   int    `json:"idx"`
	TSec  int64  `json:"t_sec"`
	IsKey bool   `json:"is_key"`
	Abs   string `json:"abs,omitempty"`
}

func (s *Server) readStudySlides(r *http.Request, g appGrant, q studyArgs, out *capabilityOutcome) error {
	var slides []store.Slide
	var err error
	if q.LocalOnly || s.Sources == nil {
		slides, err = s.St.Slides(r.Context(), q.LectureID)
		if err != nil {
			return err
		}
	} else {
		// A source request must not block withdrawal of the grant.
		func() {
			s.bridge.mu.Unlock()
			defer s.bridge.mu.Lock()
			slides, err = s.lectureSlides(r.Context(), q.LectureID)
		}()
		s.refreshDeskPolicy()
		now, live := s.bridge.grants[appBearer(r)]
		if !live || now.Session != g.Session || !time.Now().Before(now.Until) || s.bridge.trust.Mode != "full" ||
			(now.View != "" && !s.currentWorkspace(r, now)) {
			out.Reason = "外部助手授权已失效"
			return nil
		}
		if err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				out.Reason = "找不到 lecture_id 指向的内容"
				return nil
			}
			return apiError{http.StatusBadGateway, "无法从课程来源读取课件"}
		}
	}
	root, err := os.OpenRoot(s.Lib.Root)
	if err != nil {
		return err
	}
	defer root.Close()
	rows := make([]studySlide, len(slides))
	var current *studySlide
	for i, slide := range slides {
		rows[i] = studySlide{Idx: slide.Idx, TSec: slide.TSec, IsKey: slide.IsKey}
		if slide.Path != "" {
			if info, err := root.Stat(slide.Path); err == nil && info.Mode().IsRegular() {
				rows[i].Abs = s.Lib.Boards.Abs(slide.Path)
			}
		}
		if q.AtSec != nil && float64(slide.TSec) <= *q.AtSec && (current == nil || slide.TSec >= current.TSec) {
			current = &rows[i]
		}
	}
	return out.done(struct {
		LectureID string       `json:"lecture_id"`
		Slides    []studySlide `json:"slides"`
		Current   *studySlide  `json:"current,omitempty"`
	}{q.LectureID, rows, current})
}
