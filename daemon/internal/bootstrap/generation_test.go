package bootstrap

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/events"
	"github.com/walkerkiller/coursive/daemon/internal/testfixture/v4"
)

func TestRuntimeGenerationDrain(t *testing.T) {
	var slot RuntimeSlot
	g := newGeneration(t.Context(), 1)
	started, worker, request, closed := make(chan struct{}), make(chan struct{}), make(chan struct{}), make(chan struct{})
	var leases atomic.Int32
	g.handler = http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		close(started)
		<-r.Context().Done()
		<-request
	})
	g.Go(func() { <-g.ctx.Done(); <-worker })
	g.closeWith(func() { close(closed) })
	_, release, err := g.folder(func(b string) (string, func(), error) {
		leases.Add(1)
		return b, func() { leases.Add(-1) }, nil
	})("local")
	if err != nil {
		t.Fatal(err)
	}
	slot.install(g)
	go slot.ServeHTTP(httptest.NewRecorder(), httptest.NewRequest("GET", "/api/jobs", nil))
	<-started
	go slot.Drain()
	<-g.ctx.Done()
	if next, _ := slot.Acquire(); next != nil {
		t.Fatal("late request")
	}
	g.Go(func() { t.Error("late worker") })
	for _, finish := range []func(){func() { close(worker) }, func() { close(request) }, release} {
		select {
		case <-closed:
			t.Fatal("premature close")
		case <-time.After(15 * time.Millisecond):
		}
		finish()
	}
	select {
	case <-closed:
	case <-time.After(time.Second):
		t.Fatal("failed to drain")
	}
	release()
	if leases.Load() != 0 {
		t.Fatal("folder lease")
	}
}

func testHost(t *testing.T, root string) *DaemonHost {
	ctx, cancel := context.WithCancel(t.Context())
	h := &DaemonHost{ctx: ctx, root: root, opts: Options{DataDir: t.TempDir()}, token: "local-token", bus: events.New(), base: "http://127.0.0.1:0"}
	t.Cleanup(func() { cancel(); h.wait.Wait(); h.slot.Drain() })
	if err := h.start(); err != nil {
		t.Fatal(err)
	}
	return h
}

func waitStatus(t *testing.T, h *DaemonHost, state string, epoch uint64) Status {
	t.Helper()
	deadline := time.Now().Add(20 * time.Second)
	for {
		s := h.status()
		if s.State == state && s.Epoch == epoch {
			return s
		}
		if s.State == "failed" || time.Now().After(deadline) {
			t.Fatalf("unexpected state %+v", s)
		}
		time.Sleep(time.Millisecond * 10)
	}
}

func TestStartupAndManualSwitch(t *testing.T) {
	root := v4.Build(t)
	h := testHost(t, root)
	server := httptest.NewServer(h.handler())
	defer server.Close()
	call := func(method, path string, body any, want int) Status {
		t.Helper()
		b, _ := json.Marshal(body)
		req, _ := http.NewRequestWithContext(t.Context(), method, server.URL+"/api/"+path, bytes.NewReader(b))
		req.Header.Set("Authorization", "Bearer local-token")
		res, e := http.DefaultClient.Do(req)
		if e != nil {
			t.Fatal(e)
		}
		defer res.Body.Close()
		var s Status
		json.NewDecoder(res.Body).Decode(&s)
		if res.StatusCode != want {
			t.Fatalf("%s: %d, %+v", path, res.StatusCode, s)
		}
		return s
	}
	call("GET", "health", nil, 200)
	first := waitStatus(t, h, "active", 1)
	if first.LibraryID == "" || !first.Verified || !first.Backup {
		t.Fatal(first)
	}
	input := map[string]any{"libraryId": first.LibraryID, "epoch": first.Epoch}
	call("POST", "upgrade/cleanup", input, 409)
	input["confirm"] = true
	cleaned := call("POST", "upgrade/cleanup", input, 200)
	if cleaned.Backup || len(cleaned.Repairs) != 0 {
		t.Fatalf("cleanup left backup/repairs: %+v", cleaned)
	}
	if _, e := os.Stat(root + ".v4.bak"); !os.IsNotExist(e) {
		t.Fatal("retained backup")
	}
	src := v4.Build(t)
	importBody := map[string]string{"source": src}
	call("POST", "upgrade/preflight", importBody, 200)
	cancelled := call("POST", "upgrade/start", importBody, 202)
	waitStatus(t, h, "quiescing", 1)
	call("POST", "upgrade/"+cancelled.Operation+"/quiesced", map[string]bool{"ready": false}, 200)
	if veto := waitStatus(t, h, "active", 1); veto.Error == "" {
		t.Fatal("lost client veto")
	}
	op := call("POST", "upgrade/start", importBody, 202)
	if op.Operation == "" {
		t.Fatal("no operation")
	}
	call("POST", "upgrade/start", importBody, 409)
	waitStatus(t, h, "quiescing", 1)
	call("GET", "health", nil, 200)
	call("GET", "jobs", nil, 200)
	call("POST", "upgrade/wrong/quiesced", nil, 409)
	call("POST", "upgrade/"+op.Operation+"/quiesced", nil, 200)
	s := waitStatus(t, h, "active", 2)
	if !s.Verified || s.Error != "" {
		t.Fatal(s)
	}
	if _, e := os.Stat(root + ".previous-1/library.db"); e != nil {
		t.Fatal(e)
	}
	call("GET", "jobs", nil, 200)
	// Final validation must notice edits made after preflight and reopen the old generation.
	op = call("POST", "upgrade/start", importBody, 202)
	waitStatus(t, h, "quiescing", 2)
	if e := os.WriteFile(filepath.Join(src, "late.md"), []byte("new"), 0600); e != nil {
		t.Fatal(e)
	}
	call("POST", "upgrade/"+op.Operation+"/quiesced", nil, 200)
	if s = waitStatus(t, h, "active", 3); s.Error == "" || s.Stage != "rolled_back" {
		t.Fatal(s)
	}
	call("GET", "jobs", nil, 200)
}

