package server

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/lms"
	"github.com/walkerkiller/coursive/daemon/internal/sources"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// Source plugins: installing them from a folder, enabling them, and signing
// each source in. Courses and lectures from a source are synced into the
// index with the source's id.
// Contract: docs/specs/0024-source-provider-plugins.md

func (s *Server) sourceRoutes(h func(string, func(http.ResponseWriter, *http.Request) (any, error))) {
	h("GET /api/sources", func(http.ResponseWriter, *http.Request) (any, error) {
		return map[string]any{"plugins": s.Sources.Plugins(), "platform": sources.Platform()}, nil
	})
	h("POST /api/sources/preview", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		from, err := pluginFolder(r)
		if err != nil {
			return nil, err
		}
		return s.Sources.Preview(from)
	})
	h("POST /api/sources/install", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		from, err := pluginFolder(r)
		if err != nil {
			return nil, err
		}
		in, err := s.Sources.Install(from)
		return s.started(r.Context(), in, err)
	})
	h("GET /api/sources/market", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		ls, notice, err := s.Market.List(r.Context())
		if err != nil {
			return nil, err
		}
		return map[string]any{"plugins": ls, "notice": notice, "configured": s.Market.Configured(), "platform": sources.Platform()}, nil
	})
	// Download routes: the GitHub mirrors the market fetches through, and
	// their last speed test.
	h("GET /api/sources/market/mirrors", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		return s.Market.Mirrors(r.Context()), nil
	})
	h("POST /api/sources/market/mirrors/test", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		s.Market.SpeedTest(r.Context())
		s.Market.Forget()
		return s.Market.Mirrors(r.Context()), nil
	})
	h("PUT /api/sources/market/mirrors", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		var in sources.MirrorConfig
		if err := decode(r, &in); err != nil {
			return nil, err
		}
		if in.Mode == "" {
			in.Mode = sources.MirrorAuto
		}
		for i := range in.Custom {
			in.Custom[i].Custom = false
		}
		if err := s.Market.CheckMirrorConfig(in); err != nil {
			return nil, err
		}
		raw, _ := json.Marshal(in)
		if err := s.St.PutSettings(r.Context(), map[string]json.RawMessage{sources.MirrorSetting: raw}); err != nil {
			return nil, err
		}
		s.Market.Forget()
		s.Bus.Publish("settings_changed", map[string]json.RawMessage{sources.MirrorSetting: raw})
		return s.Market.Mirrors(r.Context()), nil
	})
	// Plugins of the index the assistant host runs: it lists them here and
	// installs one from the package the daemon downloads and verifies.
	h("GET /api/plugins/index", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		ls, notice, err := s.Market.HostPlugins(r.Context())
		if err != nil {
			return nil, err
		}
		return map[string]any{"plugins": ls, "notice": notice, "configured": s.Market.Configured()}, nil
	})
	h("POST /api/plugins/index/{plugin}/stage", s.hostOnly(func(_ http.ResponseWriter, r *http.Request) (any, error) {
		var in struct {
			Version string `json:"version"`
		}
		if err := decode(r, &in); err != nil {
			return nil, err
		}
		ctx, cancel := context.WithTimeout(r.Context(), 5*time.Minute)
		defer cancel()
		return s.Market.StageHost(ctx, r.PathValue("plugin"), in.Version)
	}))
	h("DELETE /api/plugins/index/staged/{token}", s.hostOnly(func(_ http.ResponseWriter, r *http.Request) (any, error) {
		s.Market.DropHost(r.PathValue("token"))
		return ok(), nil
	}))
	h("POST /api/sources/market/{plugin}/stage", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		ctx, cancel := context.WithTimeout(r.Context(), 5*time.Minute)
		defer cancel()
		return s.Market.Stage(ctx, r.PathValue("plugin"))
	})
	h("POST /api/sources/market/install", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		var in struct {
			Token string `json:"token"`
		}
		if err := decode(r, &in); err != nil {
			return nil, err
		}
		p, err := s.Market.Install(in.Token)
		return s.started(r.Context(), p, err)
	})
	h("PUT /api/sources/{plugin}", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		var in struct {
			Enabled bool `json:"enabled"`
		}
		if err := decode(r, &in); err != nil {
			return nil, err
		}
		return s.Sources.SetEnabled(r.PathValue("plugin"), in.Enabled)
	})
	h("DELETE /api/sources/{plugin}", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		id := r.PathValue("plugin")
		var forget []string
		for _, p := range s.Sources.Plugins() {
			if p.ID == id {
				for _, src := range p.Sources {
					forget = append(forget, src.ID)
				}
			}
		}
		if err := s.Sources.Uninstall(id); err != nil {
			return nil, err
		}
		// The registry must drop these providers before the LMS invalidates
		// refreshes that captured the old provider list.
		var cleanup error
		for _, src := range forget {
			cleanup = errors.Join(cleanup, s.LMS.Forget(src))
		}
		s.relayed.reset()
		if cleanup != nil {
			return nil, fmt.Errorf("插件已卸载，清理缓存失败：%w", cleanup)
		}
		return ok(), nil
	})
	h("POST /api/sources/{plugin}/{source}/sign-in", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		var in struct {
			Fields map[string]string `json:"fields"`
		}
		if err := decode(r, &in); err != nil {
			return nil, err
		}
		// Some platforms sign in through several services in turn.
		ctx, cancel := context.WithTimeout(r.Context(), 120*time.Second)
		defer cancel()
		a, err := s.Sources.SignIn(ctx, sourceID(r), in.Fields)
		return s.signedIn(a, err)
	})
	h("POST /api/sources/{plugin}/{source}/answer", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		var in struct {
			Challenge string `json:"challenge"`
			Answer    string `json:"answer"`
		}
		if err := decode(r, &in); err != nil {
			return nil, err
		}
		ctx, cancel := context.WithTimeout(r.Context(), 120*time.Second)
		defer cancel()
		a, err := s.Sources.Answer(ctx, sourceID(r), in.Challenge, strings.TrimSpace(in.Answer))
		return s.signedIn(a, err)
	})
	h("POST /api/sources/{plugin}/{source}/restart", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		p, err := s.Sources.Provider(sourceID(r))
		if err != nil {
			return nil, err
		}
		p.Restart()
		var a sources.Auth
		if err := p.Call(r.Context(), "auth.status", struct{}{}, &a); err != nil {
			return nil, err
		}
		return p.Snapshot(), nil
	})
	h("POST /api/sources/{plugin}/{source}/sign-out", func(_ http.ResponseWriter, r *http.Request) (any, error) {
		s.relayed.reset()
		return s.Sources.SignOut(r.Context(), sourceID(r))
	})
}

