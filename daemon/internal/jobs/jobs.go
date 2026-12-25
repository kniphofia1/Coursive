// Package jobs schedules downloads and transcription with per-kind
// concurrency, pause/resume and persistence across restarts.
package jobs

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/asr"
	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/dl"
	"github.com/walkerkiller/coursive/daemon/internal/events"
	"github.com/walkerkiller/coursive/daemon/internal/library"
	"github.com/walkerkiller/coursive/daemon/internal/mineru"
	"github.com/walkerkiller/coursive/daemon/internal/sources"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// courseware fetches files the source attaches (rare); parse turns uploaded
// courseware into Markdown with MinerU.
var Kinds = []string{"video", "slides", "courseware", "transcript", "parse"}

type Config struct {
	VideoParallel int    `json:"video_parallel"`
	Stream        string `json:"stream"` // preferred stream label, "" = first
	KeepAudio     bool   `json:"keep_audio"`
	// DeleteVideoAfterTranscript removes the lecture's downloaded video once
	// its transcript is saved, to save space.
	DeleteVideoAfterTranscript bool `json:"delete_video_after_transcript"`
	SlideParallel              int  `json:"slide_parallel"`
}

type Manager struct {
	St  *store.Store
	Lib *library.Library
	// Source returns the provider that owns a course.
	Source func(ctx context.Context, course string) (*sources.Provider, error)
	Eng    *dl.Engine
	ASR    *asr.Pool
	Bus    *events.Bus
	// ParseCourseware produces Markdown and images from an uploaded document.
	ParseCourseware func(ctx context.Context, file, out string, progress mineru.Progress) (pages int, mode string, err error)

	cfg        atomic.Pointer[Config]
	activeJobs sync.WaitGroup
	mu         sync.Mutex
	running    map[string]*runCtl
	removing   map[string]bool
	live       map[string]*store.Job
	busy       map[string]int
	retry      map[string]retryState
	wake       chan struct{}
}

type runCtl struct {
	cancel context.CancelFunc
	reason atomic.Value // "paused" | "canceled"
	done   chan struct{}
}

func New(st *store.Store, lib *library.Library, source func(context.Context, string) (*sources.Provider, error), eng *dl.Engine, a *asr.Pool, bus *events.Bus) *Manager {
	m := &Manager{St: st, Lib: lib, Source: source, Eng: eng, ASR: a, Bus: bus,
		running: map[string]*runCtl{}, removing: map[string]bool{}, live: map[string]*store.Job{}, busy: map[string]int{}, retry: map[string]retryState{}, wake: make(chan struct{}, 1)}
	m.SetConfig(Config{VideoParallel: 2, SlideParallel: 8})
	return m
}

func (m *Manager) SetConfig(c Config) {
	if c.VideoParallel <= 0 {
		c.VideoParallel = 2
	}
	if c.SlideParallel <= 0 {
		c.SlideParallel = 8
	}
	m.cfg.Store(&c)
	m.poke()
}

func (m *Manager) limit(kind string) int {
	c := m.cfg.Load()
	switch kind {
	case "video":
		return c.VideoParallel
	case "transcript":
		return 2
	case "parse":
		return 1
	default:
		return 3
	}
}

func (m *Manager) poke() {
	select {
	case m.wake <- struct{}{}:
	default:
	}
}

func jobID(lectureID, kind string) string { return lectureID + "-" + kind }

// Enqueue queues the given artifact kinds for a lecture (idempotent). A
// paused, failed or canceled job is queued again with its progress, and its
// download resumes from the checkpoint.
func (m *Manager) Enqueue(ctx context.Context, lectureID string, kinds []string) ([]store.Job, error) {
	return m.enqueue(ctx, lectureID, kinds, false)
}

func (m *Manager) EnqueueAutoParse(ctx context.Context, lectureID string) ([]store.Job, error) {
	return m.enqueue(ctx, lectureID, []string{"parse"}, false)
}

// EnqueueReviewedDownload keeps a learner's explicit pause in effect.
func (m *Manager) EnqueueReviewedDownload(ctx context.Context, lectureID string, kinds []string) ([]store.Job, error) {
	return m.enqueue(ctx, lectureID, kinds, true)
}

