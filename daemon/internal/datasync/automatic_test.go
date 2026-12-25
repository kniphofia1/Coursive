package datasync

import (
	"bytes"
	"context"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"testing/synctest"
	"time"
)

func TestFolderResumeRechecksAutoAtTransferAdmission(t *testing.T) {
	s, root := folderFixture(t)
	writeFolderTest(t, root, testContent+"courses/pilot/course.json", `{"id":"pilot"}`)
	if _, err := s.Configure(t.Context(), Settings{
		Kind: "folder", LocalFolder: t.TempDir(), Auto: true,
	}); err != nil {
		t.Fatal(err)
	}
	s.SetAuto(false)
	if r, err := s.Resume(t.Context()); err != nil || r.At != 0 || s.Status().Last != nil {
		t.Fatalf("disabled resume started a round: %+v, %v", r, err)
	}
}

func TestSyncDoneAllowsImmediateDisconnect(t *testing.T) {
	s, root := folderFixture(t)
	writeFolderTest(t, root, testContent+"courses/pilot/course.json", `{"id":"pilot"}`)
	if _, err := s.Configure(t.Context(), Settings{
		Kind: "folder", LocalFolder: t.TempDir(), Auto: true,
	}); err != nil {
		t.Fatal(err)
	}
	// Run the observer inline so it cannot miss the interval between
	// receiving the completion event and the call to Resume returning.
	started, finished := false, false
	s.Publish = func(kind string, _ any) {
		switch kind {
		case "sync_progress":
			if !started {
				started = true
				if err := s.Disconnect(); !errors.Is(err, ErrBusy) {
					t.Errorf("disconnect during transfer: %v", err)
				}
			}
		case "sync_done":
			finished = true
			if err := s.Disconnect(); err != nil {
				t.Errorf("disconnect on completion: %v", err)
			}
		}
	}
	if r, err := s.Resume(t.Context()); err != nil || r.Uploaded == 0 {
		t.Fatalf("resume: %+v, %v", r, err)
	}
	if !started || !finished || s.Status().Configured {
		t.Fatalf("progress=%v done=%v configured=%v", started, finished, s.Status().Configured)
	}
}

func TestPendingAutomaticSyncStopsWhenSettingsChange(t *testing.T) {
	for _, action := range []string{"disable", "disable and enable", "disconnect", "change destination"} {
		t.Run(action, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				s, root := folderFixture(t)
				first := t.TempDir()
				in := Settings{Kind: "folder", LocalFolder: first, Auto: true}
				writeFolderTest(t, root, testContent+"courses/pilot/course.json", `{"id":"pilot"}`)
				writeFolderTest(t, root, testContent+"courses/pilot/note.md", "a local edit")
				configure := func() {
					t.Helper()
					if _, err := s.Configure(t.Context(), in); err != nil {
						t.Fatal(err)
					}
				}
				configure()
				s.Soon(t.Context())
				switch action {
				case "disable":
					s.SetAuto(false)
				case "disable and enable":
					s.SetAuto(false)
					s.SetAuto(true)
				case "disconnect":
					if err := s.Disconnect(); err != nil {
						t.Fatal(err)
					}
				case "change destination":
					in.LocalFolder = t.TempDir()
					configure()
				}
				time.Sleep(3 * time.Second)
				synctest.Wait()
				if st := s.Status(); st.Last != nil {
					t.Fatalf("a canceled timer ran a sync: %+v", st.Last)
				}
				if action == "disconnect" {
					configure()
				}
				if r, err := s.Sync(t.Context()); err != nil || r.Uploaded == 0 {
					t.Fatalf("manual sync did not publish the local edit: %+v, %v", r, err)
				}
			})
		})
	}
}

func TestAutomaticSyncCoalescesLocalChanges(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		s, root := folderFixture(t)
		writeFolderTest(t, root, testContent+"courses/pilot/course.json", `{"id":"pilot"}`)
		writeFolderTest(t, root, testContent+"courses/pilot/note.md", "first")
		if _, err := s.Configure(t.Context(), Settings{
			Kind: "folder", LocalFolder: t.TempDir(), Auto: true,
		}); err != nil {
			t.Fatal(err)
		}
		s.Soon(t.Context())
		time.Sleep(time.Second)
		writeFolderTest(t, root, testContent+"courses/pilot/note.md", "latest")
		s.Soon(t.Context())
		time.Sleep(1500 * time.Millisecond)
		synctest.Wait()
		if st := s.Status(); st.Last != nil {
			t.Fatal("a superseded timer started a round")
		}
		time.Sleep(time.Second)
		synctest.Wait()
		if st := s.Status(); st.Last == nil || st.Last.Uploaded == 0 {
			t.Fatalf("the latest timer failed to sync: %+v", st)
		}
	})
}

