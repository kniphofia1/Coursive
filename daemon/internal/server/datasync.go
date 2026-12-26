package server

import (
	"context"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"io"
	"io/fs"
	"log/slog"
	"maps"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/datasync"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// Data moving between devices (backups, WebDAV sync) and the storage
// overview with its cleanup.
// Contract: docs/specs/0014-data-sync-and-backup.md

func dataErr(err error) error {
	var he *datasync.HTTPError
	switch {
	case errors.Is(err, datasync.ErrBusy), errors.Is(err, datasync.ErrNotConfigured):
		return apiError{http.StatusConflict, err.Error()}
	case errors.Is(err, datasync.ErrNotBackup), errors.Is(err, os.ErrNotExist):
		return apiError{http.StatusBadRequest, orMsg(err, "备份已失效，请重新选择文件")}
	case errors.As(err, &he):
		if he.Status == http.StatusUnauthorized {
			return apiError{http.StatusUnauthorized, err.Error()}
		}
		return apiError{http.StatusBadGateway, err.Error()}
	}
	return err
}

func orMsg(err error, msg string) string {
	if errors.Is(err, os.ErrNotExist) {
		return msg
	}
	return err.Error()
}

// UserState and MergeUserState adapt the index's personal state for the
// datasync service.
func (s *Server) UserState(ctx context.Context) ([]byte, error) {
	st, err := s.St.ExportUserState(ctx)
	if err != nil {
		return nil, err
	}
	return json.Marshal(st)
}

func (s *Server) MergeUserState(ctx context.Context, b []byte) (bool, error) {
	var st store.UserState
	if err := json.Unmarshal(b, &st); err != nil {
		return false, nil // an unreadable state is skipped, not fatal
	}
	changed, err := s.St.MergeUserState(ctx, st)
	if changed && err == nil {
		s.homeStateChanged()
	}
	return changed, err
}

func (s *Server) homeStateChanged() {
	s.Bus.Publish("canvas_changed", map[string]string{"reason": "sync"})
	s.Bus.Publish("courses_changed", map[string]string{"reason": "sync"})
}

// DataArrived refreshes what reads files that came from another device.
func (s *Server) DataArrived(ctx context.Context, scope datasync.RefreshScope) datasync.RefreshScope {
	var failed datasync.RefreshScope
	var delta spaces.ChangeSet
	var before *spaces.Graph
	if scope.Library || scope.Canvases {
		var err error
		if changes := s.Data.IndexChanges(); len(changes) > 0 {
			before = s.Lib.Native.Snapshot()
			delta, err = s.Lib.Courses.ApplyIndexChanges(ctx, changes)
		} else if scope.Library {
			// A restore or a legacy pending receipt has no entity list.
			_, err = s.Lib.Courses.Reindex(ctx)
		} else {
			var r *os.Root
			if r, err = os.OpenRoot(s.Lib.Root); err == nil {
				err = s.Lib.Native.Refresh(r)
				r.Close()
				if err == nil {
					err = s.Lib.ReconcileSummaries(ctx, false, nil)
				}
			}
		}
		if err != nil {
			slog.Warn("refresh after sync", "err", err)
			failed.Library, failed.Canvases = scope.Library, scope.Canvases
		} else if scope.Library {
			for _, kind := range []string{"courses_changed", "lecture_changed", "notes_changed", "schedule_changed",
				"activity_changed", "quizzes_changed"} {
				s.Bus.Publish(kind, map[string]string{"reason": "sync"})
			}
		}
	}
	if (scope.Canvases || scope.Library) && !failed.Library && !failed.Canvases {
		if before == nil {
			s.canvasChanged("")
		} else {
			after := s.Lib.Native.Snapshot()
			for _, g := range []*spaces.Graph{before, after} {
				for _, conv := range g.Conversations {
					if delta.Conversations[conv.ID] {
						delta.Spaces[conv.SpaceID] = true
						if conv.CanvasID != "" {
							delta.Canvases[conv.CanvasID] = true
						}
					}
				}
				for id := range delta.Canvases {
					if b, ok := g.Canvases[id]; ok {
						delta.Spaces[b.SpaceID] = true
					}
				}
				for id := range delta.Materials {
					if m, ok := g.Materials[id]; ok {
						delta.Spaces[m.SpaceID] = true
					}
				}
			}
			event := map[string]any{"reason": "sync", "spaceIds": slices.Sorted(maps.Keys(delta.Spaces)), "canvasIds": slices.Sorted(maps.Keys(delta.Canvases))}
			s.Bus.Publish("canvas_changed", event)
			s.Bus.Publish("notes_changed", event)
		}
	}
	if scope.Assistant {
		s.Bus.Publish("profile_changed", nil)
	}
	if scope.Assistant && s.Agent != nil {
		s.Agent.Restart("")
	}
	return failed
}

func (s *Server) dataExport(w http.ResponseWriter, r *http.Request) {
	media := r.URL.Query().Get("media") == "1"
	name := fmt.Sprintf("Coursive-备份-%s.zip", time.Now().Format("20060102-1504"))
	w.Header().Set("Content-Type", "application/zip")
	w.Header().Set("Content-Disposition", "attachment; filename*=UTF-8''"+url.PathEscape(name))
	if err := s.Data.Export(r.Context(), w, media); err != nil {
		slog.Warn("export backup", "err", err) // headers are gone; the client sees a broken zip
	}
}

func (s *Server) dataImport(_ http.ResponseWriter, r *http.Request) (any, error) {
	pv, err := s.Data.Receive(r.Context(), r.Body)
	if err != nil {
		return nil, dataErr(err)
	}
	return pv, nil
}

func (s *Server) dataRestore(_ http.ResponseWriter, r *http.Request) (any, error) {
	var in struct {
		Mode string `json:"mode"`
	}
	if err := decode(r, &in); err != nil {
		return nil, err
	}
	res, err := s.Data.Restore(r.Context(), r.PathValue("id"), in.Mode)
	if err != nil {
		return nil, dataErr(err)
	}
	return res, nil
}

func (s *Server) syncConfigure(_ http.ResponseWriter, r *http.Request) (any, error) {
	var in datasync.Settings
	if err := decode(r, &in); err != nil {
		return nil, err
	}
	if in.Cancel != 0 {
		return s.Data.CancelSwitch(in.Cancel), nil
	}
	var st datasync.Status
	var err error
	if in.Switch {
		st, err = s.Data.BeginSwitch(s.Ctx, in)
	} else {
		st, err = s.Data.Configure(r.Context(), in)
	}
	if err != nil {
		return nil, dataErr(err)
	}
	return st, nil
}

// hostOnly limits a route to the supervised assistant host. Session scopes
// and scheduled tasks' write grants bound what the assistant may change, so
// the processes its tools start, which can hold the API token, must not
// rewrite them.
func (s *Server) hostOnly(f func(http.ResponseWriter, *http.Request) (any, error)) func(http.ResponseWriter, *http.Request) (any, error) {
	return func(w http.ResponseWriter, r *http.Request) (any, error) {
		if s.HostKey == "" || subtle.ConstantTimeCompare([]byte(s.HostKey), []byte(r.Header.Get(HostKeyHeader))) != 1 {
			return nil, apiError{http.StatusForbidden, "只有助手进程可以修改"}
		}
		return f(w, r)
	}
}

// HostKeyHeader carries Server.HostKey.
const HostKeyHeader = "X-Coursive-Host-Key"

// Both metadata routes address entries in the same sessions-meta.json.
func validSessionID(id string) bool {
	return id != "" && len(id) <= 256 && !strings.ContainsAny(id, "/\\\x00\r\n")
}

func (s *Server) editAgentSession(_ http.ResponseWriter, r *http.Request) (any, error) {
	id := r.PathValue("session")
	if id == "" || len(id) > 1024 || strings.ContainsAny(id, "\x00\r\n") {
		return nil, badRequest("会话标识无效")
	}
	var kind *datasync.SessionKind
	if r.Method == http.MethodPut {
		// A new grant can precede its first message. Retain the grant ID
		// contract, while allowing an existing imported conversation to be
		// reclassified by its opaque ID. Deletion only forgets a map key.
		if !validSessionID(id) && (s.Lib == nil || s.Lib.Native == nil || !s.Lib.Native.Snapshot().HasAssistant(id)) {
			return nil, badRequest("会话标识无效")
		}
		kind = &datasync.SessionKind{}
		if err := decode(r, kind); err != nil {
			return nil, err
		}
		switch kind.Kind {
		case "bot", "course", "chat", "task":
		default:
			return nil, badRequest("未知会话类型")
		}
	} else if r.URL.Query().Has("log") {
		return nil, apiError{409, "请使用会话标识和版本删除会话"}
	}
	if err := s.Data.EditSessionKind(r.Context(), id, kind); err != nil {
		if errors.Is(err, datasync.ErrSessionOwner) {
			return nil, apiError{http.StatusConflict, err.Error()}
		}
		return nil, dataErr(err)
	}
	return ok(), nil
}

func (s *Server) publishAgentTaskIndex(w http.ResponseWriter, r *http.Request) (any, error) {
	var expected string
	match, missing := r.Header.Get("If-Match"), r.Header.Get("If-None-Match")
	switch {
	case match == "" && missing == "*":
	case len(match) == 66 && match[0] == '"' && match[65] == '"' && missing == "":
		expected = match[1:65]
		if _, err := hex.DecodeString(expected); err != nil {
			return nil, badRequest("任务清单版本无效")
		}
	default:
		return nil, badRequest("缺少或提供了多项任务清单版本")
	}
	data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, datasync.TaskIndexLimit))
	if err != nil {
		var size *http.MaxBytesError
		if errors.As(err, &size) {
			return nil, apiError{http.StatusRequestEntityTooLarge, "定时任务清单超过 32 MiB"}
		}
		return nil, badRequest("无法读取定时任务清单")
	}
	if err := s.Data.PublishTaskIndex(r.Context(), expected, data); err != nil {
		switch {
		case errors.Is(err, datasync.ErrTaskIndexChanged):
			return nil, apiError{http.StatusConflict, err.Error()}
		case errors.Is(err, datasync.ErrTaskIndexInvalid):
			return nil, badRequest(err.Error())
		default:
			return nil, dataErr(err)
		}
	}
	return ok(), nil
}