// started asks a newly installed plugin's sources for their sign-in state,
// which starts them, so the reply already carries their sign-in fields.
func (s *Server) started(ctx context.Context, in sources.PluginInfo, err error) (any, error) {
	if err != nil {
		return nil, err
	}
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	s.Sources.RefreshPlugin(ctx, in.ID)
	for _, p := range s.Sources.Plugins() {
		if p.ID == in.ID {
			return p, nil
		}
	}
	return in, nil
}

func sourceID(r *http.Request) string { return r.PathValue("plugin") + "/" + r.PathValue("source") }

// pluginFolder reads the folder a plugin is installed from.
func pluginFolder(r *http.Request) (string, error) {
	var in struct {
		Path string `json:"path"`
	}
	if err := decode(r, &in); err != nil {
		return "", err
	}
	if strings.TrimSpace(in.Path) == "" {
		return "", badRequest("path 必填")
	}
	return in.Path, nil
}

func (s *Server) signedIn(a sources.Auth, err error) (any, error) {
	if err != nil {
		return nil, err
	}
	if a.State == sources.SignedIn {
		s.spawn(func() {
			s.syncCourses(s.Ctx)
			s.lmsSync(s.Ctx)
		})
	}
	return a, nil
}

// source returns the provider that owns a course.
func (s *Server) source(ctx context.Context, courseID string) (*sources.Provider, error) {
	if store.IsLocalCourse(courseID) {
		return nil, badRequest("本地课程没有来源")
	}
	return s.router().For(ctx, courseID)
}

func (s *Server) router() sources.Router {
	return sources.Router{Registry: s.Sources, SourceOf: func(ctx context.Context, course string) (string, error) {
		c, err := s.St.Course(ctx, course)
		if errors.Is(err, sql.ErrNoRows) {
			return "", nil
		}
		return c.Source, err
	}}
}

