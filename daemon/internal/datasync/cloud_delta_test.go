package datasync

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/cloudsync"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestThreePlatformCloudOutboxRestartAndWake(t *testing.T) {
	ctx := t.Context()
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	const token = "test-only"
	handler := &cloudsync.Handler{Root: root, Token: token}
	var fail, delta atomic.Bool
	var puts, gets, heads atomic.Int32
	wait := make(chan struct{}, 1)
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		q := r.URL.Query()
		if q.Get("after") != "" && q.Get("after") != "0" {
			delta.Store(true)
		}
		if q.Get("wait") == "1" {
			select {
			case wait <- struct{}{}:
			default:
			}
		}
		if strings.Contains(r.URL.Path, "/objects/") {
			if r.Method == "PUT" {
				puts.Add(1)
				if fail.Swap(false) {
					w.WriteHeader(503)
					return
				}
			} else if strings.HasSuffix(r.URL.Path, sum([]byte("first"))) {
				gets.Add(1)
			}
		}
		if strings.Contains(r.URL.Path, "/devices/") && r.Method == "GET" {
			heads.Add(1)
		}
		handler.ServeHTTP(w, r)
	}))
	defer srv.Close()
	settings := Settings{Kind: "cloud", URL: srv.URL, User: "owner", Pass: new(token), Folder: "notes", Auto: true}
	d := newDevice(t)
	dbPath := filepath.Join(d.Roots.Library, "library.db")
	db, err := store.Open(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	defer func() { db.Close() }()
	d.Cloud = db
	awaitSwitch(t, d.Service, settings)
	target := d.cfg.targetID()
	const note = "library/" + testContent + "notes/cloud.md"
	d.write(t, note, "first", time.Hour)
	d.sync(t)
	cursor, _, err := db.CloudReceipt(ctx, testLineage, target)
	if err != nil || cursor == 0 {
		t.Fatal(cursor, err)
	}
	heads.Store(0)
	gets.Store(0)
	puts.Store(0)
	delta.Store(false)
	d.sync(t)
	if !delta.Load() || heads.Load() != 0 || gets.Load() != 0 || puts.Load() != 0 {
		t.Fatal("steady round fetched unchanged data", delta.Load(), heads.Load(), gets.Load(), puts.Load())
	}
	d.write(t, note, "unsent", 0)
	fail.Store(true)
	if _, err = d.Sync(ctx); err == nil {
		t.Fatal("expected failed upload")
	}
	checkQueue := func(want int) {
		t.Helper()
		var n int
		err := db.DB.QueryRow("SELECT COUNT(*) FROM device.sync_outbox WHERE library_id=? AND target_id=? AND object_hash=?", testLineage, target, sum([]byte("unsent"))).Scan(&n)
		if err != nil || n != want {
			t.Fatal("outbox", err, n, want)
		}
	}
	checkQueue(1)
	if err = db.Close(); err != nil {
		t.Fatal(err)
	}
	if err = os.Remove(dbPath); err != nil {
		t.Fatal(err)
	}
	db, err = store.Open(dbPath)
	if err != nil {
		t.Fatal(err)
	}
	checkQueue(1)
	if n, _, err := db.CloudReceipt(ctx, testLineage, target); n != cursor || err != nil {
		t.Fatal("ack before publication", n, cursor, err)
	}
	d.Service = &Service{Roots: d.Roots, Seal: d.Seal, Unseal: d.Unseal, Cloud: db}
	puts.Store(0)
	d.sync(t)
	if puts.Load() != 1 {
		t.Fatal("retry included stale object", puts.Load())
	}
	checkQueue(0)
	if n, _, err := db.CloudReceipt(ctx, testLineage, target); err != nil || n <= cursor {
		t.Fatal("lost receipt", n, err)
	}
	peer := newDevice(t)
	awaitSwitch(t, peer.Service, settings)
	peer.sync(t)
	if peer.read(note) != "unsent" {
		t.Fatal("missing retry")
	}
	d.sync(t)
	wake, stop := context.WithTimeout(ctx, 10*time.Second)
	defer stop()
	woke := make(chan bool, 1)
	go func() { woke <- d.waitCloud(wake) }()
	select {
	case <-wait:
	case <-wake.Done():
		t.Fatal("no subscription")
	}
	select {
	case <-woke:
		t.Fatal("false wake")
	case <-time.After(25 * time.Millisecond):
	}
	peer.write(t, note, "peer edit", 0)
	peer.sync(t)
	if !<-woke {
		t.Fatal("no peer wake")
	}
	heads.Store(0)
	if d.runAutomaticSync(ctx, nil) || d.read(note) != "peer edit" || heads.Load() != 1 {
		t.Fatal("not a single-head delta", heads.Load(), d.read(note))
	}
	settings.User = "another"
	awaitSwitch(t, d.Service, settings)
	if n, _, err := db.CloudReceipt(ctx, testLineage, d.cfg.targetID()); err != nil || n != 0 {
		t.Fatal("cross-account receipt", n, err)
	}
	d.sync(t)
	settings.User = "owner"
	awaitSwitch(t, d.Service, settings)
	d.sync(t)
	if d.read(note) != "peer edit" {
		t.Fatal("A to B to A lost edit")
	}
}