func TestManualSyncConsumesDebouncedSave(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		s, root := folderFixture(t)
		writeFolderTest(t, root, testContent+"notes/one.md", "new note")
		if _, err := s.Configure(t.Context(), Settings{Kind: "folder", LocalFolder: t.TempDir(), Auto: true}); err != nil {
			t.Fatal(err)
		}
		s.Soon(t.Context())
		first := runFolderTest(t, s)
		time.Sleep(3 * time.Second)
		synctest.Wait()
		if last := s.Status().Last; last == nil || last.At != first.At || last.Uploaded != 2 {
			t.Fatalf("saved edit started a duplicate round: %+v", last)
		}
	})
}

// A save that arrives while a round runs belongs to the next round.
func TestSaveDuringRoundSurvivesToTheNextRound(t *testing.T) {
	exchange := t.TempDir()
	peer, peerRoot := folderFixture(t)
	configureTest(t, peer, exchange)
	local, _ := folderFixture(t)
	if _, err := local.Configure(t.Context(), Settings{Kind: "folder", LocalFolder: exchange, Auto: true}); err != nil {
		t.Fatal(err)
	}
	writeFolderTest(t, peerRoot, testContent+"notes/remote.md", "incoming")
	runFolderTest(t, peer)

	saved := false
	local.Changed = func(_ context.Context, _ RefreshScope) RefreshScope {
		if !saved {
			saved = true
			if err := local.MarkPending(); err != nil {
				t.Error(err)
			}
		}
		return RefreshScope{}
	}
	runFolderTest(t, local)
	if !saved {
		t.Fatal("the round never refreshed the downloaded note")
	}
	local.mu.Lock()
	pending := local.cfg.PendingSave
	local.mu.Unlock()
	if !pending {
		t.Fatal("a round consumed the save that arrived while it ran")
	}
	local.Changed = func(context.Context, RefreshScope) RefreshScope { return RefreshScope{} }
	runFolderTest(t, local)
	local.mu.Lock()
	pending = local.cfg.PendingSave
	local.mu.Unlock()
	if pending {
		t.Fatal("the following round kept the pending save")
	}
}

// A refresh that fails after a transfer keeps both the pending refresh and the
// pending save, so the next round retries the index instead of consuming them.
func TestFailedLibraryRefreshKeepsPendingSaveAndRefresh(t *testing.T) {
	exchange := t.TempDir()
	peer, peerRoot := folderFixture(t)
	configureTest(t, peer, exchange)
	local, _ := folderFixture(t)
	if _, err := local.Configure(t.Context(), Settings{Kind: "folder", LocalFolder: exchange, Auto: true}); err != nil {
		t.Fatal(err)
	}
	writeFolderTest(t, peerRoot, testContent+"notes/remote.md", "incoming")
	runFolderTest(t, peer)
	if err := local.MarkPending(); err != nil {
		t.Fatal(err)
	}
	local.Changed = func(context.Context, RefreshScope) RefreshScope { return RefreshScope{Library: true} }
	res := runFolderTest(t, local)
	if !res.Partial {
		t.Fatalf("a failed index left the round complete: %+v", res)
	}
	local.mu.Lock()
	pendingSave := local.cfg.PendingSave
	pendingLibrary := local.cfg.PendingLibraryRoot == filepath.Clean(local.Roots.Library)
	local.mu.Unlock()
	if !pendingLibrary {
		t.Fatal("a failed index did not record the pending refresh")
	}
	if !pendingSave {
		t.Fatal("a failed index consumed the pending save")
	}
}

