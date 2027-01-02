package datasync

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"

	dp "github.com/walkerkiller/coursive/daemon/internal/displayprofile"
)

func autoFolder(t *testing.T) (*Service, string) {
	t.Helper()
	s, _ := folderFixture(t)
	exchange := t.TempDir()
	if _, err := s.Configure(t.Context(), Settings{Kind: "folder", LocalFolder: exchange, Auto: true}); err != nil {
		t.Fatal(err)
	}
	return s, exchange
}

func TestFolderIdlePollAndDiscovery(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		s, exchange := autoFolder(t)
		first := runFolderTest(t, s)
		s.folderIO = &folderIO{}
		var events, done atomic.Int64
		s.Publish = func(kind string, _ any) {
			if kind == "sync_progress" || kind == "sync_done" {
				events.Add(1)
			}
			if kind == "sync_done" {
				done.Add(1)
			}
		}
		ctx, cancel := context.WithCancel(t.Context())
		defer cancel()
		if s.runAutomaticSync(ctx, nil) {
			t.Fatal("unexpected idle backoff")
		}
		for range 6 {
			if r, err := s.Resume(ctx); err != nil || r.At != 0 {
				t.Fatalf("idle resume %+v %v", r, err)
			}
		}
		if *s.folderIO != (folderIO{}) {
			t.Fatalf("idle I/O: %+v", s.folderIO)
		}
		s.folderIO = nil
		go s.Run(ctx)
		tick := func(d time.Duration) { time.Sleep(d); synctest.Wait() }
		tick(36 * time.Second)
		if st := s.Status(); events.Load() != 0 || st.Running || st.Last.At != first.At {
			t.Fatalf("idle events=%d status=%+v", events.Load(), st)
		}
		expectRound := func(change func(), uploads, downloads int) {
			t.Helper()
			n := done.Load()
			change()
			tick(pollInterval)
			st := s.Status()
			if done.Load() != n+1 || st.Last.Partial || st.Last.Error != "" || st.Last.Uploaded != uploads || st.Last.Downloaded != downloads {
				t.Fatalf("rounds=%d last=%+v", done.Load()-n, st.Last)
			}
			tick(pollInterval)
			if done.Load() != n+1 {
				t.Fatalf("repeated converged round: %+v", s.Status().Last)
			}
		}
		name := testContent + "local.md"
		file := filepath.Join(s.Roots.Library, name)
		expectRound(func() { writeFolderTest(t, s.Roots.Library, name, "one") }, 1, 0)
		expectRound(func() { rewriteSameRevision(t, file, "two") }, 1, 0)
		expectRound(func() {
			fi, err := os.Stat(file)
			if err != nil {
				t.Fatal(err)
			}
			if err := writeFile(s.Roots.Library, file, fi.ModTime(), func(f *os.File) error { _, e := f.WriteString("six"); return e }); err != nil {
				t.Fatal(err)
			}
		}, 1, 0)
		expectRound(func() {
			if err := os.Remove(file); err != nil {
				t.Fatal(err)
			}
		}, 0, 0)
		peer, root := folderFixture(t)
		configureTest(t, peer, exchange)
		for _, body := range []string{"peer", "edit"} {
			expectRound(func() { writeFolderTest(t, root, testContent+"remote.md", body); runFolderTest(t, peer) }, 0, 1)
			if got := string(readSyncFile(t, filepath.Join(s.Roots.Library, testContent+"remote.md"))); got != body {
				t.Fatal(got)
			}
		}
	})
}

func TestFolderIdleBaselineNeverAcknowledgesLateWrites(t *testing.T) {
	s, exchange := autoFolder(t)
	runFolderTest(t, s)
	peer, other := folderFixture(t)
	configureTest(t, peer, exchange)
	fired := false
	s.Publish = func(kind string, _ any) {
		if kind == "sync_progress" && !fired && s.Status().Progress.Step == "发布设备清单" {
			fired = true
			// Both arrive after the peer list and working set have been consumed.
			writeFolderTest(t, s.Roots.Library, testContent+"local.md", "local edit")
			writeFolderTest(t, other, testContent+"peer.md", "peer edit")
			runFolderTest(t, peer)
		}
	}
	runFolderTest(t, s)
	if !fired || s.folderUnchanged(t.Context()) {
		t.Fatal("late changes acknowledged")
	}
	if s.runAutomaticSync(t.Context(), nil) {
		t.Fatal("poll failed")
	}
	if r := s.Status().Last; r.Uploaded != 1 || r.Downloaded != 1 || !s.folderUnchanged(t.Context()) {
		t.Fatalf("missing late edits: %+v", r)
	}
}

func TestFolderIdleProbeRechecksPendingWork(t *testing.T) {
	s, exchange := autoFolder(t)
	runFolderTest(t, s)
	s.AcquireFolder = func(string) (string, func(), error) {
		if s.Status().Running {
			t.Fatal("metadata probe admitted a round")
		}
		// Also detects a disk probe that holds the service mutex.
		if err := s.MarkPending(); err != nil {
			t.Fatal(err)
		}
		return exchange, func() {}, nil
	}
	if s.folderUnchanged(t.Context()) {
		t.Fatal("missed pending save")
	}
	s.AcquireFolder = nil
	if r, err := s.Flush(t.Context()); err != nil || r.At == 0 {
		t.Fatal(r, err)
	}
	if r := runFolderTest(t, s); r.At == 0 {
		t.Fatal("manual round suppressed")
	}
	s.Soon(t.Context())
	defer s.StopTimers()
	if s.folderUnchanged(t.Context()) {
		t.Fatal("missed debounced save")
	}
}

