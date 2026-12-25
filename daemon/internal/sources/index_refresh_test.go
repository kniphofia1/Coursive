package sources

import (
	"context"
	"errors"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"
)

func TestIndexRefreshAllowsInvalidationAndCancellation(t *testing.T) {
	var calls atomic.Int32
	entered, release := make(chan struct{}), make(chan struct{})
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/index.json.sig" {
			w.Write([]byte(jsSig))
			return
		}
		if calls.Add(1) == 1 {
			close(entered)
			<-release
		}
		w.Write([]byte(jsMsg))
	}))
	defer server.Close()
	m := &Market{IndexURL: server.URL + "/index.json", Keys: []string{jsKey}}
	done := make(chan error, 1)
	go func() { _, _, e := m.read(t.Context()); done <- e }()
	<-entered
	forgotten := make(chan struct{})
	go func() { m.Forget(); close(forgotten) }()
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	aborted := make(chan error, 1)
	go func() { _, _, e := m.read(ctx); aborted <- e }()
	select {
	case <-forgotten:
	case <-time.After(2 * time.Second):
		t.Error("Forget blocked behind index I/O")
	}
	select {
	case err := <-aborted:
		if !errors.Is(err, context.Canceled) {
			t.Errorf("cancel returned %v", err)
		}
	case <-time.After(2 * time.Second):
		t.Error("cancel blocked behind index I/O")
	}
	close(release)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	if _, _, err := m.read(t.Context()); err != nil {
		t.Fatal(err)
	}
	if n := calls.Load(); n != 2 {
		t.Fatalf("%d requests, stale cache survived Forget", n)
	}
}