// Learning state and the device manifest follow a finished index.
func TestFailedRefreshWithholdsTheDeviceManifest(t *testing.T) {
	exchange := t.TempDir()
	peer, peerRoot := folderFixture(t)
	configureTest(t, peer, exchange)
	local, _ := folderFixture(t)
	configureTest(t, local, exchange)
	writeFolderTest(t, peerRoot, testContent+"notes/first.md", "first")
	runFolderTest(t, peer)
	runFolderTest(t, local)
	own := filepath.Join(exchange, "devices", local.DeviceID()+".json")
	published, err := os.ReadFile(own)
	if err != nil {
		t.Fatalf("the first round did not publish the device manifest: %v", err)
	}
	writeFolderTest(t, peerRoot, testContent+"notes/second.md", "second")
	runFolderTest(t, peer)
	local.Changed = func(context.Context, RefreshScope) RefreshScope { return RefreshScope{Library: true} }
	res := runFolderTest(t, local)
	if res.Downloaded == 0 || !res.Partial {
		t.Fatalf("the round did not report the failed index: %+v", res)
	}
	after, err := os.ReadFile(own)
	if err != nil || !bytes.Equal(after, published) {
		t.Fatalf("a failed index published the device manifest: %v", err)
	}
}

func TestBusyAutomaticSyncKeepsThePendingLocalEdit(t *testing.T) {
	for _, action := range []string{"retry", "disable after contention"} {
		t.Run(action, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				s, root := folderFixture(t)
				writeFolderTest(t, root, testContent+"courses/pilot/course.json", `{"id":"pilot"}`)
				if _, err := s.Configure(t.Context(), Settings{
					Kind: "folder", LocalFolder: t.TempDir(), Auto: true,
				}); err != nil {
					t.Fatal(err)
				}
				s.Soon(t.Context())
				if err := s.WithLibraryWrite(func() error {
					time.Sleep(3 * time.Second)
					synctest.Wait()
					return nil
				}); err != nil {
					t.Fatal(err)
				}
				if s.Status().Last != nil {
					t.Fatal("automatic sync ran during a library write")
				}
				if action != "retry" {
					s.SetAuto(false)
				}
				time.Sleep(5 * time.Second)
				synctest.Wait()
				last := s.Status().Last
				if action == "retry" && (last == nil || last.Uploaded != 2) {
					t.Fatalf("busy transfer dropped the pending local edit: %+v", last)
				}
				if action != "retry" && last != nil {
					t.Fatalf("a disabled retry started a round: %+v", last)
				}
			})
		})
	}
}

func TestSlowFolderPollBacksOffAfterFailedRefresh(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		exchange := t.TempDir()
		a, root := folderFixture(t)
		configureTest(t, a, exchange)
		writeFolderTest(t, root, testContent+"courses/pilot/course.json", `{"id":"pilot"}`)
		runFolderTest(t, a)
		b, _ := folderFixture(t)
		if _, err := b.Configure(t.Context(), Settings{Kind: "folder", LocalFolder: exchange, Auto: true}); err != nil {
			t.Fatal(err)
		}
		attempts := 0
		b.Changed = func(_ context.Context, scope RefreshScope) RefreshScope {
			attempts++
			if attempts == 1 {
				time.Sleep(12 * time.Second)
			}
			if attempts <= 2 {
				return scope
			}
			return RefreshScope{}
		}
		ctx, cancel := context.WithCancel(t.Context())
		defer cancel()
		go b.Run(ctx)
		time.Sleep(33 * time.Second)
		synctest.Wait()
		first := b.Status().Last
		if first == nil || !first.Partial || first.Downloaded != 1 {
			t.Fatalf("long poll immediately repeated: %+v", first)
		}
		time.Sleep(20 * time.Second)
		synctest.Wait()
		second := b.Status().Last
		if second == nil || !second.Partial || second.At == first.At || second.Downloaded != 0 {
			t.Fatalf("failed refresh did not space out retries: %+v", second)
		}
		time.Sleep(10 * time.Second)
		synctest.Wait()
		if last := b.Status().Last; last == nil || last.Partial || last.Downloaded != 0 || last.Error != "" {
			t.Fatalf("pending index did not recover: %+v", last)
		}
	})
}

func TestBusyPeriodicPollLeavesWebDAVRoundDue(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		d := newDevice(t)
		d.cfg = config{FullLibrary: true, URL: "http://sync.example/dav/", Folder: "Coursive", Auto: true}
		d.loaded = true
		probe := errors.New("fixture transport reached")
		d.HC = &http.Client{Transport: webdavRoundTrip(func(req *http.Request) (*http.Response, error) { return nil, probe })}
		ctx, cancel := context.WithCancel(t.Context())
		defer cancel()
		go d.Run(ctx)
		if err := d.WithLibraryWrite(func() error {
			time.Sleep(21 * time.Second)
			synctest.Wait()
			return nil
		}); err != nil {
			t.Fatal(err)
		}
		if st := d.Status(); st.Last != nil {
			t.Fatal("automatic sync ran before the previous operation settled")
		}
		time.Sleep(5 * time.Second)
		synctest.Wait()
		if st := d.Status(); st.Last == nil || !strings.Contains(st.Last.Error, probe.Error()) {
			t.Fatalf("busy poll deferred the due WebDAV round: %+v", st.Last)
		}
	})
}