func TestFolderIdleExchangeMetadata(t *testing.T) {
	s, exchange := autoFolder(t)
	runFolderTest(t, s)
	var marker folderMarker
	if err := json.Unmarshal(readSyncFile(t, filepath.Join(exchange, "library.json")), &marker); err != nil {
		t.Fatal(err)
	}
	for _, p := range []string{"migration.json", "library.json", "objects/" + marker.BootstrapManifest, "objects/" + marker.MappingDigest} {
		name := filepath.Join(exchange, p)
		body := "{}"
		if p != "migration.json" {
			body = string(readSyncFile(t, name))
		}
		writeFolderTest(t, exchange, p, body)
		if s.folderUnchanged(t.Context()) {
			t.Fatal("did not detect", p)
		}
		runFolderTest(t, s)
		if !s.folderUnchanged(t.Context()) {
			t.Fatal("did not converge", p)
		}
	}
}

func TestFolderIdleProfileAndScope(t *testing.T) {
	s, _ := autoFolder(t)
	doc := dp.Default()
	doc.UpdatedAt = 100
	b, err := json.Marshal(doc)
	if err != nil {
		t.Fatal(err)
	}
	writeFolderTest(t, s.Roots.Data, "profile/profile.json", string(b))
	runFolderTest(t, s)
	writeFolderTest(t, s.Roots.Data, "profile/unused.jpg", "unused")
	writeFolderTest(t, s.Roots.Library, testContent+"large.mp4", "excluded video")
	if !s.folderUnchanged(t.Context()) {
		t.Fatal("out-of-scope files caused a transfer")
	}
	writeFolderTest(t, s.Roots.Data, "profile/profile.json", "bad")
	if s.folderUnchanged(t.Context()) {
		t.Fatal("profile corruption ignored")
	}
	if r, err := s.Sync(t.Context()); !r.Partial || err == nil || s.idle != nil {
		t.Fatalf("profile failure: %+v %v", r, err)
	}
}

func TestSnapshotCleanupWithConcurrentManualRound(t *testing.T) {
	s, _ := autoFolder(t)
	data := s.Roots.Data
	writeFolderTest(t, data, "ordinary/keep", "keep")
	outside := t.TempDir()
	writeFolderTest(t, outside, "keep", "keep")
	link := filepath.Join(data, ".snapshot-link")
	linked := os.Symlink(outside, link) == nil
	legacy := func(name string) {
		writeFolderTest(t, data, name+"/file", "orphan")
		old := time.Now().Add(-48 * time.Hour)
		if err := os.Chtimes(filepath.Join(data, name), old, old); err != nil {
			t.Fatal(err)
		}
	}
	legacy(".snapshot-12345")
	writeFolderTest(t, data, ".snapshot-recent/file", "older writer")
	fired := false
	s.Publish = func(kind string, _ any) {
		if kind != "sync_progress" || fired || s.Status().Progress.Step != "校验并上传文件" {
			return
		}
		fired = true
		if _, err := os.Stat(filepath.Join(data, ".snapshot-12345")); !os.IsNotExist(err) {
			t.Fatal("manual cleanup missed orphan")
		}
		live, err := filepath.Glob(filepath.Join(data, ".snapshot-*", "1"))
		if err != nil || len(live) != 1 {
			t.Fatal(live, err)
		}
		legacy(".snapshot-legacy")
		abandoned, err := newSnapshotLease(data)
		if err != nil {
			t.Fatal(err)
		}
		abandoned.owner.Close()
		abandoned.root.Close()
		ctx, cancel := context.WithCancel(t.Context())
		cancel()
		done := make(chan struct{})
		go func() { defer close(done); (&Service{Roots: s.Roots}).Run(ctx) }()
		<-done
		for _, name := range []string{".snapshot-legacy", abandoned.name} {
			if _, err := os.Stat(filepath.Join(data, name)); !os.IsNotExist(err) {
				t.Fatal("startup missed orphan", name)
			}
		}
		if _, err := os.Stat(live[0]); err != nil {
			t.Fatal("active snapshot removed", err)
		}
	}
	runFolderTest(t, s)
	if !fired || string(readSyncFile(t, filepath.Join(outside, "keep"))) != "keep" || string(readSyncFile(t, filepath.Join(data, "ordinary/keep"))) != "keep" {
		t.Fatal("cleanup crossed scope")
	}
	if _, err := os.Stat(filepath.Join(data, ".snapshot-recent/file")); err != nil {
		t.Fatal(err)
	}
	if linked {
		if fi, err := os.Lstat(link); err != nil || fi.Mode()&os.ModeSymlink == 0 {
			t.Fatal("followed or removed link")
		}
	}
}
