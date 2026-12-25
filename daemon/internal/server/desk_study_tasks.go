package server

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"maps"
	"net/http"
	"path"
	"slices"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/dl"
	"github.com/walkerkiller/coursive/daemon/internal/jobs"
	"github.com/walkerkiller/coursive/daemon/internal/localasr"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

type studyTaskInput struct {
	KeepVideo bool     `json:"keep_video,omitempty"`
	Request   string   `json:"request_id,omitempty"`
	Canvas    string   `json:"canvas_id,omitempty"`
	Lectures  []string `json:"lecture_ids,omitempty"`
	Kinds     []string `json:"kinds,omitempty"`
	Path      string   `json:"path,omitempty"`
	Action    string   `json:"action,omitempty"`
	Range     []int64  `json:"range_ms,omitempty"`
	Kind      string   `json:"kind,omitempty"`
	Title     string   `json:"title,omitempty"`
	Detail    string   `json:"detail,omitempty"`
	Date      string   `json:"due_date,omitempty"`
	Time      string   `json:"due_time,omitempty"`
	Course    string   `json:"course_id,omitempty"`
	Lecture   string   `json:"lecture_id,omitempty"`
}

func (s *Server) readDeskSchedule(w http.ResponseWriter, r *http.Request, g appGrant) (any, error) {
	var q struct {
		From string `json:"from"`
		To   string `json:"to"`
	}
	if e := deskBody(w, r, &q); e != nil {
		return nil, e
	}
	for _, date := range []string{q.From, q.To} {
		if date != "" && !validDate(date) {
			return nil, canvas.ErrStudyInvalid
		}
	}
	if q.From != "" && q.To != "" && q.From > q.To {
		return nil, canvas.ErrStudyInvalid
	}
	query := store.ScheduleQuery{From: q.From, To: q.To}
	rows, e := s.St.Schedule(r.Context(), query)
	if e != nil {
		return nil, e
	}
	rows = mergeSchedule(rows, s.lmsItems(r.Context(), query))
	if g.Canvas != "" {
		c, e := s.Lib.Boards.CanvasSummaryOf(r.Context(), g.Canvas)
		if e != nil {
			return nil, e
		}
		rows = slices.DeleteFunc(rows, func(it store.ScheduleItem) bool { return !slices.Contains(c.PackIDs, it.CourseID) })
	}
	return rows, nil
}
func (q studyTaskInput) schedule() store.ScheduleItem {
	return store.ScheduleItem{Source: "agent", Kind: q.Kind, Title: q.Title, Detail: q.Detail, DueDate: q.Date, DueTime: q.Time, CourseID: q.Course, LectureID: q.Lecture, TMs: -1}
}
func (s *Server) stageStudyTask(w http.ResponseWriter, r *http.Request, g appGrant, name string) (any, error) {
	var q studyTaskInput
	if e := deskBody(w, r, &q); e != nil {
		return nil, e
	}
	ctx := r.Context()
	if q.Canvas != "" && q.Canvas != g.Canvas {
		return nil, apiError{403, "目标画布未授权"}
	}
	var descriptor *deskPreparation
	switch name {
	case "propose_schedule":
		it := q.schedule()
		if len(q.Detail) > 8000 {
			return nil, canvas.ErrStudyLimit
		}
		if e := checkItem(&it); e != nil {
			return nil, e
		}
		q.Title, q.Kind = it.Title, it.Kind
		if q.Lecture != "" {
			lec, e := s.St.Lecture(ctx, q.Lecture)
			if e != nil || q.Course != "" && q.Course != lec.CourseID {
				return nil, canvas.ErrStudyInvalid
			}
			q.Course = lec.CourseID
		}
		if q.Course != "" {
			if _, e := s.St.Course(ctx, q.Course); e != nil {
				return nil, apiError{404, "课程不存在"}
			}
		}
	case "request_lecture_download", "request_lecture_transcribe":
		if len(q.Lectures) == 0 || len(q.Lectures) > 32 {
			return nil, canvas.ErrStudyLimit
		}
		if name == "request_lecture_transcribe" {
			if q.KeepVideo || len(q.Kinds) > 0 {
				return nil, badRequest("仅转写需要 keep_video=false")
			}
			q.Kinds = []string{"transcript"}
		}
		if len(q.Kinds) == 0 {
			q.Kinds = []string{"video"}
		}
		for _, k := range q.Kinds {
			if name == "request_lecture_download" && !slices.Contains([]string{"video", "slides", "courseware"}, k) {
				return nil, apiError{400, "下载支持 video、slides 和 courseware。转写或解析请另行申请"}
			}
		}
		for _, id := range q.Lectures {
			lec, e := s.St.Lecture(ctx, id)
			if e != nil {
				return nil, apiError{404, "课次不存在"}
			}
			if g.Canvas != "" {
				if e = s.checkCourse(ctx, g.Canvas, lec.CourseID); e != nil {
					return nil, e
				}
			}
		}
	case "request_material_prepare":
		if !g.Headless && g.View == "" || g.Canvas == "" {
			return nil, apiError{403, "请先打开目标画布"}
		}
		q.Canvas = g.Canvas
		switch q.Action {
		case "mineru":
			if len(q.Range) != 0 || !strings.EqualFold(path.Ext(q.Path), ".pdf") {
				return nil, canvas.ErrStudyInvalid
			}
		case "asr_clip", "asr_full":
			if !slices.Contains([]string{".wav", ".mp3", ".ogg", ".mp4", ".mkv", ".m4a", ".webm", ".mov", ".m4v"}, strings.ToLower(path.Ext(q.Path))) {
				return nil, canvas.ErrStudyInvalid
			}
			if q.Action == "asr_clip" && (len(q.Range) != 2 || q.Range[0] < 0 || q.Range[1] <= q.Range[0] || q.Range[1]-q.Range[0] > 180000 || q.Range[1] > 7*24*3600000) || q.Action == "asr_full" && len(q.Range) != 0 {
				return nil, canvas.ErrStudyInvalid
			}
		default:
			return nil, canvas.ErrStudyInvalid
		}
		var e error
		descriptor, e = s.describePreparation(ctx, q)
		if e != nil {
			return nil, e
		}
	}
	if g.Canvas != "" && q.Course != "" {
		if e := s.checkCourse(ctx, g.Canvas, q.Course); e != nil {
			return nil, e
		}
	}
	nonce := q.Request
	q.Request = ""
	a, e := s.registerAppAction(g, name, nonce, q)
	if e != nil {
		return nil, e
	}

	if a.Prepare == nil {
		a.Prepare = descriptor
	}
	if a.State == "pending" && a.Phase == "" {
		if s.bridge.trust.Mode == "full" && (name != "request_lecture_download" && name != "request_lecture_transcribe" || s.withinDownloadQuota(ctx, a, q)) {
			if e = s.applyStudyTask(ctx, a); e != nil {
				return nil, e
			}
		} else {
			s.publishAction(a)
		}
	}
	return s.actionStatus(a), nil
}
func (s *Server) applyStudyTask(ctx context.Context, a *appAction) error {
	var q studyTaskInput
	if e := json.Unmarshal(a.Input, &q); e != nil {
		return e
	}
	if a.View != "" && s.activeDesk().epoch != a.View {
		return apiError{409, "画布已切换，请重新申请"}
	}
	switch a.Name {
	case "propose_schedule":
		it := q.schedule()
		course, ext := s.scheduleCreationInputs(ctx, it)
		r, e := s.Lib.Courses.SaveDeskScheduleOperation(ctx, digest([]byte(a.ID)), it, course, ext)
		if e != nil {
			return studyError(e)
		}
		a.Receipt = map[string]any{"item_id": r.ID, "duplicate": r.Duplicate}
		if r.Created {
			a.Receipt["undo_id"] = "schedule-" + a.ID
			a.Receipt["undo_available"] = true
			s.scheduleChanged(r.ID)
		}
	case "request_lecture_download", "request_lecture_transcribe":
		if a.Name == "request_lecture_transcribe" && (q.KeepVideo || !slices.Equal(q.Kinds, []string{"transcript"})) {
			return badRequest("转写请求已改变，请重新申请")
		}
		enqueue := s.bridge.download
		if enqueue == nil {
			if s.Jobs == nil {
				return apiError{503, "下载队列不可用"}
			}
			enqueue = func(ctx context.Context, id string, kinds []string) ([]store.Job, error) {
				return s.Jobs.EnqueueDeskDownload(ctx, a.ID, id, kinds, a.OwnerReviewed)
			}
		}
		var ids, failed []string
		conflict := false
		for _, id := range q.Lectures {
			rows, e := enqueue(ctx, id, q.Kinds)
			if e != nil {
				conflict = conflict || errors.Is(e, jobs.ErrTranscriptConflict)
				failed = append(failed, id)
			}
			for _, job := range rows {
				ids = append(ids, job.ID)
			}
		}
		if len(ids) == 0 && len(failed) > 0 {
			if conflict {
				return apiError{409, jobs.ErrTranscriptConflict.Error()}
			}
			return apiError{503, "下载队列不可用"}
		}
		a.Receipt = map[string]any{"job_ids": ids}
		if len(failed) > 0 {
			a.Receipt["failed_lectures"] = failed
		}
	case "request_material_prepare":
		if a.Phase != "" {
			return nil
		}
		if e := s.checkPreparation(ctx, q, a.Prepare); e != nil {
			return e
		}
		if q.Action == "mineru" && !s.rememberedCloud(a.Prepare) {
			a.Phase = "provider"
			a.Challenge = rand.Text()
			s.publishAction(a)
			return nil
		}
		s.startDeskPreparation(a, q)
		return nil
	}
	a.State = "accepted"
	a.Approved = true
	s.publishAction(a)
	return nil
}