func (s *Server) syncRun(action string) (any, error) {
	st := s.Data.Status()
	run := s.Data.Sync
	if action != "run" {
		if !st.Configured || !st.Auto {
			return st, nil
		}
		run = s.Data.Resume
		if action == "flush" {
			return s.flushSync(st)
		}
	}
	switch {
	case !st.Configured:
		return nil, dataErr(datasync.ErrNotConfigured)
	case st.Running:
		return st, nil
	}
	s.spawn(func() {
		ctx, cancel := context.WithTimeout(s.Ctx, 2*time.Hour)
		defer cancel()
		if _, err := run(ctx); err != nil && !errors.Is(err, datasync.ErrBusy) {
			slog.Warn("sync", "err", err)
		}
	})
	st.Running = true
	return st, nil
}

func (s *Server) flushSync(st datasync.Status) (any, error) {
	// Persist the intent before acknowledging a lifecycle transition.
	if err := s.Data.MarkPending(); err != nil {
		return nil, dataErr(err)
	}
	s.spawn(func() {
		ctx, cancel := context.WithTimeout(s.Ctx, 2*time.Hour)
		defer cancel()
		if _, err := s.Data.Flush(ctx); err != nil && !errors.Is(err, datasync.ErrBusy) && !errors.Is(err, context.Canceled) {
			// MarkPending retained the intent. Do not log a remote URL or credential.
			slog.Warn("could not flush pending library sync")
		}
	})
	return st, nil
}