func TestPersistedFlushAndResumeCooldown(t *testing.T) {
	d := newDevice(t)
	connect(t, d, davServer(t).URL, false)
	if _, err := d.SetAuto(true); err != nil {
		t.Fatal(err)
	}
	d.write(t, "library/"+testContent+"notes/unsent.md", "saved before sleep", time.Hour)
	if err := d.MarkPending(); err != nil {
		t.Fatal(err)
	}
	restarted := &Service{Roots: d.Roots, Unseal: d.Unseal, Seal: d.Seal}
	if r, err := restarted.Flush(t.Context()); err != nil || r.Uploaded != 2 {
		t.Fatal("restart dropped pending work", r, err)
	}
	if restarted.cfg.PendingSave {
		t.Fatal("completed flush remained pending")
	}
	if r, err := restarted.Resume(t.Context()); err != nil || r.At == 0 {
		t.Fatal(r, err)
	}
	if r, err := restarted.Resume(t.Context()); err != nil || r.At != 0 {
		t.Fatal("cooldown", r, err)
	}
	restarted.mu.Lock()
	restarted.lastResume = restarted.lastResume.Add(-20 * time.Second)
	restarted.mu.Unlock()
	if r, err := restarted.Resume(t.Context()); err != nil || r.At == 0 {
		t.Fatal("did not resume", r, err)
	}
}

// A restore rebuilds the index outside a sync round, so it must ask for the
// library budget itself instead of inheriting the cleanup window.
func TestRestoreIndexesWithinTheLibraryBudget(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		source := newDevice(t)
		const note = "library/" + testContent + "notes/demo.md"
		source.write(t, note, "course demo", time.Hour)
		var backup bytes.Buffer
		if err := source.Export(t.Context(), &backup, false); err != nil {
			t.Fatal(err)
		}
		target := newDevice(t)
		pv, err := target.Receive(t.Context(), &backup)
		if err != nil {
			t.Fatal(err)
		}
		target.Changed = func(ctx context.Context, _ RefreshScope) RefreshScope {
			select {
			case <-ctx.Done():
				return RefreshScope{Library: true}
			case <-time.After(90 * time.Second):
			}
			return RefreshScope{}
		}
		res, err := target.Restore(t.Context(), pv.ID, "overwrite")
		if err != nil {
			t.Fatalf("restore cut its index at the cleanup window: %v", err)
		}
		if !res.Library {
			t.Fatalf("restore did not refresh the library: %+v", res)
		}
	})
}

func TestLongPollSurvivesFolderTickAndStopsOnDisable(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		d := newDevice(t)
		d.cfg = config{Kind: "cloud", URL: "http://127.0.0.1/", User: "user", Pass: "sealed:test", FullLibrary: true, Auto: true}
		d.loaded = true
		d.cloudTarget = d.cfg.targetID()
		d.lastPoll = time.Now()
		requests, stopped := 0, 0
		d.HC = &http.Client{Transport: webdavRoundTrip(func(r *http.Request) (*http.Response, error) {
			if r.URL.Query().Get("wait") != "1" {
				t.Error("unexpected reconciliation")
			}
			requests++
			<-r.Context().Done()
			stopped++
			return nil, r.Context().Err()
		})}
		ctx, cancel := context.WithCancel(t.Context())
		defer cancel()
		go d.Run(ctx)
		time.Sleep(19 * time.Second)
		synctest.Wait()
		if requests != 1 || stopped != 0 {
			t.Fatalf("poll requests %d cancellations %d", requests, stopped)
		}
		if _, err := d.SetAuto(false); err != nil {
			t.Fatal(err)
		}
		synctest.Wait()
		if stopped != 1 {
			t.Fatal("disabled listener remained connected")
		}
		time.Sleep(40 * time.Second)
		synctest.Wait()
		if requests != 1 {
			t.Fatal("reconnected after disable")
		}
	})
}