// Called with bridge.mu held while granting the next foreground step.
func (s *Server) hasPreparationGrant(a *appAction) bool {
	s.refreshDeskPolicy()
	if !s.bridge.enabled || a.View != "" && s.activeDesk().epoch != a.View {
		return false
	}
	for _, g := range s.bridge.grants {
		if g.Session == a.Session && g.View == a.View && (a.View != "" || s.trustedDeskTarget(s.Ctx, a.Target)) && time.Now().Before(g.Until) {
			return true
		}
	}
	return false
}
func (s *Server) decideCloud(w http.ResponseWriter, r *http.Request, a *appAction) (any, error) {
	var v struct {
		Challenge string `json:"challenge"`
		Remember  bool   `json:"remember_course"`
	}
	if e := deskBody(w, r, &v); e != nil {
		return nil, e
	}
	if a.State != "pending" || !s.hasPreparationGrant(a) || a.Prepare == nil || v.Challenge == "" || v.Challenge != a.Challenge {
		return nil, apiError{409, "同意请求已失效，请重新查看"}
	}
	var q studyTaskInput
	if e := json.Unmarshal(a.Input, &q); e != nil {
		return nil, e
	}
	if e := s.checkPreparation(r.Context(), q, a.Prepare); e != nil {
		a.State = "expired"
		a.Failure = "原件或云服务目标已变更"
		if a.cancel != nil {
			a.cancel()
		}
		s.publishAction(a)
		return nil, e
	}
	if v.Remember {
		if s.bridge.trust.Mode != "full" || a.Prepare.Course == "" {
			return nil, apiError{403, "需要明确的课程与全库授权"}
		}
		p := s.bridge.trust
		p.Cloud = maps.Clone(p.Cloud)
		if p.Cloud == nil {
			p.Cloud = map[string]string{}
		}
		p.Cloud[a.Prepare.Course] = cloudGrantFingerprint(a.Prepare)
		if len(p.Cloud) > 128 {
			return nil, canvas.ErrStudyLimit
		}
		if e := s.bridge.saveTrust(p); e != nil {
			return nil, e
		}
	}
	a.Challenge = ""
	switch a.Phase {
	case "provider":
		s.startDeskPreparation(a, q)
	case "upload":
		a.Phase = "working"
		close(a.permit)
		s.publishAction(a)
	default:
		return nil, apiError{409, "同意请求已结束"}
	}
	return map[string]any{"state": a.State, "phase": a.Phase}, nil
}
func (s *Server) startDeskPreparation(a *appAction, q studyTaskInput) {
	a.Phase = "working"
	a.Deadline = time.Now().Add(time.Hour)
	ctx, cancel := context.WithTimeout(s.Ctx, time.Hour)
	a.cancel = cancel
	s.publishAction(a)
	s.spawn(func() {
		defer cancel()
		receipt, e := s.runPreparation(ctx, a, q)
		s.bridge.mu.Lock()
		defer s.bridge.mu.Unlock()
		// A local publish can win the race with revocation. Record its receipt
		// even when the session closed after the bytes were committed.
		if a.State != "pending" && e != nil {
			return
		}
		if e != nil {
			a.State = "expired"
			a.Failure = e.Error()
		} else {
			a.State = "accepted"
			a.Approved = true
			a.Receipt = receipt
		}
		a.Phase = ""
		a.Challenge = ""
		s.publishAction(a)
	})
}

