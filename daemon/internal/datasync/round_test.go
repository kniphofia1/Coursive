package datasync

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

func TestSyncSlowTransferConcurrentWrites(t *testing.T) {
	server := davServer(t)
	a, b := newDevice(t), newDevice(t)
	connect(t, a, server.URL, false)
	connect(t, b, server.URL, false)
	writeTestBoard(t, a.Roots.Library)
	initial, err := os.OpenRoot(filepath.Join(a.Roots.Library, testBoard))
	if err != nil {
		t.Fatal(err)
	}
	baseline, err := canvasfiles.SaveCurrent(initial, "", []byte(`{"version":8,"objects":[{"id":"card","text":"original"}],"strokes":[],"layers":[]}`))
	initial.Close()
	if err != nil {
		t.Fatal(err)
	}
	const note = "library/" + testContent + "materials.md"
	a.write(t, note, "base", time.Hour)
	a.sync(t)
	b.sync(t)
	a.write(t, note, "incoming", time.Minute)
	a.sync(t)
	entered := make(chan struct{})
	var once sync.Once
	b.HC = &http.Client{Transport: webdavRoundTrip(func(r *http.Request) (*http.Response, error) {
		once.Do(func() { close(entered); time.Sleep(10 * time.Second) })
		return http.DefaultTransport.RoundTrip(r)
	})}
	done := make(chan error, 1)
	go func() { _, e := b.Sync(t.Context()); done <- e }()
	select {
	case <-entered:
	case <-time.After(3 * time.Second):
		t.Fatal("network never reached")
	}
	ctx := t.Context()
	root, e := os.OpenRoot(b.Roots.Library)
	if e != nil {
		t.Fatal(e)
	}
	defer root.Close()
	format := spaces.Format{Version: 5, LibraryID: testLineage}
	space := format.NewSpace("personal", "个人空间")
	chat := spaces.Conversation{ID: "thread", CanvasID: "test-board", SpaceID: space.ID, Kind: "canvas"}
	session := spaces.Conversation{ID: "session", SpaceID: space.ID, Kind: "assistant"}
	sessionKey := "library/" + session.Dir(format, space) + "/turns.jsonl"
	profile, want := "", map[string]string{}
	commands := []struct {
		name  string
		write func() error
	}{
		{"canvas", func() error {
			return b.WithLibraryWrite(func() error {
				board, e := root.OpenRoot(testBoard)
				if e != nil {
					return e
				}
				defer board.Close()
				_, e = canvasfiles.SaveCurrent(board, baseline.Token, []byte(`{"version":8,"objects":[{"id":"card","text":"edited"}],"strokes":[{"id":"ink-during-transfer","tool":"pen","points":[[1,2,0.5],[3,4,0.8]]}],"layers":[]}`))
				return e
			})
		}},
		{"chat", func() error {
			return b.WaitForLibraryWrite(ctx, func() error {
				catalog, e := spaces.Load(root)
				if e != nil {
					return e
				}
				return catalog.WriteTree(root, chat, []byte(`{"id":"thread","text":"reply"}`))
			})
		}},
		{"material", func() error {
			return b.WithLibraryWrite(func() error {
				path, _ := b.Roots.Abs(note)
				return filecommit.WriteFile(path, []byte("edited locally"), 0600)
			})
		}},
		{"profile", func() error {
			return b.WaitForLibraryWrite(ctx, func() error { profile, _ = writePeerPhoto(t, b, "Local", 50, 0); return nil })
		}},
		{"tasks", func() error {
			return b.PublishTaskIndex(ctx, "", []byte(`{"schema":"coursive/tasks@1","tasks":[{"id":"work"}]}`))
		}},
		{"session metadata", func() error { return b.EditSessionKind(ctx, "session", &SessionKind{Kind: "chat"}) }},
		{"sessions", func() error {
			return b.WaitForLibraryWrite(ctx, func() error {
				catalog, err := spaces.Load(root)
				if err != nil {
					return err
				}
				_, err = catalog.ChangeAssistant(root, session.ID, "", "", []byte(`{"type":"session","id":"session","version":3}
{"type":"message","id":"entry","parentId":null,"message":{"role":"user","content":"edited while offline"}}
`))
				return err
			})
		}},
	}
	for _, cmd := range commands {
		start := time.Now()
		if err := cmd.write(); err != nil {
			t.Fatalf("%s: %v", cmd.name, err)
		}
		elapsed := time.Since(start)
		t.Logf("%s %v", cmd.name, elapsed)
		if elapsed >= 200*time.Millisecond {
			t.Fatalf("%s stalled: %v", cmd.name, elapsed)
		}
	}
	want[note] = "edited locally"
	want[profilePath] = profile
	for _, key := range []string{sessionKey, "data/" + taskIndexRelative, "data/" + sessionIndexRelative, "library/" + chat.Dir(format, space) + "/tree.json"} {
		want[key] = b.read(key)
		if want[key] == "<missing>" {
			t.Fatal(key)
		}
	}
	if e = <-done; e != nil {
		t.Fatal(e)
	}
	if !b.Status().Last.Partial || !b.cfg.PendingSave {
		t.Fatal("concurrent edit was acknowledged as clean")
	}
	for key, val := range want {
		if got := b.read(key); got != val {
			t.Fatalf("%s changed to %s", key, got)
		}
	}
	board, e := root.OpenRoot(testBoard)
	if e != nil {
		t.Fatal(e)
	}
	defer board.Close()
	view, e := canvasfiles.Current(board)
	if e != nil || !strings.Contains(string(view.Document), "edited") || !strings.Contains(string(view.Document), "ink-during-transfer") {
		t.Fatal(view, e)
	}
	if result := b.sync(t); result.Partial {
		t.Fatal(result)
	}
	if b.read(note) != "edited locally" || b.read(sessionKey) != want[sessionKey] {
		t.Fatal("follow-up overwrote a dirty edit")
	}
}

