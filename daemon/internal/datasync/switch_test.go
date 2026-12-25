package datasync

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/cloudsync"
)

func cloudFixture(t *testing.T) Settings {
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { root.Close() })
	const token = "fixture-token"
	server := httptest.NewServer(&cloudsync.Handler{Root: root, Token: token})
	t.Cleanup(server.Close)
	return Settings{Kind: "cloud", URL: server.URL, User: "owner", Pass: new(token), Folder: "Study"}
}
func awaitSwitch(t *testing.T, s *Service, in Settings) Status {
	t.Helper()
	st, err := s.BeginSwitch(t.Context(), in)
	if err != nil || st.Switching == nil {
		t.Fatal(st, err)
	}
	until := time.Now().Add(10 * time.Second)
	for st.Switching.State == "checking" && time.Now().Before(until) {
		time.Sleep(time.Millisecond)
		st = s.Status()
	}
	if st.Switching.State != "connected" {
		t.Fatal(st.Switching)
	}
	return st
}

func TestThreePlatformTwelveSwitches(t *testing.T) {
	const file = "library/" + testContent + "notes/switch.md"
	for _, from := range []string{"off", "folder", "webdav", "cloud"} {
		for _, to := range []string{"off", "folder", "webdav", "cloud"} {
			if from == to {
				continue
			}
			t.Run(from+"-to-"+to, func(t *testing.T) {
				d := newDevice(t)
				targets := map[string]Settings{
					"off":    {Kind: "off"},
					"folder": {Kind: "folder", LocalFolder: t.TempDir()},
					"webdav": {Kind: "webdav", URL: davServer(t).URL + "/dav", User: "me", Pass: new("secret")},
					"cloud":  cloudFixture(t),
				}
				awaitSwitch(t, d.Service, targets[from])
				d.write(t, file, "first", time.Hour)
				if from != "off" {
					d.sync(t)
				}
				d.write(t, file, "offline", 0)
				d.Soon(t.Context())
				awaitSwitch(t, d.Service, targets[to])
				// Restart from persisted configuration, never a carried in-memory service.
				fresh := &Service{Roots: d.Roots, Seal: d.Seal, Unseal: d.Unseal}
				st := fresh.Status()
				if !fresh.cfg.PendingSave || d.read(file) != "offline" || st.Configured != (to != "off") {
					t.Fatal("lost edit", st)
				}
				if to != "off" {
					if st.Kind != to || st.Files != 0 {
						t.Fatal("inherited baseline", st)
					}
					if r, e := fresh.Sync(t.Context()); e != nil || r.Partial || r.Deleted != 0 {
						t.Fatal(r, e)
					}
					peer := newDevice(t)
					awaitSwitch(t, peer.Service, targets[to])
					peer.sync(t)
					if peer.read(file) != "offline" {
						t.Fatal("peer lost change", peer.read(file))
					}
				}
				awaitSwitch(t, fresh, targets[from])
				if from != "off" {
					if r, e := fresh.Sync(t.Context()); e != nil || r.Deleted != 0 || d.read(file) != "offline" {
						t.Fatal(r, e)
					}
				}
			})
		}
	}
}

func TestSwitchReadOnlyAndGeneration(t *testing.T) {
	d := newDevice(t)
	a, b := t.TempDir(), t.TempDir()
	configureTest(t, d.Service, a)
	d.sync(t)
	before := readSyncFile(t, d.path())
	partial := t.TempDir()
	writeFolderTest(t, partial, "objects/x", "stray")
	if _, err := d.Configure(t.Context(), Settings{Kind: "folder", LocalFolder: partial}); !errors.Is(err, ErrIncomplete) {
		t.Fatal(err)
	}
	if rows, err := os.ReadDir(filepath.Join(partial, "objects")); err != nil || len(rows) != 1 {
		t.Fatal(rows, err)
	}
	alien := t.TempDir()
	writeFolderTest(t, alien, "library.json", fmt.Sprintf(`{"format":"coursive-folder","version":5,"id":"%s","migrationEpoch":1,"mappingDigest":"%s","bootstrapManifest":"%s"}`, strings.Repeat("b", 32), sum(nil), sum(nil)))
	if _, err := d.Configure(t.Context(), Settings{Kind: "folder", LocalFolder: alien}); !errors.Is(err, errLineage) {
		t.Fatal(err)
	}
	if rows, err := os.ReadDir(alien); err != nil || len(rows) != 1 {
		t.Fatal(rows, err)
	}
	if !bytes.Equal(before, readSyncFile(t, d.path())) {
		t.Fatal("failed probe changed original")
	}
	entered := make(chan struct{}, 1)
	wait := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		select {
		case entered <- struct{}{}:
		default:
		}
		io.Copy(io.Discard, r.Body)
		select {
		case <-r.Context().Done():
		case <-time.After(5 * time.Second):
		}
	}))
	defer wait.Close()
	start := time.Now()
	st, err := d.BeginSwitch(t.Context(), Settings{Kind: "webdav", URL: wait.URL})
	if err != nil || time.Since(start) >= 200*time.Millisecond {
		t.Fatal(err, time.Since(start))
	}
	select {
	case <-entered:
	case <-time.After(3 * time.Second):
		t.Fatal("no probe")
	}
	start = time.Now()
	if err = d.WithLibraryWrite(func() error { d.write(t, "library/"+testContent+"notes/local.md", "edit", 0); return nil }); err != nil || time.Since(start) >= 200*time.Millisecond {
		t.Fatal(err, time.Since(start))
	}
	if d.CancelSwitch(st.Switching.Generation).Switching.State != "cancelled" {
		t.Fatal("cancel lost")
	}
	if d.Status().LocalFolder != a {
		t.Fatal("cancel replaced destination")
	}
	awaitSwitch(t, d.Service, Settings{Kind: "folder", LocalFolder: b})
	if d.CancelSwitch(st.Switching.Generation).LocalFolder != b {
		t.Fatal("stale cancel")
	}
}

