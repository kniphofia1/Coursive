package datasync

import (
	"context"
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

func TestPinnedHeadHintRequiresCurrentRevisionAndTarget(t *testing.T) {
	for _, tc := range []struct{ target, head string }{{"other", "hint"}, {"target", "newer"}, {"target", ""}} {
		s := Service{cloudTarget: "target", cloudHint: verifiedHead{"name", []byte("hint")}}
		f := CloudTransport{round: &cloudRound{target: tc.target, heads: map[string][]byte{}}, revisions: map[string]string{}}
		if tc.head != "" {
			f.revisions["name"] = cloudTag([]byte(tc.head))
		}
		s.reusePinnedRecords(&f, folderMarker{})
		if len(f.round.heads) != 0 || s.cloudHint.body != nil {
			t.Fatal("accepted stale hint", tc)
		}
	}
}

func newAppendHost(t *testing.T) (Settings, <-chan struct{}, *atomic.Int32) {
	t.Helper()
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { root.Close() })
	tls, pin, err := cloudsync.Identity(root)
	if err != nil {
		t.Fatal(err)
	}
	const token = "local-test-credential"
	waiting := make(chan struct{}, 1)
	var headGets atomic.Int32
	handler := &cloudsync.Handler{Root: root, Token: token}
	server := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Query().Get("inline") == "1" {
			select {
			case waiting <- struct{}{}:
			default:
			}
		}
		if r.Method == "GET" && strings.Contains(r.URL.Path, "/devices/") {
			headGets.Add(1)
		}
		handler.ServeHTTP(w, r)
	}))
	server.TLS = tls
	server.StartTLS()
	t.Cleanup(server.Close)
	settings := Settings{Kind: "cloud", URL: server.URL, TLSPin: pin, User: "owner", Pass: new(token), Folder: "Study", Auto: true}
	return settings, waiting, &headGets
}

func newAppendPeers(t *testing.T, journal bool) (*device, *device, <-chan struct{}, *atomic.Int32) {
	t.Helper()
	settings, waiting, headGets := newAppendHost(t)
	a, b := newDevice(t), newDevice(t)
	if journal {
		db, err := store.Open(filepath.Join(b.Roots.Library, "library.db"))
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { db.Close() })
		b.Cloud = db
	}
	writeTestBoard(t, a.Roots.Library)
	awaitSwitch(t, a.Service, settings)
	a.sync(t)
	awaitSwitch(t, b.Service, settings)
	b.sync(t)
	a.sync(t)
	b.sync(t)
	return a, b, waiting, headGets
}

func TestConsecutiveCanvasAppendsRefreshBeforeOrdinaryChange(t *testing.T) {
	a, b, waiting, _ := newAppendPeers(t, true)
	before := b.cloudCursor
	ctx, cancel := context.WithTimeout(t.Context(), 8*time.Second)
	defer cancel()
	seen := make(chan struct{}, 3)
	b.Changed = func(_ context.Context, scope RefreshScope) RefreshScope {
		if scope.Canvases && !scope.Library {
			seen <- struct{}{}
		}
		return RefreshScope{}
	}
	wake := make(chan bool, 1)
	go func() { wake <- b.waitCloud(ctx) }()
	for _, body := range []string{`{"schemaVersion":1,"parents":[],"parts":{}}`, `{"schemaVersion":1,"parents":[],"parts":{},"n":1}`} {
		select {
		case <-waiting:
		case <-wake:
			t.Fatal("reconciliation blocked the next append")
		case <-ctx.Done():
			t.Fatal("timeout waiting for subscription")
		}
		key := "library/" + testBoard + "/study-parts/changes/" + sum([]byte(body)) + ".json"
		a.write(t, key, body, 0)
		a.sync(t)
		select {
		case <-seen:
		case <-ctx.Done():
			t.Fatal("missing incremental refresh")
		}
		if b.read(key) != body {
			t.Fatal("missing content")
		}
	}
	a.write(t, "library/"+testContent+"notes/ordinary.md", "reconcile", 0)
	a.sync(t)
	if !<-wake || b.cloudCursor != before {
		t.Fatal("acknowledged unmerged manifests")
	}
	if b.read("library/"+testContent+"notes/ordinary.md") != "<missing>" {
		t.Fatal("premature mutable update")
	}
	b.sync(t)
	if b.read("library/"+testContent+"notes/ordinary.md") != "reconcile" {
		t.Fatal("lost ordinary update")
	}
}