func (m *Manager) enqueue(ctx context.Context, lectureID string, kinds []string, keepPaused bool) ([]store.Job, error) {
	lec, err := m.St.Lecture(ctx, lectureID)
	if err != nil {
		return nil, fmt.Errorf("未知节次 %s", lectureID)
	}
	c, err := m.St.Course(ctx, lec.CourseID)
	if err != nil {
		return nil, err
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	var out []store.Job
	for _, k := range kinds {
		valid := false
		for _, v := range Kinds {
			valid = valid || v == k
		}
		if !valid {
			return nil, fmt.Errorf("未知任务类型 %s", k)
		}
		id := jobID(lectureID, k)
		if m.removing[id] {
			return nil, errRemovalInProgress
		}
		// Resuming an existing attempt cannot change its media policy. Only
		// an explicit new job after a completed attempt starts in normal mode.
		if _, err := m.St.DB.ExecContext(ctx, `UPDATE jobs SET desk_owner='',
			local_transcript=CASE WHEN state='done' THEN 0 ELSE local_transcript END
			WHERE id=? AND (desk_owner<>'' OR (state='done' AND local_transcript<>0))`, id); err != nil {
			return nil, err
		}
		j, lookupErr := m.St.Job(ctx, id)
		if lookupErr != nil && !errors.Is(lookupErr, sql.ErrNoRows) {
			return nil, lookupErr
		}
		if keepPaused && lookupErr == nil && j.State == "paused" {
			out = append(out, j)
			continue
		}
		delete(m.retry, id)
		if lookupErr == nil && j.State != "done" {
			if j.State != "running" && j.State != "queued" {
				j.State, j.Error = "queued", ""
				if err := m.St.PutJob(ctx, j); err != nil {
					return nil, err
				}
				m.Bus.Publish("job", j)
			}
			out = append(out, j)
			continue
		}
		j = store.Job{ID: id, CourseID: lec.CourseID, LectureID: lectureID, Kind: k, State: "queued",
			Title: strings.TrimSpace(c.Title + " · " + lec.Title)}
		if err := m.St.PutJob(ctx, j); err != nil {
			return nil, err
		}
		j, err = m.St.Job(ctx, id)
		if err != nil {
			return nil, err
		}
		m.Bus.Publish("job", j)
		out = append(out, j)
	}
	m.poke()
	return out, nil
}

// EnqueueDeskDownload leaves existing jobs in their current state. Ownership
// is recorded in the same insert as the queued job and survives a restart.
func (m *Manager) EnqueueDeskDownload(ctx context.Context, owner, lectureID string, kinds []string, reviewed bool) ([]store.Job, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	lec, e := m.St.Lecture(ctx, lectureID)
	if e != nil {
		return nil, e
	}
	c, e := m.St.Course(ctx, lec.CourseID)
	if e != nil {
		return nil, e
	}
	if reviewed {
		owner = "review-" + owner
	} else {
		owner = "auto-" + owner
	}
	rows := []store.Job{}
	defer m.poke()
	for _, k := range kinds {
		id := jobID(lectureID, k)
		if m.removing[id] {
			return rows, errRemovalInProgress
		}
		if reviewed {
			_, e = m.St.DB.ExecContext(ctx, `UPDATE jobs SET state='queued',error='',desk_owner=? WHERE id=? AND state='paused' AND error=? AND desk_owner LIKE 'auto-%'`, owner, id, dl.ErrReviewDownloadSize.Error())
			if e != nil {
				return rows, e
			}
		}
		now := time.Now().Unix()
		_, e = m.St.DB.ExecContext(ctx, `INSERT INTO jobs(id, course_id, lecture_id, kind, title, state, created_at, updated_at, desk_owner, local_transcript)
			VALUES(?,?,?,?,?,'queued',?,?,?,?) ON CONFLICT(id) DO UPDATE SET desk_owner=CASE WHEN jobs.desk_owner LIKE 'auto-%' THEN 'auto-shared' ELSE '' END
			WHERE jobs.desk_owner<>excluded.desk_owner AND jobs.local_transcript=excluded.local_transcript`,
			id, lec.CourseID, lectureID, k, strings.TrimSpace(c.Title+" · "+lec.Title), now, now, owner, k == "transcript")
		if e == nil && k == "transcript" {
			var local bool
			if e = m.St.DB.QueryRowContext(ctx, "SELECT local_transcript FROM jobs WHERE id=?", id).Scan(&local); e == nil && !local {
				return rows, ErrTranscriptConflict
			}
		}
		if e != nil {
			return rows, e
		}
		j, e := m.St.Job(ctx, id)
		if e != nil {
			return rows, e
		}
		rows = append(rows, j)
		m.Bus.Publish("job", j)
	}
	return rows, nil
}

// Undo only this task's outstanding work. Completed downloads and subsequent
// user changes remain available under their existing job IDs.
func (m *Manager) UndoDeskDownload(ctx context.Context, owner, id string) (bool, error) {
	m.mu.Lock()
	defer m.mu.Unlock()
	var state, actual string
	e := m.St.DB.QueryRowContext(ctx, "SELECT state,desk_owner FROM jobs WHERE id=?", id).Scan(&state, &actual)
	if errors.Is(e, sql.ErrNoRows) {
		return true, nil
	}
	if e != nil {
		return false, e
	}
	if (actual != "auto-"+owner && actual != "review-"+owner) || m.removing[id] {
		return false, nil
	}
	if state == "canceled" {
		return true, nil
	}
	if state != "queued" && state != "running" {
		return false, nil
	}
	return true, m.stopLocked(ctx, id, "canceled")
}

// Revocation stops outstanding assistant-owned downloads, including those
// restored from a previous daemon process. Owner-controlled jobs carry no tag.
func (m *Manager) RevokeDeskDownloads(ctx context.Context) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	rows, e := m.St.DB.QueryContext(ctx, "SELECT id FROM jobs WHERE desk_owner<>'' AND state IN ('running','queued')")
	if e != nil {
		return e
	}
	var ids []string
	for rows.Next() {
		var id string
		if e = rows.Scan(&id); e != nil {
			rows.Close()
			return e
		}
		ids = append(ids, id)
	}
	e = errors.Join(rows.Err(), rows.Close())
	if e != nil {
		return e
	}
	for _, id := range ids {
		if e = m.stopLocked(ctx, id, "canceled"); e != nil {
			return e
		}
	}
	return nil
}