// refreshable reports whether a course's source can still refresh it.
func (s *Server) refreshable(c store.Course) bool {
	if store.IsLocalCourse(c.ID) {
		return false
	}
	_, err := s.Sources.ForCourse(c.Source)
	return err == nil
}

// syncCourses stores the courses of every signed-in source.
func (s *Server) syncCourses(ctx context.Context) error {
	return s.refreshCourses(ctx, false)
}

// Only one refresh may write source snapshots. Manual requests wait with
// cancellation. A background request can skip a refresh another call started.
func (s *Server) refreshCourses(ctx context.Context, background bool) error {
	for {
		if err := ctx.Err(); err != nil {
			return err
		}
		s.syncMu.Lock()
		done := s.courseDone
		if background && (done != nil || time.Since(s.lastCourse) <= 10*time.Minute) {
			s.syncMu.Unlock()
			return nil
		}
		if done == nil {
			s.courseDone = make(chan struct{})
			s.syncMu.Unlock()
			break
		}
		s.syncMu.Unlock()
		select {
		case <-done:
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	count := -1
	defer func() {
		s.syncMu.Lock()
		if count >= 0 {
			s.lastCourse = time.Now()
		}
		close(s.courseDone)
		s.courseDone = nil
		s.syncMu.Unlock()
		if count >= 0 {
			s.Bus.Publish("courses_changed", map[string]int{"count": count})
		}
	}()
	var err error
	count, err = s.fetchCourses(ctx)
	return err
}

// A negative count suppresses publication when a refresh was interrupted.
func (s *Server) fetchCourses(ctx context.Context) (int, error) {
	var errs []error
	n := 0
	for _, p := range s.Sources.SignedIn() {
		cs, err := p.Courses(ctx)
		if err != nil {
			errs = append(errs, fmt.Errorf("%s：%w", p.Title, err))
			continue
		}
		for _, c := range cs {
			teachers, _ := json.Marshal(c.Teachers)
			if c.Teachers == nil {
				teachers = []byte("[]")
			}
			if err := s.St.UpsertCourse(ctx, store.Course{ID: c.ID, Source: p.ID, URL: c.URL, Title: c.Title, Teacher: c.Teacher,
				Teachers: teachers, College: c.College, Term: c.Term, Thumb: c.Thumb, StartAt: c.StartAt, EndAt: c.EndAt,
				LectureTotal: c.LectureTotal, Progress: c.Progress, LastSubID: c.LastLectureID, LastLearnAt: c.LastLearnAt}); err != nil {
				return -1, err
			}
		}
		n += len(cs)
	}
	if err := ctx.Err(); err != nil {
		return -1, err
	}
	return n, errors.Join(errs...)
}

// syncLectures stores a course's lectures from its source.
func (s *Server) syncLectures(ctx context.Context, courseID string) error {
	if store.IsLocalCourse(courseID) {
		return nil
	}
	p, err := s.source(ctx, courseID)
	if err != nil {
		return err
	}
	ls, err := p.Lectures(ctx, courseID)
	if err != nil {
		return err
	}
	out := make([]store.Lecture, 0, len(ls))
	for _, l := range ls {
		out = append(out, store.Lecture{ID: l.ID, CourseID: courseID, Title: l.Title, Date: l.Date, BeginAt: l.BeginAt,
			EndAt: l.EndAt, Lecturer: l.Lecturer, Room: l.Room, HasPlayback: l.HasPlayback, URL: l.URL})
	}
	return s.St.UpsertLectures(ctx, out)
}

// sourceState summarises the sources for health and the event stream's hello.
func (s *Server) sourceState() map[string]any {
	installed, signed := 0, 0
	for _, p := range s.Sources.Providers() {
		installed++
		if p.SignedIn() {
			signed++
		}
	}
	return map[string]any{"installed": installed, "signed_in": signed}
}

// Source returns the provider that owns a course, for the job manager.
func (s *Server) Source(ctx context.Context, courseID string) (*sources.Provider, error) {
	return s.source(ctx, courseID)
}

// LMSSources lists the signed-in learning platforms, for the lms service.
func (s *Server) LMSSources() []lms.Source { return s.lmsSources() }
