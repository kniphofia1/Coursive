package agent

import (
	"context"
	"net/http"
	"net/http/httptest"
	"net/http/httputil"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"sync/atomic"
	"testing"
	"time"
)

func waitState(t *testing.T, s *Supervisor, want string) Status {
	t.Helper()
	deadline := time.Now().Add(10 * time.Second)
	for time.Now().Before(deadline) {
		if st := s.Status(); st.State == want {
			return st
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("state %q, want %q", s.Status().State, want)
	return Status{}
}

func TestSupervisorWaitsForNodeAndRestarts(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("shell script stands in for node")
	}
	dir := t.TempDir()
	script := filepath.Join(dir, "host.mjs")
	os.WriteFile(script, []byte("// host"), 0o644)
	node := filepath.Join(dir, "node")
	// Each start reports a new port so a restart is visible.
	os.WriteFile(node, []byte("#!/bin/sh\nn=$(cat \"$0.count\" 2>/dev/null || echo 4000)\necho $((n+1)) > \"$0.count\"\necho \"AGENT_READY $((n+1))\"\nexec sleep 30\n"), 0o755)

	s := &Supervisor{Script: script}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	done := make(chan struct{})
	go func() { s.Run(ctx); close(done) }()

	if st := waitState(t, s, "disabled"); st.Error == "" {
		t.Fatal("disabled without a reason")
	}
	s.Restart(node)
	first := waitState(t, s, "ready").Port
	s.Restart("")
	deadline := time.Now().Add(10 * time.Second)
	for s.Status().Port == first || s.Status().State != "ready" {
		if time.Now().After(deadline) {
			t.Fatalf("not restarted: %+v", s.Status())
		}
		time.Sleep(20 * time.Millisecond)
	}
	cancel()
	select {
	case <-done:
	case <-time.After(10 * time.Second):
		t.Fatal("Run did not stop")
	}
}

func TestColdRunForwarding(t *testing.T) {
	for _, tc := range []struct {
		path, result string
		forwards     int32
	}{
		{"/agent/desk/runs", "ready", 1},
		{"/agent/canvas/runs", "ready", 1},
		{"/agent/desk/runs", "crashed", 0},
		{"/agent/canvas/runs", "cancel", 0},
	} {
		t.Run(tc.path+"/"+tc.result, func(t *testing.T) {
			var calls atomic.Int32
			host := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) { calls.Add(1); w.WriteHeader(201) }))
			defer host.Close()
			target, err := url.Parse(host.URL)
			if err != nil {
				t.Fatal(err)
			}
			s := &Supervisor{}
			s.set(Status{State: "starting"})
			ctx, cancel := context.WithCancel(context.Background())
			defer cancel()
			res := httptest.NewRecorder()
			done := make(chan struct{})
			go func() { s.ServeHTTP(res, httptest.NewRequest("POST", tc.path, nil).WithContext(ctx)); close(done) }()
			select {
			case <-done:
				t.Fatal("run returned during startup")
			case <-time.After(15 * time.Millisecond):
			}
			switch tc.result {
			case "ready":
				s.publish(Status{State: "ready"}, httputil.NewSingleHostReverseProxy(target))
			case "crashed":
				s.set(Status{State: "crashed"})
			case "cancel":
				cancel()
			}
			select {
			case <-done:
			case <-time.After(time.Second):
				t.Fatal("request did not finish")
			}
			if calls.Load() != tc.forwards || (tc.result == "ready" && res.Code != 201) || (tc.result == "crashed" && res.Code != 503) {
				t.Fatalf("calls=%d HTTP=%d", calls.Load(), res.Code)
			}
		})
	}
}

func TestColdStartWaitEndsWhenHostNeverBecomesReady(t *testing.T) {
	t.Parallel()
	s := &Supervisor{}
	s.set(Status{State: "starting"})
	res := httptest.NewRecorder()
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	s.ServeHTTP(res, httptest.NewRequest("POST", "/agent/desk/runs", nil).WithContext(ctx))
	if res.Code != http.StatusServiceUnavailable || ctx.Err() != nil {
		t.Fatalf("expected bounded startup failure before client timeout, got HTTP %d (%v)", res.Code, ctx.Err())
	}
}

func TestSupervisorReportsEarlyExitWithoutTimeout(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("shell script stands in for node")
	}
	dir := t.TempDir()
	script := filepath.Join(dir, "host.mjs")
	os.WriteFile(script, []byte("// host"), 0o644)
	node := filepath.Join(dir, "node")
	os.WriteFile(node, []byte("#!/bin/sh\necho 'missing builtin skill' >&2\nexit 1\n"), 0o755)

	s := &Supervisor{Node: node, Script: script}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	done := make(chan struct{})
	go func() { s.Run(ctx); close(done) }()

	deadline := time.Now().Add(3 * time.Second)
	for time.Now().Before(deadline) {
		if st := s.Status(); st.State == "crashed" {
			found := false
			for _, line := range s.Logs() {
				if line == "missing builtin skill" {
					found = true
					break
				}
			}
			if !found {
				t.Fatalf("missing stderr in logs: %v", s.Logs())
			}
			cancel()
			<-done
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("expected early crash within 3s, still %+v", s.Status())
}