// List merges persisted jobs with live speed/stage information.
func (m *Manager) List(ctx context.Context) ([]store.Job, error) {
	js, err := m.St.Jobs(ctx)
	if err != nil {
		return nil, err
	}
	m.mu.Lock()
	defer m.mu.Unlock()
	for i := range js {
		if l, ok := m.live[js[i].ID]; ok {
			js[i] = *l
		} else if r, ok := m.retry[js[i].ID]; ok && js[i].State == "queued" {
			js[i].RetryAt = r.at.Unix()
		}
	}
	return js, nil
}

func (m *Manager) clearRetry(id string) {
	m.mu.Lock()
	delete(m.retry, id)
	m.mu.Unlock()
}

// Bulk pauses every queued or running job, resumes every paused one,
// retries every failed one or cancels every unfinished one; ids, when
// given, limit it to those jobs. It
// returns how many jobs it changed.
func (m *Manager) Bulk(ctx context.Context, action string, ids []string) (int, error) {
	from := map[string][]string{"pause": {"queued", "running"}, "resume": {"paused"}, "retry": {"failed"}, "cancel": {"queued", "running", "paused"}}[action]
	if from == nil {
		return 0, fmt.Errorf("未知操作 %s", action)
	}
	js, err := m.St.Jobs(ctx, from...)
	if err != nil {
		return 0, err
	}
	only := map[string]bool{}
	for _, id := range ids {
		only[id] = true
	}
	n := 0
	for _, j := range js {
		if len(ids) > 0 && !only[j.ID] {
			continue
		}
		switch action {
		case "pause":
			err = m.Pause(ctx, j.ID)
		case "cancel":
			err = m.Cancel(ctx, j.ID)
		default:
			err = m.Resume(ctx, j.ID)
		}
		if err != nil {
			return n, err
		}
		n++
	}
	return n, nil
}

func (m *Manager) Pause(ctx context.Context, id string) error  { return m.stop(ctx, id, "paused") }
func (m *Manager) Cancel(ctx context.Context, id string) error { return m.stop(ctx, id, "canceled") }

