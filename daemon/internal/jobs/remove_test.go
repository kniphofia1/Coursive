package jobs

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"sync"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/events"
	"github.com/walkerkiller/coursive/daemon/internal/library"
	"github.com/walkerkiller/coursive/daemon/internal/sources"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestRemoveFilesWaitsForDownloadWorker(t *testing.T) {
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
	rel := dir + "/" + courses.DownloadedVideoFilename
	for _, p := range []string{rel + ".part", rel + ".part.json"} {
		if err := os.WriteFile(lib.Abs(p), []byte("fixture"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	started, stopped, release := make(chan struct{}), make(chan struct{}), make(chan struct{})
	unblock := sync.OnceFunc(func() { close(release) })
	defer unblock()
	manager := New(st, lib, func(ctx context.Context, _ string) (*sources.Provider, error) {
		close(started)
		<-ctx.Done()
		close(stopped)
		<-release
		return nil, ctx.Err()
	}, nil, nil, events.New())
	if _, err := manager.Enqueue(ctx, "lecture", []string{"video"}); err != nil {
		t.Fatal(err)
	}
	manager.schedule(ctx)
	wait := func(c <-chan struct{}) {
		t.Helper()
		select {
		case <-c:
		case <-time.After(3 * time.Second):
			t.Fatal("timed out waiting for worker")
		}
	}
	wait(started)
	id := jobID("lecture", "video")
	done := make(chan error, 1)
	go func() {
		_, err := manager.RemoveFiles(ctx, id)
		done <- err
	}()
	wait(stopped)
	select {
	case err := <-done:
		t.Fatalf("removal returned with a live worker: %v", err)
	case <-time.After(50 * time.Millisecond):
	}
	if _, err := os.Stat(lib.Abs(rel + ".part.json")); err != nil {
		t.Fatalf("checkpoint moved before the worker exited: %v", err)
	}
	if err := manager.Resume(ctx, id); !errors.Is(err, errRemovalInProgress) {
		t.Fatalf("job resumed while its files were reserved for removal: %v", err)
	}
	unblock()
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for removal")
	}
	if _, err := st.Job(ctx, id); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("worker left or resurrected a job: %v", err)
	}
	if _, err := os.Stat(lib.Abs(rel + ".part.json")); !os.IsNotExist(err) {
		t.Fatalf("completed removal retained the checkpoint: %v", err)
	}
}
