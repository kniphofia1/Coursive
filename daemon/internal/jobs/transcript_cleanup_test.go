package jobs

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/events"
	"github.com/walkerkiller/coursive/daemon/internal/library"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

type cleanupFixture struct {
	manager *Manager
	video   string // library-relative path of the lecture's standard video
}

func newCleanupFixture(t *testing.T, deleteVideo, registerAsset bool) cleanupFixture {
	t.Helper()
	ctx := t.Context()
	root := t.TempDir()
	st, err := store.Open(filepath.Join(root, "library.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	if err := st.UpsertCourse(ctx, store.Course{ID: "course", Title: "课"}); err != nil {
		t.Fatal(err)
	}
	if err := st.UpsertLectures(ctx, []store.Lecture{{ID: "lecture", CourseID: "course", Title: "节次"}}); err != nil {
		t.Fatal(err)
	}
	lib, err := library.Open(root, st)
	if err != nil {
		t.Fatal(err)
	}
	_, _, dir, err := lib.EnsureLecture(ctx, "lecture")
	if err != nil {
		t.Fatal(err)
	}
	video := dir + "/" + courses.DownloadedVideoFilename
	if err := os.WriteFile(lib.Abs(video), []byte("recording"), 0o600); err != nil {
		t.Fatal(err)
	}
	if registerAsset {
		if err := st.PutAsset(ctx, store.Asset{LectureID: "lecture", Kind: "video", Path: video, Bytes: 9}); err != nil {
			t.Fatal(err)
		}
	}
	manager := New(st, lib, nil, nil, nil, events.New())
	manager.SetConfig(Config{VideoParallel: 2, SlideParallel: 8, DeleteVideoAfterTranscript: deleteVideo})
	return cleanupFixture{manager: manager, video: video}
}

func (f cleanupFixture) videoExists(t *testing.T) bool {
	t.Helper()
	_, err := os.Stat(f.manager.Lib.Abs(f.video))
	if err != nil && !os.IsNotExist(err) {
		t.Fatal(err)
	}
	return err == nil
}

func (f cleanupFixture) videoAssets(t *testing.T) int {
	t.Helper()
	assets, err := f.manager.St.Assets(t.Context(), "lecture")
	if err != nil {
		t.Fatal(err)
	}
	n := 0
	for _, a := range assets {
		if a.Kind == "video" {
			n++
		}
	}
	return n
}

func noProgress(func(*store.Job)) {}

func shortCleanupDelay(t *testing.T) {
	t.Helper()
	previous := videoCleanupDelay
	videoCleanupDelay = 10 * time.Millisecond
	t.Cleanup(func() { videoCleanupDelay = previous })
}

func TestTranscriptCleanupRemovesVideoAndAsset(t *testing.T) {
	f := newCleanupFixture(t, true, true)
	if err := f.manager.removeVideoAfterTranscript(t.Context(), "lecture", noProgress); err != nil {
		t.Fatal(err)
	}
	if f.videoExists(t) || f.videoAssets(t) != 0 {
		t.Fatalf("video kept: file=%v assets=%d", f.videoExists(t), f.videoAssets(t))
	}
}

func TestTranscriptCleanupKeepsVideoWhenSettingIsOff(t *testing.T) {
	f := newCleanupFixture(t, false, true)
	if err := f.manager.removeVideoAfterTranscript(t.Context(), "lecture", noProgress); err != nil {
		t.Fatal(err)
	}
	if !f.videoExists(t) || f.videoAssets(t) != 1 {
		t.Fatalf("video changed with the setting off: file=%v assets=%d", f.videoExists(t), f.videoAssets(t))
	}
}

func TestTranscriptCleanupRemovesStandardFileWithoutAsset(t *testing.T) {
	f := newCleanupFixture(t, true, false)
	if err := f.manager.removeVideoAfterTranscript(t.Context(), "lecture", noProgress); err != nil {
		t.Fatal(err)
	}
	if f.videoExists(t) {
		t.Fatal("standard video kept because it had no asset row")
	}
}

func TestTranscriptCleanupWaitsForVideoWorkerToRelease(t *testing.T) {
	shortCleanupDelay(t)
	f := newCleanupFixture(t, true, true)
	id := jobID("lecture", "video")
	_, cancel := context.WithCancel(t.Context())
	f.manager.mu.Lock()
	f.manager.running[id] = &runCtl{cancel: cancel, done: make(chan struct{})}
	f.manager.mu.Unlock()
	time.AfterFunc(30*time.Millisecond, func() {
		f.manager.mu.Lock()
		delete(f.manager.running, id)
		f.manager.mu.Unlock()
	})
	if err := f.manager.removeVideoAfterTranscript(t.Context(), "lecture", noProgress); err != nil {
		t.Fatal(err)
	}
	if f.videoExists(t) {
		t.Fatal("video kept after its worker released the slot")
	}
}

func TestTranscriptCleanupReportsVideoItCouldNotRemove(t *testing.T) {
	shortCleanupDelay(t)
	f := newCleanupFixture(t, true, true)
	_, cancel := context.WithCancel(t.Context())
	defer cancel()
	f.manager.mu.Lock()
	f.manager.running[jobID("lecture", "video")] = &runCtl{cancel: cancel, done: make(chan struct{})}
	f.manager.mu.Unlock()
	err := f.manager.removeVideoAfterTranscript(t.Context(), "lecture", noProgress)
	var note *jobNote
	if !errors.As(err, &note) || !errors.Is(err, ErrJobStillActive) {
		t.Fatalf("cleanup failure was not reported as a job note: %v", err)
	}
	if !f.videoExists(t) {
		t.Fatal("video removed while its worker was active")
	}
}