// ---- storage ----

type storageCategory struct {
	Key   string `json:"key"`
	Label string `json:"label"`
	Bytes int64  `json:"bytes"`
	Files int    `json:"files"`
}

type storageReport struct {
	Library    string            `json:"library"`
	Categories []storageCategory `json:"categories"`
	Total      int64             `json:"total"`
	// Cleanable is what POST /api/storage/clean may free.
	Cleanable map[string]int64 `json:"cleanable"`
	Models    int64            `json:"models"`
	Assistant int64            `json:"assistant"`
	Runtime   int64            `json:"runtime"`
}

func dirSize(root string) int64 {
	var n int64
	filepath.WalkDir(root, func(_ string, d fs.DirEntry, err error) error {
		if err == nil && d.Type().IsRegular() {
			if fi, err := d.Info(); err == nil {
				n += fi.Size()
			}
		}
		return nil
	})
	return n
}

// cacheEntries lists the transcription scratch files no job still needs.
func (s *Server) cacheEntries(ctx context.Context) (all, stale []string, err error) {
	active, err := s.St.Jobs(ctx, "queued", "running", "paused")
	if err != nil {
		return nil, nil, err
	}
	busy := map[string]bool{}
	transcribing := false
	for _, j := range active {
		busy[j.LectureID] = true
		if j.Kind == "transcript" && j.State == "running" {
			transcribing = true
		}
	}
	dir := s.Lib.Boards.Abs(".cache")
	ents, _ := os.ReadDir(dir)
	for _, e := range ents {
		p := filepath.Join(dir, e.Name())
		all = append(all, p)
		if strings.HasPrefix(e.Name(), "chunks-") {
			// Audio chunks of a transcription in progress; not named after it.
			if fi, err := e.Info(); err == nil && (!transcribing || time.Since(fi.ModTime()) > 6*time.Hour) {
				stale = append(stale, p)
			}
			continue
		}
		id, _, _ := strings.Cut(e.Name(), ".")
		if !busy[id] {
			stale = append(stale, p)
		}
	}
	return all, stale, nil
}