func TestQuiesceTimeout(t *testing.T) {
	h := &DaemonHost{ctx: t.Context(), bus: events.New(), ackTimeout: time.Millisecond}
	old := newGeneration(t.Context(), 1)
	h.slot.install(old)
	defer h.slot.Drain()
	if h.quiesce() || old.ctx.Err() != nil || h.ack != nil {
		t.Fatal("switched without a flush acknowledgement")
	}
	if s := h.status(); s.State != "active" || s.Stage != "rolled_back" {
		t.Fatal("timeout did not publish rollback", s)
	}
}

func TestTwentyLibrarySwitches(t *testing.T) {
	root := v4.Build(t)
	a, b := v4.Build(t), v4.Build(t)
	if err := os.MkdirAll(filepath.Join(b, "notes", "课程 B"), 0700); err != nil {
		t.Fatal(err)
	}
	h := testHost(t, root)
	first := waitStatus(t, h, "active", 1)
	for i := 1; i <= 20; i++ {
		src := []string{a, b}[i%2]
		old, release := h.slot.Acquire()
		if old == nil {
			t.Fatal("no live generation")
		}
		done := make(chan error, 1)
		old.Go(func() {
			<-old.ctx.Done()
			done <- os.WriteFile(filepath.Join(root, "drained"), []byte(fmt.Sprint(i)), 0600)
		})
		release()
		op, e := h.begin(src)
		if e != nil {
			t.Fatal(e)
		}
		if waitStatus(t, h, "quiescing", uint64(i)).Operation != op.Operation {
			t.Fatal("wrong switch")
		}
		h.mu.Lock()
		h.ack <- true
		h.ack = nil
		h.mu.Unlock()
		next := waitStatus(t, h, "active", uint64(i+1))
		if !next.Verified || next.Error != "" || (next.LibraryID == first.LibraryID) != (i%2 == 0) {
			t.Fatalf("round %d: %+v", i, next)
		}
		if e := <-done; e != nil {
			t.Fatal(e)
		}
		if _, err := os.Stat(filepath.Join(root, "drained")); !os.IsNotExist(err) {
			t.Fatal("write leaked into next library")
		}
		retired := root + ".retired"
		if e := os.Rename(root+".previous-1", retired); e != nil {
			t.Fatal(e)
		}
		data, e := os.ReadFile(filepath.Join(retired, "drained"))
		if e != nil || string(data) != fmt.Sprint(i) {
			t.Fatal("lost write", e)
		}
		if e := os.RemoveAll(retired); e != nil {
			t.Fatal(e)
		}
	}
	h.wait.Wait()
	h.slot.Drain()
	reopened := testHost(t, root)
	if s := waitStatus(t, reopened, "active", 1); s.LibraryID != first.LibraryID || !s.Verified {
		t.Fatal(s)
	}
}

func TestCancelledSwitchKeepsGenerationAndRejectsLateAck(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	h := &DaemonHost{ctx: ctx, bus: events.New(), state: Status{Operation: "cancelled", Epoch: 1}}
	old := newGeneration(t.Context(), 1)
	h.slot.install(old)
	defer h.slot.Drain()
	done := make(chan bool, 1)
	go func() { done <- h.quiesce() }()
	waitStatus(t, h, "quiescing", 1)
	cancel()
	if <-done || old.ctx.Err() != nil {
		t.Fatal("cancelled host drained its current library")
	}
	req := httptest.NewRequest(http.MethodPost, "/api/upgrade/cancelled/quiesced", nil)
	req.SetPathValue("id", "cancelled")
	w := httptest.NewRecorder()
	h.confirm(w, req)
	if w.Code != http.StatusConflict {
		t.Fatal("late acknowledgement accepted", w.Code)
	}
}

// A parent with an AfterFunc hook can tear down its registration inline
// when the generation cancels its child context.
type hookParent struct {
	context.Context
	done    chan struct{}
	stopped func()
}

func (p *hookParent) Done() <-chan struct{}        { return p.done }
func (p *hookParent) AfterFunc(func()) func() bool { return func() bool { p.stopped(); return true } }

func TestGenerationCancellationCanReenter(t *testing.T) {
	parent := &hookParent{Context: context.Background(), done: make(chan struct{})}
	g := newGeneration(parent, 1)
	detached, drained := make(chan struct{}), make(chan struct{})
	parent.stopped = func() {
		if g.acquire() {
			g.active.Done()
			t.Error("worker admitted after close")
		}
		close(detached)
	}
	go func() { g.close(); close(drained) }()
	select {
	case <-drained:
		select {
		case <-detached:
		default:
			t.Error("registration retained")
		}
	case <-time.After(2 * time.Second):
		t.Fatal("generation shutdown blocked in cancellation hook")
	}
}