func TestSwitchKillDuringPreflight(t *testing.T) {
	if dir := os.Getenv("COURSIVE_SWITCH_FIXTURE"); dir != "" {
		s := &Service{Roots: Roots{Library: filepath.Join(dir, "Coursive"), Data: filepath.Join(dir, "data")}}
		if _, e := s.BeginSwitch(context.Background(), Settings{Kind: "webdav", URL: os.Getenv("COURSIVE_SWITCH_ENDPOINT")}); e != nil {
			t.Fatal(e)
		}
		time.Sleep(15 * time.Second)
		return
	}
	d := newDevice(t)
	original := t.TempDir()
	configureTest(t, d.Service, original)
	const file = "library/" + testContent + "notes/offline.md"
	d.write(t, file, "durable", 0)
	d.Soon(t.Context())
	started := make(chan struct{}, 1)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		started <- struct{}{}
		io.Copy(io.Discard, r.Body)
		select {
		case <-r.Context().Done():
		case <-time.After(5 * time.Second):
		}
	}))
	defer srv.Close()
	cmd := exec.CommandContext(t.Context(), os.Args[0], "-test.run=^TestSwitchKillDuringPreflight$")
	cmd.Env = append(os.Environ(), "COURSIVE_SWITCH_FIXTURE="+filepath.Dir(d.Roots.Data), "COURSIVE_SWITCH_ENDPOINT="+srv.URL)
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	select {
	case <-started:
	case <-time.After(5 * time.Second):
		cmd.Process.Kill()
		cmd.Wait()
		t.Fatal("child never probed")
	}
	if err := cmd.Process.Kill(); err != nil {
		t.Fatal(err)
	}
	if err := cmd.Wait(); err == nil {
		t.Fatal("child survived kill")
	}
	fresh := &Service{Roots: d.Roots}
	if fresh.Status().LocalFolder != original || !fresh.cfg.PendingSave || d.read(file) != "durable" {
		t.Fatal("lost original")
	}
	if r, err := fresh.Sync(t.Context()); err != nil || r.Deleted != 0 {
		t.Fatal(r, err)
	}
}

func TestSwitchSAFRegrantAndPartialTarget(t *testing.T) {
	d := newDevice(t)
	dir := t.TempDir()
	in := Settings{Kind: "folder", LocalFolder: "content://provider/tree/doc", BridgeURL: tabletBridge(t, dir), BridgeToken: "fixture"}
	awaitSwitch(t, d.Service, in)
	const note = "library/" + testContent + "notes/rebind.md"
	d.write(t, note, "before", time.Hour)
	d.sync(t)
	old := d.cfg.targetID()
	in.BridgeURL = tabletBridge(t, dir)
	in.RestoreBridge = true
	if st, err := d.Configure(t.Context(), in); err != nil || st.Files == 0 || d.cfg.targetID() != old {
		t.Fatal(st, err)
	}
	if err := d.Disconnect(); err != nil {
		t.Fatal(err)
	}
	d.write(t, note, "offline", 0)
	d.Soon(t.Context())
	in.RestoreBridge = false
	awaitSwitch(t, d.Service, in)
	d.sync(t)
	if d.read(note) != "offline" {
		t.Fatal("lost disconnected edit")
	}
	before := readSyncFile(t, d.path())
	remote := t.TempDir()
	peer := newDevice(t)
	configureTest(t, peer.Service, remote)
	peer.write(t, note, "waiting", 0)
	peer.sync(t)
	if err := os.Remove(filepath.Join(remote, "objects", sum([]byte("waiting")))); err != nil {
		t.Fatal(err)
	}
	if _, err := d.Configure(t.Context(), Settings{Kind: "folder", LocalFolder: remote}); !errors.Is(err, ErrIncomplete) {
		t.Fatal(err)
	}
	if !bytes.Equal(before, readSyncFile(t, d.path())) {
		t.Fatal("accepted incomplete target")
	}
}

func TestSwitchDuringTransportRejectsLateCallback(t *testing.T) {
	d := newDevice(t)
	connect(t, d, davServer(t).URL, false)
	const key = "library/" + testContent + "notes/late.md"
	d.write(t, key, "ready", 0)
	d.sync(t)
	entered := make(chan struct{})
	release := make(chan struct{})
	d.HC = &http.Client{Transport: webdavRoundTrip(func(r *http.Request) (*http.Response, error) {
		close(entered)
		<-release
		return nil, errors.New("late")
	})}
	done := make(chan error, 1)
	go func() { _, err := d.Sync(t.Context()); done <- err }()
	select {
	case <-entered:
	case <-time.After(time.Second * 3):
		t.Fatal("not started")
	}
	dest := t.TempDir()
	started := time.Now()
	st, err := d.BeginSwitch(t.Context(), Settings{Kind: "folder", LocalFolder: dest})
	if err != nil || st.Switching.State != "checking" || time.Since(started) >= 200*time.Millisecond {
		t.Fatal(err, st)
	}
	d.write(t, key, "newer", 0)
	d.Soon(t.Context())
	close(release)
	if err = <-done; !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	for until := time.Now().Add(time.Second * 3); d.Status().Switching.State == "checking" && time.Now().Before(until); {
		time.Sleep(time.Millisecond)
	}
	st = d.Status()
	if st.LocalFolder != dest || st.Last != nil || !d.cfg.PendingSave || d.read(key) != "newer" {
		t.Fatal(st)
	}
	d.sync(t)
}
