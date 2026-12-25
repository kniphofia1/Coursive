package datasync

import (
	"bytes"
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func readSyncFile(t *testing.T, path string) []byte {
	t.Helper()
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func rewriteSameRevision(t *testing.T, path, body string) {
	t.Helper()
	before, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	original := sum(readSyncFile(t, path))
	f, err := os.OpenFile(path, os.O_WRONLY, 0)
	if err != nil {
		t.Fatal(err)
	}
	_, err = f.WriteAt([]byte(body), 0)
	closeErr := f.Close()
	if err != nil || closeErr != nil {
		t.Fatal(err, closeErr)
	}
	if err = os.Chtimes(path, before.ModTime(), before.ModTime()); err != nil {
		t.Fatal(err)
	}
	after, err := os.Stat(path)
	if err != nil {
		t.Fatal(err)
	}
	if !os.SameFile(before, after) || before.Size() != after.Size() || !before.ModTime().Equal(after.ModTime()) || sum(readSyncFile(t, path)) == original {
		t.Fatal("fixture must change only content, preserving identity, length and mtime")
	}
}

func TestSyncContentCAS(t *testing.T) {
	for _, mode := range []string{"overwrite", "delete", "canvas"} {
		t.Run(mode, func(t *testing.T) {
			a, b := newDevice(t), newDevice(t)
			dir := t.TempDir()
			configureTest(t, a.Service, dir)
			configureTest(t, b.Service, dir)
			key := "library/" + testContent + "note.md"
			const first = "library/" + testBoard + "/materials/a.txt"
			if mode == "canvas" {
				writeTestBoard(t, a.Roots.Library)
				a.write(t, first, "old", time.Hour)
				key = "library/" + testBoard + "/materials/b.txt"
			}
			// A newer local timestamp makes the edited bytes win the next
			// concurrent merge, even when the other device sent a tombstone.
			a.write(t, key, "base", -time.Hour)
			a.sync(t)
			b.sync(t)
			if mode == "delete" {
				path, _ := a.Roots.Abs(key)
				if err := os.Remove(path); err != nil {
					t.Fatal(err)
				}
			} else {
				a.write(t, key, "remote", time.Minute)
				if mode == "canvas" {
					a.write(t, first, "new", time.Minute)
				}
			}
			a.sync(t)
			base := filepath.Join(b.Roots.Data, b.cfg.baseName(testLineage))
			before := readSyncFile(t, base)
			generation := b.saveGeneration
			var refreshed RefreshScope
			b.Changed = func(_ context.Context, scope RefreshScope) RefreshScope { refreshed = scope; return scope }
			ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
			defer cancel()
			ready, resume := make(chan struct{}), make(chan struct{})
			b.ApplyFiles = func(apply func() error) error {
				close(ready)
				select {
				case <-ctx.Done():
					return ctx.Err()
				case <-resume:
					return apply()
				}
			}
			done := make(chan error, 1)
			var result Result
			go func() {
				var err error
				result, err = b.Sync(ctx)
				done <- err
			}()
			select {
			case <-ready:
			case err := <-done:
				t.Fatalf("no installation: %v", err)
			case <-ctx.Done():
				t.Fatal(ctx.Err())
			}
			path, _ := b.Roots.Abs(key)
			rewriteSameRevision(t, path, "edit")
			close(resume)
			select {
			case err := <-done:
				if err != nil {
					t.Fatal(err)
				}
			case <-ctx.Done():
				t.Fatal(ctx.Err())
			}
			if b.read(key) != "edit" || mode == "canvas" && b.read(first) != "old" {
				t.Fatalf("dirty group was changed: %q, %q", b.read(key), b.read(first))
			}
			if !result.Partial || result.Downloaded != 0 || result.Deleted != 0 || !b.cfg.PendingSave || b.saveGeneration != generation+1 || !bytes.Equal(before, readSyncFile(t, base)) {
				t.Fatalf("dirty group advanced its baseline or lost retry: %+v", result)
			}
			if refreshed != (RefreshScope{}) || b.pendingRefreshLocked() != (RefreshScope{}) {
				t.Errorf("nothing was installed, but readers were invalidated: %+v", refreshed)
			}
			b.ApplyFiles = nil
			b.Changed = nil
			if retry := b.sync(t); retry.Partial || b.cfg.PendingSave || b.read(key) != "edit" || mode == "canvas" && b.read(first) != "new" {
				t.Fatalf("retry: %+v", retry)
			}
			a.sync(t)
			if got := a.read(key); got != "edit" {
				t.Fatalf("edit did not converge: %q", got)
			}
		})
	}
}