func (m *Manager) stop(ctx context.Context, id, reason string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if _, err := m.St.DB.ExecContext(ctx, "UPDATE jobs SET desk_owner='' WHERE id=? AND desk_owner<>''", id); err != nil {
		return err
	}
	return m.stopLocked(ctx, id, reason)
}
func (m *Manager) stopLocked(ctx context.Context, id, reason string) error {
	if m.removing[id] {
		return errRemovalInProgress
	}
	rc := m.running[id]
	delete(m.retry, id)
	if rc != nil {
		rc.reason.Store(reason)
		rc.cancel()
		return nil
	}
	j, err := m.St.Job(ctx, id)
	if err != nil {
		return err
	}
	if j.State == "queued" || (reason == "canceled" && j.State != "done") {
		j.State = reason
		if err := m.St.PutJob(ctx, j); err != nil {
			return err
		}
		m.Bus.Publish("job", j)
	}
	return nil
}

func (m *Manager) Resume(ctx context.Context, id string) error {
	m.mu.Lock()
	defer m.mu.Unlock()
	if _, err := m.St.DB.ExecContext(ctx, "UPDATE jobs SET desk_owner='' WHERE id=? AND desk_owner<>''", id); err != nil {
		return err
	}
	if m.removing[id] {
		return errRemovalInProgress
	}
	j, err := m.St.Job(ctx, id)
	if err != nil {
		return err
	}
	if j.State == "running" || (j.State == "queued" && j.Error == "") {
		return nil
	}
	delete(m.retry, id) // a job waiting to retry runs now
	j.State, j.Error = "queued", ""
	if err := m.St.PutJob(ctx, j); err != nil {
		return err
	}
	m.Bus.Publish("job", j)
	m.poke()
	return nil
}

// Run is the scheduler loop.
func (m *Manager) Run(ctx context.Context) {
	// Jobs interrupted by a previous shutdown go back to the queue.
	m.mu.Lock()
	if js, err := m.St.Jobs(ctx, "running"); err == nil {
		for _, j := range js {
			if m.removing[j.ID] {
				continue
			}
			j.State = "queued"
			m.St.PutJob(ctx, j)
		}
	}
	m.mu.Unlock()
	t := time.NewTicker(3 * time.Second)
	defer t.Stop()
	for {
		m.schedule(ctx)
		select {
		case <-ctx.Done():
			return
		case <-m.wake:
		case <-t.C:
		}
	}
}

// WaitActive waits for all jobs once the scheduler has stopped.
func (m *Manager) WaitActive() { m.activeJobs.Wait() }

func (m *Manager) schedule(ctx context.Context) {
	js, err := m.St.Jobs(ctx, "queued")
	if err != nil {
		return
	}
	// oldest first
	for i := len(js) - 1; i >= 0; i-- {
		j := js[i]
		m.mu.Lock()
		if m.running[j.ID] != nil || m.removing[j.ID] || m.busy[j.Kind] >= m.limit(j.Kind) || time.Now().Before(m.retry[j.ID].at) {
			m.mu.Unlock()
			continue
		}
		// The queued snapshot may predate a completed removal or cancellation.
		jj, err := m.St.Job(ctx, j.ID)
		if err != nil || jj.State != "queued" {
			m.mu.Unlock()
			continue
		}
		jj.State, jj.Error = "running", ""
		if err := m.St.PutJob(ctx, jj); err != nil {
			m.mu.Unlock()
			continue
		}
		jctx, cancel := context.WithCancel(ctx)
		rc := &runCtl{cancel: cancel, done: make(chan struct{})}
		m.running[j.ID] = rc
		m.busy[j.Kind]++
		m.live[j.ID] = &jj
		m.mu.Unlock()
		m.Bus.Publish("job", jj)
		m.activeJobs.Go(func() { m.run(jctx, rc, jj) })
	}
}

func (m *Manager) update(j *store.Job, f func(*store.Job)) {
	m.mu.Lock()
	f(j)
	cp := *j
	m.mu.Unlock()
	m.Bus.Publish("job", cp)
}