func TestPinnedWakeInstallsOnlyVerifiedAppendsBeforeReconcile(t *testing.T) {
	a, b, waiting, headGets := newAppendPeers(t, false)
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
	seq := appendSequence{epoch: b.epoch, target: b.cfg.targetID(), cursor: before, after: before}
	gap := seq
	gap.after++
	if b.receiveAppend(ctx, delta, &gap) || b.read(key) != "<missing>" {
		t.Fatal("installed an append across a cursor gap")
	}
	patch := delta.Inline
	h := sum([]byte(body))
	patch.Objects[h][0] ^= 1
	b.receiveAppend(ctx, delta, &seq)
	if b.read(key) != "<missing>" {
		t.Fatal("corrupt body installed")
	}
	patch.Objects[h][0] ^= 1
	stale := seq
	stale.epoch++
	b.receiveAppend(ctx, delta, &stale)
	if b.read(key) != "<missing>" {
		t.Fatal("stale generation installed")
	}
	// A file committed after the last receipt must never be replaced.
	b.write(t, key, "existing", 0)
	b.receiveAppend(ctx, delta, &seq)
	if b.read(key) != "existing" {
		t.Fatal("overwrote concurrent bytes")
	}
	dest, _ := b.Roots.Abs(key)
	if err := os.Remove(dest); err != nil {
		t.Fatal(err)
	}
	old := delta.Heads[patch.Name]
	delta.Heads[patch.Name] = "wrong"
	b.receiveAppend(ctx, delta, &seq)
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
	headGets.Store(0)
	b.sync(t)
	// This fixture has no journal. The receiver may fetch its own head.
	if headGets.Load() != 1 {
		t.Fatal("re-fetched a verified append or skipped an unrelated head", headGets.Load())
	}
	if b.cloudCursor <= before || b.read(key) != body {
		t.Fatal("failed to reconcile append")
	}
	b.write(t, key, "local edit", 0)
	b.receiveAppend(ctx, delta, &seq)
	if b.read(key) != "local edit" {
		t.Fatal("overwrote concurrent change")
	}
}