func TestCloudCASAndChangeRecovery(t *testing.T) {
	ctx := t.Context()
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	owner := &Service{}
	var server *httptest.Server
	start := func() *CloudTransport {
		server = httptest.NewServer(&cloudsync.Handler{Root: root, Token: "test"})
		t.Cleanup(server.Close)
		storage, err := owner.cloudStorage(config{URL: server.URL + "/", User: "a"}, "test")
		if err != nil {
			t.Fatal(err)
		}
		return storage.Transport.(*CloudTransport)
	}
	f := start()
	const name = "devices/aa.json"
	if err := f.create(ctx, name, []byte("{}")); err != nil {
		t.Fatal(err)
	}
	initial, err := f.changes(ctx, 0, false)
	if err != nil || initial.Cursor == 0 || initial.Heads[name] != cloudTag([]byte("{}")) {
		t.Fatal(initial, err)
	}
	old := f.revisions[name]
	if err := f.put(ctx, name, bytes.NewBufferString("{\"n\":1}")); err != nil {
		t.Fatal(err)
	}
	f.revisions[name] = old
	if err := f.put(ctx, name, bytes.NewBufferString("{}")); !errors.Is(err, ErrChanged) {
		t.Fatal("stale CAS", err)
	}
	server.Close()
	f = start()
	delta, err := f.changes(ctx, initial.Cursor, false)
	if err != nil || delta.Cursor <= initial.Cursor || len(delta.Heads) != 1 {
		t.Fatal(delta, err)
	}
	if err := f.create(ctx, "objects/"+sum([]byte("other")), []byte("mismatch")); err == nil {
		t.Fatal("wrong hash accepted")
	}
	f.token = "different"
	if _, err = f.changes(ctx, 0, false); err == nil {
		t.Fatal("bad token accepted")
	}
}

func TestCloudUnknownEnvelopeAndStaleWake(t *testing.T) {
	watching, release := make(chan struct{}), make(chan struct{})
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Query().Get("wait") == "1" {
			close(watching)
			select {
			case <-release:
			case <-r.Context().Done():
				return
			}
			fmt.Fprint(w, `{"version":1,"cursor":4,"heads":{},"envelope":null}`)
		} else {
			fmt.Fprint(w, `{"version":1,"cursor":4,"heads":{},"envelope":{"version":2}}`)
		}
	}))
	defer srv.Close()
	d := newDevice(t)
	d.cfg = config{Kind: "cloud", URL: srv.URL + "/", User: "a", Pass: "sealed:test", FullLibrary: true, Auto: true}
	d.loaded = true
	d.cloudTarget = d.cfg.targetID()
	d.lastPoll = time.Now()
	f, err := d.folderStorage(d.cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer f.close()
	if _, err = f.Transport.(*CloudTransport).changes(t.Context(), 0, false); err == nil {
		t.Fatal("accepted unknown envelope")
	}
	ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
	defer cancel()
	done := make(chan bool, 1)
	go func() { done <- d.waitCloud(ctx) }()
	select {
	case <-watching:
	case <-ctx.Done():
		t.Fatal("no watch")
	}
	d.mu.Lock()
	d.epoch++
	d.mu.Unlock()
	close(release)
	if <-done || d.lastPoll.IsZero() {
		t.Fatal("stale callback scheduled a sync")
	}
}