func (m *Manager) run(ctx context.Context, rc *runCtl, j store.Job) {
	defer rc.cancel()
	m.mu.Lock()
	live := m.live[j.ID]
	m.mu.Unlock()
	var lastSave time.Time
	progress := func(f func(*store.Job)) {
		m.update(live, f)
		if time.Since(lastSave) > 2*time.Second {
			lastSave = time.Now()
			m.mu.Lock()
			cp := *live
			m.mu.Unlock()
			m.St.PutJob(context.Background(), cp)
		}
	}
	var err error
	var owner string
	var localTranscript bool
	if j.Kind == "video" || j.Kind == "slides" || j.Kind == "courseware" || j.Kind == "transcript" {
		err = m.St.DB.QueryRowContext(ctx, "SELECT desk_owner,local_transcript FROM jobs WHERE id=?", j.ID).Scan(&owner, &localTranscript)
		if err == nil && strings.HasPrefix(owner, "auto-") {
			ctx = dl.WithTransferBudget(ctx, 512<<20)
		}
	}
	if err == nil {
		switch j.Kind {
		case "video":
			err = m.runVideo(ctx, j, progress)
		case "slides":
			err = m.runSlides(ctx, j, progress)
		case "courseware":
			err = m.runCourseware(ctx, j, progress)
		case "transcript":
			if localTranscript {
				err = m.runDeskTranscript(ctx, j, progress)
			} else {
				err = m.runTranscript(ctx, j, progress)
			}
		case "parse":
			err = m.runParse(ctx, j, progress)
		}
	}
	m.mu.Lock()
	final := *live
	m.mu.Unlock()
	final.Speed, final.Conns, final.Stage = 0, 0, ""
	var note *jobNote
	if errors.As(err, &note) {
		err = nil
	}
	switch {
	case err == nil:
		final.State, final.Progress, final.Error = "done", 1, ""
		if note != nil {
			final.Error = note.Error()
		}
		m.clearRetry(j.ID)
	case errors.Is(err, dl.ErrReviewDownloadSize):
		final.State, final.Error = "paused", err.Error()
		m.clearRetry(j.ID)
	case ctx.Err() != nil:
		reason, _ := rc.reason.Load().(string)
		if reason == "" {
			reason = "queued" // daemon shutdown: resume next start
		}
		final.State = reason
	default:
		m.mu.Lock()
		r := m.retry[j.ID]
		at, again := nextRetry(err, r.n, time.Now())
		if again {
			m.retry[j.ID] = retryState{n: r.n + 1, at: at}
		} else {
			delete(m.retry, j.ID)
		}
		m.mu.Unlock()
		if again {
			final.State, final.Error, final.RetryAt = "queued", fmt.Sprintf("网络中断，将自动重试（第 %d/%d 次）：%v", r.n+1, len(retryDelays), err), at.Unix()
			slog.Info("job will retry", "id", j.ID, "at", at, "err", err)
		} else {
			final.State, final.Error = "failed", err.Error()
			slog.Warn("job failed", "id", j.ID, "err", err)
		}
	}
	m.St.PutJob(context.Background(), final)
	m.Bus.Publish("job", final)
	if final.State == "done" {
		m.Bus.Publish("lecture_changed", map[string]string{"lecture_id": j.LectureID, "course_id": j.CourseID})
	}
	m.mu.Lock()
	delete(m.running, j.ID)
	delete(m.live, j.ID)
	m.busy[j.Kind]--
	close(rc.done)
	m.mu.Unlock()
	m.poke()
}

type progressFn func(func(*store.Job))

func pickStream(ss []sources.Stream, pref string) (sources.Stream, error) {
	if len(ss) == 0 {
		return sources.Stream{}, errors.New("该节次没有可用的回放视频")
	}
	for _, s := range ss {
		if pref != "" && s.Label == pref {
			return s, nil
		}
	}
	return ss[0], nil
}

// streamRequest resolves the preferred stream of a lecture into a download.
func (m *Manager) streamRequest(ctx context.Context, j store.Job, dest string) (dl.Request, sources.Stream, *sources.Media, error) {
	p, err := m.Source(ctx, j.CourseID)
	if err != nil {
		return dl.Request{}, sources.Stream{}, nil, err
	}
	media, err := p.Media(ctx, j.CourseID, j.LectureID)
	if err != nil {
		return dl.Request{}, sources.Stream{}, nil, err
	}
	s, err := pickStream(media.Streams, m.cfg.Load().Stream)
	if err != nil {
		return dl.Request{}, sources.Stream{}, nil, err
	}
	return dl.Request{URL: s.URL, Header: s.Header(), Dest: dest, Refresh: func(ctx context.Context) (string, error) {
		a, err := p.RefreshStream(ctx, j.CourseID, j.LectureID, s.ID)
		return a.URL, err
	}}, s, media, nil
}

