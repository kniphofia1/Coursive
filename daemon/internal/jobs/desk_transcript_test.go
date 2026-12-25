package jobs

import (
	"context"
	"errors"
	"github.com/walkerkiller/coursive/daemon/internal/asr"
	"github.com/walkerkiller/coursive/daemon/internal/dl"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestDeskStreamAndTranscription(t *testing.T) {
	if !asr.HasFFmpeg() {
		t.Skip("ffmpeg required for synthetic audio integration")
	}
	data, e := exec.CommandContext(t.Context(), "ffmpeg", "-v", "error", "-f", "lavfi", "-i", "sine=frequency=440:duration=1", "-f", "lavfi", "-i", "color=size=80x64:duration=1", "-c:v", "mpeg2video", "-c:a", "mp2", "-f", "mpegts", "pipe:1").Output()
	if e != nil {
		t.Fatal(e)
	}
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("X-Source") != "fixture" {
			http.Error(w, "no", 403)
			return
		}
		w.Write(data)
	}))
	defer server.Close()
	req := dl.Request{URL: server.URL, Header: http.Header{"X-Source": {"fixture"}}}
	engine := dl.New(nil, dl.Options{})
	progress := func(f func(*store.Job)) { f(&store.Job{}) }
	path := filepath.Join(t.TempDir(), "audio.mp3")
	if err := extractAudioStream(t.Context(), engine, req, path, progress); err != nil {
		t.Fatal(err)
	}
	if info, err := os.Stat(path); err != nil || info.Size() == 0 {
		t.Fatal(err)
	}
	if e := extractAudioStream(dl.WithTransferBudget(t.Context(), 128), engine, req, path+".mp3", progress); !errors.Is(e, dl.ErrReviewDownloadSize) {
		t.Fatal("budget", e)
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if err := extractAudioStream(ctx, engine, req, path+".cancelled", progress); !errors.Is(err, context.Canceled) {
		t.Fatal("cancellation", err)
	}
	f := newCleanupFixture(t, true, true)
	src := f.manager.Lib.Abs(f.video)
	if err := os.WriteFile(src, data, 0600); err != nil {
		t.Fatal(err)
	}
	var tmp string
	var failure error
	recognize := func(ctx context.Context, audio string, progress asr.Stage) ([]asr.Utterance, string, error) {
		tmp = filepath.Dir(audio)
		if files, e := os.ReadDir(tmp); e != nil || len(files) != 1 || files[0].Name() != "audio.mp3" {
			t.Fatal("media retained", files, e)
		}
		return []asr.Utterance{{StartMs: 0, EndMs: 900, Text: "fixture"}}, "fixture", failure
	}
	for _, want := range []bool{false, true, false} {
		failure = nil
		if tmp == "" {
			failure = context.Canceled
		}
		e := f.manager.transcribeOnly(t.Context(), store.Job{LectureID: "lecture"}, progress, recognize)
		if (e == nil) != want {
			t.Fatal("publish", e)
		}
		if _, e := os.Stat(tmp); !errors.Is(e, os.ErrNotExist) || !f.videoExists(t) {
			t.Fatal("unsafe cleanup", e)
		}
	}
	for _, name := range []string{"transcript.md", "transcript.srt"} {
		b, e := os.ReadFile(filepath.Join(filepath.Dir(src), name))
		if e != nil || !strings.Contains(string(b), "fixture") {
			t.Fatal(name, e)
		}
	}
}

func TestDeskTranscriptResumeMode(t *testing.T) {
	ctx := t.Context()
	f := newCleanupFixture(t, true, true)
	m := f.manager
	jobs, err := m.EnqueueDeskDownload(ctx, "fixture", "lecture", []string{"transcript"}, false)
	if err != nil || len(jobs) != 1 {
		t.Fatal(jobs, err)
	}
	id := jobs[0].ID
	if err = m.Pause(ctx, id); err != nil {
		t.Fatal(err)
	}
	if err = m.Resume(ctx, id); err != nil {
		t.Fatal(err)
	}
	if removed, e := m.UndoDeskDownload(ctx, "fixture", id); e != nil || removed {
		t.Fatal("lost ownership after manual resume", e)
	}
	if err = m.RevokeDeskDownloads(ctx); err != nil {
		t.Fatal(err)
	}
	j, e := m.St.Job(ctx, id)
	if e != nil || j.State != "queued" {
		t.Fatal(j, e)
	}
	// The local-only runner must fail before touching media when no local
	// recognition service is configured. The ordinary runner tries ffmpeg.
	rc := &runCtl{cancel: func() {}, done: make(chan struct{})}
	m.running[id], m.live[id], m.busy[j.Kind] = rc, &j, 1
	m.run(ctx, rc, j)
	final, e := m.St.Job(ctx, id)
	if e != nil || final.State != "failed" || final.Error != "请先配置本地语音识别" || !f.videoExists(t) {
		t.Fatalf("lost local-only policy on manual resume: %s %s, %v", final.State, final.Error, e)
	}
}

func TestDeskTranscriptionCannotAdoptRegularJob(t *testing.T) {
	ctx := t.Context()
	m := newCleanupFixture(t, false, true).manager
	j := store.Job{ID: jobID("lecture", "transcript"), LectureID: "lecture", CourseID: "course", Kind: "transcript", State: "queued"}
	if e := m.St.PutJob(ctx, j); e != nil {
		t.Fatal(e)
	}
	if rows, e := m.EnqueueDeskDownload(ctx, "fixture", "lecture", []string{"transcript"}, true); e == nil || len(rows) > 0 {
		t.Fatal("claimed the ordinary task", rows, e)
	}
	if e := m.RevokeDeskDownloads(ctx); e != nil {
		t.Fatal(e)
	}
	if got, e := m.St.Job(ctx, j.ID); e != nil || got.State != j.State {
		t.Fatal(got, e)
	}
}
