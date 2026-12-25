package datasync

import (
	"context"
	"errors"
	"testing"
	"time"
)

// Read through a new service so an in-memory flag cannot hide a lost retry.
func persistedRefresh(s *Service) RefreshScope {
	restarted := &Service{Roots: s.Roots}
	restarted.loadLocked()
	return restarted.pendingRefreshLocked()
}

func TestSyncBatchesPendingRefresh(t *testing.T) {
	assistant := RefreshScope{Assistant: true}
	canvas := RefreshScope{Canvases: true}
	library := RefreshScope{Library: true}
	all := RefreshScope{Assistant: true, Canvases: true, Library: true}
	const usage = "data/agent/usage.jsonl"
	const board = "library/" + testBoard + "/memory.md"
	const note = "library/" + testContent + "note.md"
	interrupted := errors.New("interrupted installation")
	for _, tc := range []struct {
		name    string
		keys    []string
		want    RefreshScope
		failure error
	}{
		{"assistant", []string{usage}, assistant, nil},
		{"canvas", []string{board}, canvas, nil},
		{"library", []string{note}, library, nil},
		{"all", []string{usage, board, note}, all, nil},
		{"error", []string{usage, note}, assistant, interrupted},
		{"cancel", []string{usage, note}, assistant, context.Canceled},
	} {
		t.Run(tc.name, func(t *testing.T) {
			a, b := newDevice(t), newDevice(t)
			dir := t.TempDir()
			configureTest(t, a.Service, dir)
			configureTest(t, b.Service, dir)
			writeTestBoard(t, a.Roots.Library)
			a.sync(t)
			b.sync(t)
			for _, p := range tc.keys {
				a.write(t, p, "{}", time.Minute)
			}
			a.sync(t)
			ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
			defer cancel()
			installs := 0
			b.ApplyFiles = func(apply func() error) error {
				installs++
				if got := persistedRefresh(b.Service); got != (RefreshScope{}) {
					t.Errorf("pending refresh inside entity %d: %+v", installs, got)
				}
				if installs == 2 && tc.failure != nil {
					if tc.failure == context.Canceled {
						cancel()
						return apply()
					}
					return tc.failure
				}
				return apply()
			}
			calls := 0
			b.Changed = func(_ context.Context, scope RefreshScope) RefreshScope {
				calls++
				if scope != tc.want || persistedRefresh(b.Service) != tc.want {
					t.Errorf("refresh %+v, persisted %+v, want %+v", scope, persistedRefresh(b.Service), tc.want)
				}
				if !b.local.TryLock() {
					t.Fatal("still holding publication lock")
				}
				b.local.Unlock()
				return scope
			}
			result, err := b.Sync(ctx)
			if !errors.Is(err, tc.failure) || !result.Partial || calls != 1 || persistedRefresh(b.Service) != tc.want {
				t.Fatalf("refresh calls=%d, result=%+v, err=%v", calls, result, err)
			}
			if tc.failure != nil && (result.Downloaded != 1 || b.read(usage) != "{}" || b.read(note) != "<missing>") {
				t.Fatalf("partial install: %+v", result)
			}
			var retried []RefreshScope
			restarted := &Service{Roots: b.Roots, Changed: func(_ context.Context, scope RefreshScope) RefreshScope {
				retried = append(retried, scope)
				return RefreshScope{}
			}}
			if r := runFolderTest(t, restarted); r.Partial || len(retried) == 0 || retried[0] != tc.want || persistedRefresh(restarted) != (RefreshScope{}) {
				t.Fatalf("restart scopes %+v: %+v", retried, r)
			}
		})
	}
}

func TestRefreshRetainsPriorScopes(t *testing.T) {
	s, _ := folderFixture(t)
	configureTest(t, s, t.TempDir())
	s.savePendingRefresh(RefreshScope{Canvases: true}, false)
	want := RefreshScope{Canvases: true, Assistant: true}
	s.Changed = func(_ context.Context, scope RefreshScope) RefreshScope {
		if scope != want || persistedRefresh(s) != want {
			t.Fatalf("lost prior or new scope: %+v on disk %+v", scope, persistedRefresh(s))
		}
		return RefreshScope{}
	}
	if failed := s.refreshFiles(t.Context(), RefreshScope{Assistant: true}, syncIndexTimeout); failed != (RefreshScope{}) || persistedRefresh(s) != (RefreshScope{}) {
		t.Fatal("successful refresh left a retry")
	}
}