func (m *Manager) runVideo(ctx context.Context, j store.Job, p progressFn) error {
	if store.IsLocalCourse(j.CourseID) {
		if m.localVideo(ctx, j.LectureID) != "" {
			return nil
		}
		return fmt.Errorf("本地视频文件不存在，请重新导入")
	}
	req, s, media, err := m.streamRequest(ctx, j, "")
	if err != nil {
		return err
	}
	metadata := courses.LectureVideoMetadata{Stream: s.Label, DurationS: media.Duration, Thumb: s.Thumb}
	return m.Lib.DownloadVideo(ctx, j.LectureID, metadata, func(dest string, publish func(string) error) error {
		req.Dest, req.Publish = dest, publish
		return m.Eng.Fetch(ctx, req, func(pr dl.Progress) {
			p(func(j *store.Job) {
				j.DoneBytes, j.TotalBytes, j.Speed, j.Conns, j.Stage = pr.Done, pr.Total, pr.Speed, pr.Conns, "下载中"
				if pr.Total > 0 {
					j.Progress = float64(pr.Done) / float64(pr.Total)
				}
			})
		})
	})
}

func clockName(sec int64) string {
	return fmt.Sprintf("%02d-%02d-%02d", sec/3600, sec%3600/60, sec%60)
}

func extOf(u string) string {
	u = strings.SplitN(u, "?", 2)[0]
	e := strings.ToLower(filepath.Ext(u))
	switch e {
	case ".jpg", ".jpeg", ".png", ".webp":
		return e
	}
	return ".jpg"
}

func (m *Manager) runSlides(ctx context.Context, j store.Job, p progressFn) error {
	src, err := m.Source(ctx, j.CourseID)
	if err != nil {
		return err
	}
	snaps, err := src.Slides(ctx, j.CourseID, j.LectureID)
	if err != nil {
		return err
	}
	inputs := make([]courses.SlideDownload, len(snaps))
	for i, snap := range snaps {
		inputs[i] = courses.SlideDownload{
			Name: fmt.Sprintf("%04d_t%s%s", i+1, clockName(snap.TSec), extOf(snap.URL)),
			TSec: snap.TSec, IsKey: snap.Key, RemoteURL: snap.URL,
		}
	}
	return m.Lib.DownloadSlides(ctx, j.LectureID, inputs, func(targets []courses.SlideDownloadTarget) error {
		var mu sync.Mutex
		var done int
		var size int64
		report := func(n int64) {
			mu.Lock()
			defer mu.Unlock()
			done++
			size += n
			p(func(j *store.Job) {
				j.Progress, j.DoneBytes, j.Stage = float64(done)/float64(len(snaps)), size, fmt.Sprintf("%d/%d 张", done, len(snaps))
			})
		}
		var firstErr error
		var failure sync.Once
		sem := make(chan struct{}, m.cfg.Load().SlideParallel)
		var wg sync.WaitGroup
	fetch:
		for i, target := range targets {
			if target.CachedBytes > 0 {
				report(target.CachedBytes)
				continue
			}
			select {
			case sem <- struct{}{}:
			case <-ctx.Done():
				break fetch
			}
			wg.Add(1)
			go func() {
				defer wg.Done()
				defer func() { <-sem }()
				snap := snaps[i]
				n, err := m.Eng.FetchSmall(ctx, snap.URL, sources.Address{Headers: snap.Headers}.Header(), target.Destination)
				if err != nil {
					failure.Do(func() { firstErr = err })
					return
				}
				if n > 0 {
					report(n)
				}
			}()
		}
		wg.Wait()
		if err := ctx.Err(); err != nil {
			return err
		}
		if done == 0 {
			return firstErr
		}
		return nil
	})
}

func (m *Manager) runCourseware(ctx context.Context, j store.Job, p progressFn) error {
	src, err := m.Source(ctx, j.CourseID)
	if err != nil {
		return err
	}
	files, err := src.Courseware(ctx, j.CourseID, j.LectureID)
	if err != nil {
		return err
	}
	if len(files) == 0 {
		return errors.New("老师未上传课件")
	}
	for i, cw := range files {
		a, err := src.CoursewareAddress(ctx, j.CourseID, j.LectureID, cw)
		if err != nil {
			return err
		}
		name := canvas.Sanitize(cw.Name, fmt.Sprintf("课件%d%s", i+1, filepath.Ext(strings.SplitN(a.URL, "?", 2)[0])))
		err = m.Lib.DownloadCourseware(ctx, j.LectureID, name, cw.Name, func(dest string, publish func(string) error) error {
			return m.Eng.Fetch(ctx, dl.Request{URL: a.URL, Header: a.Header(), Dest: dest, Publish: publish}, func(pr dl.Progress) {
				p(func(j *store.Job) {
					j.DoneBytes, j.TotalBytes, j.Speed, j.Stage = pr.Done, pr.Total, pr.Speed, name
					if pr.Total > 0 {
						j.Progress = (float64(i) + float64(pr.Done)/float64(pr.Total)) / float64(len(files))
					}
				})
			})
		})
		if err != nil {
			return err
		}
	}
	return nil
}