func (s *Server) storage(_ http.ResponseWriter, r *http.Request) (any, error) {
	rep := storageReport{Library: s.Lib.Root, Cleanable: map[string]int64{}}
	cats := map[string]*storageCategory{}
	order := []storageCategory{
		{Key: "video", Label: "视频与录音"}, {Key: "slides", Label: "PPT 截图"}, {Key: "courseware", Label: "课件"},
		{Key: "text", Label: "转写稿、笔记与题目"}, {Key: "index", Label: "索引"}, {Key: "cache", Label: "转写缓存与未完成下载"},
		{Key: "sync", Label: "同步冲突与回收站"}, {Key: "other", Label: "其他"},
	}
	for i := range order {
		cats[order[i].Key] = &order[i]
	}
	root := filepath.Clean(s.Lib.Root)
	filepath.WalkDir(root, func(p string, d fs.DirEntry, err error) error {
		if err != nil || !d.Type().IsRegular() {
			return nil
		}
		fi, err := d.Info()
		if err != nil {
			return nil
		}
		rel := filepath.ToSlash(strings.TrimPrefix(p, root+string(filepath.Separator)))
		key := "other"
		switch {
		case strings.HasPrefix(rel, ".cache/"):
			key = "cache"
		case strings.HasPrefix(rel, datasync.ConflictDir+"/"), strings.HasPrefix(rel, datasync.TrashDir+"/"):
			key = "sync"
		case strings.HasPrefix(rel, "library.db"):
			key = "index"
		case strings.HasSuffix(rel, ".part"), strings.HasSuffix(rel, ".part.json"):
			key = "cache"
		case datasync.IsMedia(rel):
			key = "video"
		case strings.Contains(rel, "/slides/"):
			key = "slides"
		case strings.Contains(rel, "/courseware/"):
			key = "courseware"
		case strings.HasSuffix(rel, ".md"), strings.HasSuffix(rel, ".srt"), strings.HasSuffix(rel, ".txt"), strings.HasSuffix(rel, ".json"):
			key = "text"
		}
		c := cats[key]
		c.Bytes += fi.Size()
		c.Files++
		rep.Total += fi.Size()
		return nil
	})
	rep.Categories = order
	_, stale, err := s.cacheEntries(r.Context())
	if err != nil {
		return nil, err
	}
	for _, p := range stale {
		rep.Cleanable["cache"] += dirSize(p)
	}
	rep.Cleanable["sync"] = cats["sync"].Bytes
	if wal, err := os.Stat(s.Lib.Boards.Abs("library.db-wal")); err == nil {
		rep.Cleanable["index"] = wal.Size() // at least; VACUUM may free more
	}
	if s.Local != nil {
		rep.Models = s.Local.Status().Location.Used
	}
	if s.Data != nil {
		rep.Assistant = dirSize(filepath.Join(s.Data.Roots.Data, "agent"))
	}
	if s.Runtime != nil {
		rep.Runtime = dirSize(s.Runtime.Dir)
	}
	return rep, nil
}

func (s *Server) storageClean(_ http.ResponseWriter, r *http.Request) (any, error) {
	var in struct {
		Cache   bool `json:"cache"`
		Sync    bool `json:"sync"`
		Compact bool `json:"compact"`
	}
	if err := decode(r, &in); err != nil {
		return nil, err
	}
	var freed int64
	if in.Cache {
		_, stale, err := s.cacheEntries(r.Context())
		if err != nil {
			return nil, err
		}
		for _, p := range stale {
			n := dirSize(p)
			if os.RemoveAll(p) == nil {
				freed += n
			}
		}
	}
	if in.Sync {
		for _, d := range []string{datasync.ConflictDir, datasync.TrashDir} {
			p := s.Lib.Boards.Abs(d)
			n := dirSize(p)
			if os.RemoveAll(p) == nil {
				freed += n
			}
		}
	}
	if in.Compact {
		size := func() int64 {
			var n int64
			for _, f := range []string{"library.db", "library.db-wal"} {
				if fi, err := os.Stat(s.Lib.Boards.Abs(f)); err == nil {
					n += fi.Size()
				}
			}
			return n
		}
		before := size()
		if err := s.St.Compact(r.Context()); err != nil {
			return nil, err
		}
		if d := before - size(); d > 0 {
			freed += d
		}
	}
	return map[string]int64{"freed": freed}, nil
}
