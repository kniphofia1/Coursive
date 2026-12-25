package datasync

import (
	"context"
	"net/http"
	"net/http/httptest"
	"os"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/cloudsync"
)

func TestPinnedWakeInstallsOnlyVerifiedAppendsBeforeReconcile(t *testing.T) {
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	tls, pin, err := cloudsync.Identity(root)
	if err != nil {
		t.Fatal(err)
	}
	const token = "local-test-credential"
	waiting := make(chan struct{}, 1)
	handler := &cloudsync.Handler{Root: root, Token: token}
	server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Query().Get("inline") == "1" {
			select {
			case waiting <- struct{}{}:
			default:
			}
		}
		handler.ServeHTTP(w, r)
	}))
	server.TLS = tls
	server.StartTLS()
	defer server.Close()
	settings := Settings{Kind: "cloud", URL: server.URL, TLSPin: pin, User: "owner", Pass: new(token), Folder: "Study", Auto: true}
	a, b := newDevice(t), newDevice(t)
	writeTestBoard(t, a.Roots.Library)
	awaitSwitch(t, a.Service, settings)
	a.sync(t)
	awaitSwitch(t, b.Service, settings)
	b.sync(t)
	a.sync(t)
	b.sync(t)
	before := b.cloudCursor
	body := `{"schemaVersion":1,"parents":[],"parts":{}}`
	key := "library/" + testBoard + "/study-parts/changes/" + sum([]byte(body)) + ".json"
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	f, err := b.folderStorage(b.cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer f.close()
	// Exercise a held request, as well as a waiter that arrives after commit.
	result := make(chan cloudDelta, 1)
	go func() {
		delta, _ := f.Transport.(*CloudTransport).changes(ctx, before, true)
		result <- delta
	}()
	select {
	case <-waiting:
	case <-ctx.Done():
		t.Fatal("no inline waiter")
	}
	a.write(t, key, body, 0)
	a.sync(t)
	delta := <-result
	if delta.Inline == nil {
		t.Fatal("held request lost its append on wake")
	}
	patch := delta.Inline
	h := sum([]byte(body))
	patch.Objects[h][0] ^= 1
	b.receiveAppend(ctx, delta, b.epoch, before, b.cfg.targetID())
	if b.read(key) != "<missing>" {
		t.Fatal("corrupt body installed")
	}
	patch.Objects[h][0] ^= 1
	b.receiveAppend(ctx, delta, b.epoch+1, before, b.cfg.targetID())
	if b.read(key) != "<missing>" {
		t.Fatal("stale generation installed")
	}
	// A file committed after the last receipt must never be replaced.
	b.write(t, key, "existing", 0)
	b.receiveAppend(ctx, delta, b.epoch, before, b.cfg.targetID())
	if b.read(key) != "existing" {
		t.Fatal("overwrote concurrent bytes")
	}
	dest, _ := b.Roots.Abs(key)
	if err := os.Remove(dest); err != nil {
		t.Fatal(err)
	}
	old := delta.Heads[patch.Name]
	delta.Heads[patch.Name] = "wrong"
	b.receiveAppend(ctx, delta, b.epoch, before, b.cfg.targetID())
	if b.read(key) != "<missing>" {
		t.Fatal("uncommitted body installed")
	}
	delta.Heads[patch.Name] = old
	seen := false
	b.Changed = func(_ context.Context, s RefreshScope) RefreshScope {
		seen = s.Canvases && !s.Library && len(b.IndexChanges()) == 1
		return RefreshScope{}
	}
	if !b.waitCloud(ctx) || b.read(key) != body || !seen {
		t.Fatal("missed early verified refresh", seen, b.read(key), b.Status().Configured)
	}
	if b.cloudCursor != before {
		t.Fatal("advanced cursor before reconciliation")
	}
	b.sync(t)
	if b.cloudCursor <= before || b.read(key) != body {
		t.Fatal("failed to reconcile append")
	}
	b.write(t, key, "local edit", 0)
	b.receiveAppend(ctx, delta, b.epoch, before, b.cfg.targetID())
	if b.read(key) != "local edit" {
		t.Fatal("overwrote concurrent change")
	}
}