// runParse converts the lecture's unparsed courseware with MinerU, one file
// at a time; a failing file does not stop the others.
func (m *Manager) runParse(ctx context.Context, j store.Job, p progressFn) error {
	if m.ParseCourseware == nil {
		return errors.New("课件解析不可用")
	}
	todo, err := m.Lib.CoursewareNeedingParse(ctx, j.LectureID)
	if err != nil {
		return err
	}
	if len(todo) == 0 {
		return errors.New("没有需要解析的课件，请先上传")
	}
	var failed []string
	for i, a := range todo {
		name := canvas.CoursewareInfo(a).Name
		changed, err := m.Lib.GenerateCourseware(ctx, a, mineru.MaxBytes, func(file, out string) (int, string, error) {
			return m.ParseCourseware(ctx, file, out, func(stage string, frac float64) {
				p(func(j *store.Job) {
					j.Stage = name + " · " + stage
					j.Progress = (float64(i) + min(frac, 1)) / float64(len(todo))
				})
			})
		})
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if err != nil {
			failed = append(failed, name+"："+err.Error())
		}
		if changed {
			m.Bus.Publish("lecture_changed", map[string]string{"lecture_id": j.LectureID, "course_id": j.CourseID})
		}
	}
	if len(failed) > 0 {
		return errors.New(strings.Join(failed, "；"))
	}
	return nil
}

// localVideo returns the library path of a downloaded video, if any.
func (m *Manager) localVideo(ctx context.Context, lectureID string) string {
	as, _ := m.St.Assets(ctx, lectureID)
	for _, a := range as {
		if a.Kind == "video" {
			if _, err := os.Stat(m.Lib.Abs(a.Path)); err == nil {
				return m.Lib.Abs(a.Path)
			}
		}
	}
	// A synced or re-indexed lecture can hold the standard file without an asset row.
	if lec, err := m.St.Lecture(ctx, lectureID); err == nil && lec.Dir != "" {
		standard := m.Lib.Abs(lec.Dir + "/" + courses.DownloadedVideoFilename)
		if fi, err := os.Stat(standard); err == nil && fi.Mode().IsRegular() {
			return standard
		}
	}
	return ""
}

// jobNote finishes a job as done while keeping a message for the user, for
// follow-up work that failed after the job's own result was saved.
type jobNote struct{ err error }

func (n *jobNote) Error() string { return n.err.Error() }
func (n *jobNote) Unwrap() error { return n.err }

// videoCleanupDelay spaces retries while the video worker finishes publishing
// its record or a removal of the same files settles.
var videoCleanupDelay = time.Second

const videoCleanupAttempts = 8

// removeVideoAfterTranscript applies the delete-after-transcript setting.
// A batch often finishes the video job a moment before its worker slot is
// released, so a busy answer is retried before it is reported.
func (m *Manager) removeVideoAfterTranscript(ctx context.Context, lectureID string, p progressFn) error {
	if !m.cfg.Load().DeleteVideoAfterTranscript || m.localVideo(ctx, lectureID) == "" {
		return nil
	}
	p(func(j *store.Job) { j.Stage = "删除视频" })
	var err error
	for attempt := 1; attempt <= videoCleanupAttempts; attempt++ {
		var freed int64
		freed, err = m.RemoveLectureAsset(ctx, lectureID, "video")
		if err == nil {
			slog.Info("video removed after transcript", "lecture", lectureID, "bytes", freed)
			return nil
		}
		if !errors.Is(err, ErrJobStillActive) && !errors.Is(err, errRemovalInProgress) && !errors.Is(err, canvas.ErrStudyConflict) {
			break
		}
		select {
		case <-ctx.Done():
			// The transcript is saved; stopping now must not queue it again.
			err = ctx.Err()
			attempt = videoCleanupAttempts
		case <-time.After(videoCleanupDelay):
		}
	}
	slog.Warn("video kept after transcript", "lecture", lectureID, "err", err)
	return &jobNote{fmt.Errorf("转写已完成，但视频未能删除，可在课程中手动删除：%w", err)}
}