func (s *Server) undoDeskSchedule(ctx context.Context, id string) (any, error) {
	item, err := s.Lib.Courses.UndoDeskScheduleOperation(ctx, digest([]byte(id)))
	if err != nil {
		return nil, studyError(err)
	}
	s.bridge.audit.record("schedule_undo", "", "undone", "")
	s.scheduleChanged(item)
	return map[string]any{"undone": true, "item_id": item, "undo_available": false}, nil
}

func cloudGrantFingerprint(d *deskPreparation) string {
	b, _ := json.Marshal([]any{"coursive/course-cloud/v1", d.Course, d.Provider, d.Destination, d.Mode, d.Options, d.Credential})
	return digest(b)
}
func (s *Server) rememberedCloud(d *deskPreparation) bool {
	return s.bridge.trust.Mode == "full" && d != nil && d.Course != "" && s.bridge.trust.Cloud[d.Course] == cloudGrantFingerprint(d)
}
func (s *Server) withinDownloadQuota(ctx context.Context, a *appAction, q studyTaskInput) bool {
	n := len(q.Lectures) * len(q.Kinds)
	for _, lecture := range q.Lectures {
		for _, kind := range q.Kinds {
			j, e := s.St.Job(ctx, lecture+"-"+kind)
			if e == nil && (j.Error == dl.ErrReviewDownloadSize.Error() || j.TotalBytes > 512<<20) {
				return false
			}
		}
	}
	for _, other := range s.bridge.actions {
		if other == a || other.Session != a.Session || other.Name != "request_lecture_download" && other.Name != "request_lecture_transcribe" {
			continue
		}
		ids, _ := other.Receipt["job_ids"].([]string)
		for _, id := range ids {
			job, e := s.St.Job(ctx, id)
			if e != nil || job.State == "queued" || job.State == "running" {
				n++
			}
		}
	}
	if n > 4 {
		return false
	}
	free, e := localasr.AvailableBytes(s.Lib.Root)
	return e == nil && free > int64(n)*(512<<20)+(2<<30)
}