func TestConcurrentUpgradePublish(t *testing.T) {
	for _, mode := range []string{"folder", "WebDAV"} {
		t.Run(mode, func(t *testing.T) {
			peers, dir := platformExchange(t, mode)
			marker := folderMarker{Format: folderFormat, Version: 4, ID: testLineage}
			raw, _ := json.Marshal(marker)
			writeFolderTest(t, dir, "library.json", string(raw))
			start := make(chan struct{})
			errs := make(chan error, 2)
			for i, d := range peers[:2] {
				name := testContent + []string{"one.md", "two.md"}[i]
				d.Mapping = &MigrationMap{Library: testLineage, Paths: map[string]Route{"library/input": {Target: "library/" + testContent + "source.md", Before: sum(nil), After: sum(nil)}}}
				writeFolderTest(t, d.Roots.Library, name, "edit")
				go func() { <-start; _, err := d.Sync(t.Context()); errs <- err }()
			}
			close(start)
			for range 2 {
				if e := <-errs; e != nil {
					t.Fatal(e)
				}
			}
			f, e := peers[0].folderStorage(peers[0].cfg)
			if e != nil {
				t.Fatal(e)
			}
			defer f.close()
			actual, e := readMarker(t.Context(), f)
			if e != nil || actual.Version != 5 || actual.ID != testLineage {
				t.Fatal(actual, e)
			}
			if _, _, e := peers[0].bootstrapRecords(t.Context(), f, actual); e != nil {
				t.Fatal(e)
			}
			for _, d := range peers[:2] {
				d.sync(t)
				for _, name := range []string{"one.md", "two.md"} {
					assertFolderBytes(t, d.Roots.Library, testContent+name, "edit")
				}
			}
			if e = os.WriteFile(filepath.Join(dir, "objects", actual.MappingDigest), []byte("tampered"), 0600); e != nil {
				t.Fatal(e)
			}
			if _, e = peers[0].Sync(context.Background()); !errors.Is(e, errObjectMismatch) {
				t.Fatal("invalid mapping accepted", e)
			}
		})
	}
}