func (m *Manager) runTranscript(ctx context.Context, j store.Job, p progressFn) error {
	if m.Lib.Media == nil && !asr.HasFFmpeg() {
		return errors.New("未找到 ffmpeg，无法提取音频；请打开首页「功能准备」或设置 → 诊断查看安装说明，安装后重新检查并重试任务")
	}
	if _, _, _, err := m.Lib.EnsureLecture(ctx, j.LectureID); err != nil {
		return err
	}
	// If the video is being downloaded anyway, wait for it instead of fetching twice.
	for {
		vj, err := m.St.Job(ctx, jobID(j.LectureID, "video"))
		if err != nil || (vj.State != "queued" && vj.State != "running") {
			break
		}
		p(func(j *store.Job) { j.Stage = "等待视频下载完成" })
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(2 * time.Second):
		}
	}
	cache := m.Lib.Abs(".cache")
	os.MkdirAll(cache, 0o755)
	src := m.localVideo(ctx, j.LectureID)
	tmpVideo := ""
	if src == "" {
		tmpVideo = filepath.Join(cache, j.LectureID+".mp4")
		req, _, _, err := m.streamRequest(ctx, j, tmpVideo)
		if err != nil {
			return err
		}
		err = m.Eng.Fetch(ctx, req, func(pr dl.Progress) {
			p(func(j *store.Job) {
				j.DoneBytes, j.TotalBytes, j.Speed, j.Conns, j.Stage = pr.Done, pr.Total, pr.Speed, pr.Conns, "获取音视频"
				if pr.Total > 0 {
					j.Progress = 0.5 * float64(pr.Done) / float64(pr.Total)
				}
			})
		})
		if err != nil {
			return err
		}
		src = tmpVideo
	}
	extension := ".mp3"
	if m.Lib.Media != nil {
		extension = ".wav"
	}
	audio := filepath.Join(cache, j.LectureID+extension)
	defer func() {
		if tmpVideo != "" {
			os.Remove(tmpVideo)
		}
		os.Remove(audio)
	}()
	p(func(j *store.Job) { j.Stage, j.Speed, j.Conns, j.Progress = "提取音频", 0, 0, 0.55 })
	var extractErr error
	if m.Lib.Media != nil {
		extractErr = m.Lib.Media.Audio(ctx, src, audio, 0, 0)
	} else {
		extractErr = asr.ExtractAudio(ctx, src, "", audio)
	}
	if err := extractErr; err != nil {
		return err
	}
	var utts []asr.Utterance
	var engine string
	var err error
	for attempt := 1; attempt <= 3; attempt++ {
		utts, engine, err = m.ASR.Transcribe(ctx, audio, func(stage string, frac float64) {
			p(func(j *store.Job) { j.Stage, j.Progress = stage, 0.6+0.35*min(frac, 1) })
		})
		if err == nil || ctx.Err() != nil {
			break
		}
		p(func(j *store.Job) { j.Stage = fmt.Sprintf("识别失败，第 %d 次重试", attempt) })
		select {
		case <-ctx.Done():
			return ctx.Err()
		case <-time.After(time.Duration(attempt*10) * time.Second):
		}
	}
	if err != nil {
		return err
	}
	segs := make([]store.Segment, 0, len(utts))
	for _, u := range utts {
		if t := strings.TrimSpace(u.Text); t != "" {
			segs = append(segs, store.Segment{Idx: len(segs), StartMs: u.StartMs, EndMs: u.EndMs, Text: t})
		}
	}
	if err := m.Lib.SaveTranscript(ctx, j.LectureID, segs, engine); err != nil {
		return err
	}
	return m.removeVideoAfterTranscript(ctx, j.LectureID, p)
}

// RecoverVideo uses the same stream selection, refresh and atomic publisher
// as the download queue, without scheduling a second transcript job.
func (m *Manager) RecoverVideo(ctx context.Context, course, lecture string, progress func(int64, int64)) error {
	return m.runVideo(ctx, store.Job{CourseID: course, LectureID: lecture, Kind: "video"}, func(update func(*store.Job)) {
		var j store.Job
		update(&j)
		progress(j.DoneBytes, j.TotalBytes)
	})
}