func TestAppendFollowAllowsAFullHostPoll(t *testing.T) {
	a, b, _, _ := newAppendPeers(t, true)
	before := b.cloudCursor
	body := "{}"
	key := "library/" + testBoard + "/study-parts/changes/" + sum([]byte(body)) + ".json"
	a.write(t, key, body, 0)
	a.sync(t)
	f, err := b.folderStorage(b.cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer f.close()
	transport := f.Transport.(*CloudTransport)
	ctx, cancel := context.WithTimeout(t.Context(), 40*time.Second)
	defer cancel()
	delta, err := transport.changes(ctx, before, true)
	if err != nil || delta.Inline == nil {
		t.Fatal("missing append", err)
	}
	var allowance time.Duration
	transport.client.Transport = webdavRoundTrip(func(req *http.Request) (*http.Response, error) {
		if req.URL.Query().Get("wait") != "1" {
			t.Fatal("expected a held change request")
		}
		until, _ := req.Context().Deadline()
		allowance = time.Until(until)
		return nil, context.Canceled
	})
	b.followAppends(ctx, transport, delta, appendSequence{epoch: b.epoch, target: b.cfg.targetID(), cursor: before, after: before})
	if allowance <= 20*time.Second || allowance > 30*time.Second {
		t.Fatalf("follow-up timeout %v must allow the host's 20s poll plus network time", allowance)
	}
	if b.cloudCursor != before || b.read(key) != body {
		t.Fatal("failed poll lost the edit or acknowledged it early")
	}
}

func TestReturnedPartsOnWriterHandoff(t *testing.T) {
	a, b, _, _ := newAppendPeers(t, true)
	ctx, cancel := context.WithTimeout(t.Context(), 8*time.Second)
	defer cancel()
	prior := `{"schemaVersion":1,"parents":[],"parts":{},"n":1}`
	next := `{"schemaVersion":1,"parents":[],"parts":{},"n":2}`
	key := func(v string) string {
		return "library/" + testBoard + "/study-parts/changes/" + sum([]byte(v)) + ".json"
	}
	known, fresh := key(prior), key(next)
	b.write(t, known, prior, 0)
	b.sync(t)
	// Model a verified append received before A published its next head.
	a.write(t, known, prior, 0)
	before := b.cloudCursor
	a.write(t, fresh, next, 0)
	a.sync(t)
	f, err := b.folderStorage(b.cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer f.close()
	d, err := f.Transport.(*CloudTransport).changes(ctx, before, true)

	if err != nil || d.Inline == nil || len(d.Inline.Added) != 2 {
		t.Fatal("expected returned edit mixed with new change", err)
	}
	receive := func() bool {
		seq := appendSequence{epoch: b.epoch, target: b.cfg.targetID(), cursor: before, after: before}
		return b.receiveAppend(ctx, d, &seq)
	}
	dest, ok := b.Roots.Abs(known)
	if !ok {
		t.Fatal("missing path")
	}
	if err := os.Remove(dest); err != nil {
		t.Fatal(err)
	}
	if receive() || b.read(fresh) != "<missing>" || b.read(known) != "<missing>" {
		t.Fatal("resurrected deletion")
	}
	b.write(t, known, next, 0)
	if receive() || b.read(fresh) != "<missing>" || b.read(known) != next {
		t.Fatal("ignored changed bytes")
	}
	b.write(t, known, prior, 0)
	entry := b.cfg.Base[known]
	deleted := entry
	deleted.Deleted = 1
	b.cfg.Base[known] = deleted
	if receive() || b.read(fresh) != "<missing>" {
		t.Fatal("accepted a tombstoned part")
	}
	b.cfg.Base[known] = entry
	st, err := os.Stat(dest)
	if err != nil {
		t.Fatal(err)
	}
	if !receive() || b.read(fresh) != next || b.read(known) != prior || b.cloudCursor != before {
		t.Fatal("writer handoff waited for full reconciliation")
	}
	now, err := os.Stat(dest)
	if err != nil || !os.SameFile(st, now) {
		t.Fatal("replaced the original file")
	}
	b.sync(t)
	if b.cloudCursor <= before || b.read(fresh) != next || b.read(known) != prior {
		t.Fatal("missing final reconciliation")
	}
}

// A and C take turns editing. B is still following the first writer and
// has not published a receipt for either of the two changes it displayed.
func TestThirdReplicaFollowsVerifiedHandoff(t *testing.T) {
	settings, _, _ := newAppendHost(t)
	a, b, c := newDevice(t), newDevice(t), newDevice(t)
	writeTestBoard(t, a.Roots.Library)
	for _, d := range []*device{a, c, b} {
		awaitSwitch(t, d.Service, settings)
		d.sync(t)
	}
	a.sync(t)
	c.sync(t)
	b.sync(t)
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	f, err := b.folderStorage(b.cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer f.close()
	before := b.cloudCursor
	seq := appendSequence{epoch: b.epoch, target: b.cfg.targetID(), cursor: before, after: before}
	read := func() cloudDelta {
		t.Helper()
		d, err := f.Transport.(*CloudTransport).changes(ctx, seq.after, true)
		if err != nil || d.Inline == nil {
			t.Fatal("expected append", err)
		}
		return d
	}
	key := func(v string) string {
		return "library/" + testBoard + "/study-parts/changes/" + sum([]byte(v)) + ".json"
	}
	first := `{"schemaVersion":1,"parents":[],"parts":{},"n":1}`
	second := `{"schemaVersion":1,"parents":[],"parts":{},"n":2}`
	next := `{"schemaVersion":1,"parents":[],"parts":{},"n":3}`
	for _, body := range []string{first, second} {
		a.write(t, key(body), body, 0)
		a.sync(t)
		if !b.receiveAppend(ctx, read(), &seq) || b.read(key(body)) != body {
			t.Fatal("missing first writer edit")
		}
	}
	// C returns A's two parts with its first new change in one head.
	c.write(t, key(next), next, 0)
	c.sync(t)
	delta := read()
	if len(delta.Inline.Added) != 3 {
		t.Fatalf("handoff has %d parts", len(delta.Inline.Added))
	}
	after := seq.after
	reject := func() {
		t.Helper()
		if b.receiveAppend(ctx, delta, &seq) || b.read(key(next)) != "<missing>" || seq.after != after || b.cloudCursor != before {
			t.Fatal("accepted a damaged handoff or advanced its cursor")
		}
	}
	// Even a verified head cannot continue an unrelated
	// sequence or take over a second time within the same subscription.
	prior := seq
	seq.installed = append(seq.installed, testBoard+"/unrelated")
	reject()
	seq = prior
	seq.singleWriter = true
	reject()
	seq = prior
	path, ok := b.Roots.Abs(key(first))
	if !ok {
		t.Fatal("missing first part")
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	reject()
	if b.read(key(first)) != "<missing>" {
		t.Fatal("resurrected deleted part")
	}
	b.write(t, key(first), second, 0)
	reject()
	b.write(t, key(first), first, 0)
	if !b.receiveAppend(ctx, delta, &seq) || b.read(key(next)) != next || seq.after != delta.Cursor || b.cloudCursor != before {
		t.Fatal("third replica waited for a full merge on a verified change of writer")
	}
	if !seq.singleWriter || len(seq.installed) != 0 {
		t.Fatal("expected to follow only the new writer")
	}
	last := `{"schemaVersion":1,"parents":[],"parts":{},"n":4}`
	c.write(t, key(last), last, 0)
	c.sync(t)
	if !b.receiveAppend(ctx, read(), &seq) || b.read(key(last)) != last || b.cloudCursor != before {
		t.Fatal("lost new writer continuity")
	}
	b.sync(t)
	if b.cloudCursor <= before {
		t.Fatal("missing ordinary reconciliation")
	}
	for _, body := range []string{first, second, next, last} {
		if b.read(key(body)) != body {
			t.Fatal("lost an edit during reconciliation")
		}
	}
}
