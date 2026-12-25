package datasync

import (
	"archive/zip"
	"bytes"
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"golang.org/x/net/webdav"
)

type webdavRoundTrip func(*http.Request) (*http.Response, error)

func (f webdavRoundTrip) RoundTrip(req *http.Request) (*http.Response, error) {
	return f(req)
}

func davServer(t *testing.T) *httptest.Server {
	return davServerForAccounts(t, map[string]string{"me": "secret"})
}

func davServerForAccounts(t *testing.T, accounts map[string]string) *httptest.Server {
	files := make(map[string]*webdav.Handler, len(accounts))
	for user := range accounts {
		files[user] = &webdav.Handler{Prefix: "/dav", FileSystem: webdav.NewMemFS(), LockSystem: webdav.NewMemLS()}
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		user, pass, auth := r.BasicAuth()
		if h := files[user]; auth && h != nil && pass == accounts[user] {
			h.ServeHTTP(w, r)
		} else {
			w.WriteHeader(http.StatusUnauthorized)
		}
	}))
	t.Cleanup(srv.Close)
	return srv
}

type device struct {
	*Service
	changedLib, changedData int
}

func newDevice(t *testing.T) *device {
	root := t.TempDir()
	d := &device{}
	d.Service = &Service{
		Roots:  Roots{Library: filepath.Join(root, "Coursive"), Data: filepath.Join(root, "data")},
		App:    "test",
		Seal:   func(s string) (string, error) { return "sealed:" + s, nil },
		Unseal: func(s string) (string, error) { return strings.TrimPrefix(s, "sealed:"), nil },
		Changed: func(_ context.Context, scope RefreshScope) RefreshScope {
			if scope.Library {
				d.changedLib++
			}
			if scope.Assistant {
				d.changedData++
			}
			return RefreshScope{}
		},
	}
	os.MkdirAll(d.Roots.Library, 0o755)
	os.MkdirAll(d.Roots.Data, 0o700)
	initSpace(t, d.Roots.Library)
	return d
}

func (d *device) write(t *testing.T, p, body string, age time.Duration) {
	t.Helper()
	abs, ok := d.Roots.Abs(p)
	if !ok {
		t.Fatalf("%s outside the set", p)
	}
	os.MkdirAll(filepath.Dir(abs), 0o755)
	if err := os.WriteFile(abs, []byte(body), 0o644); err != nil {
		t.Fatal(err)
	}
	mt := time.Now().Add(-age)
	os.Chtimes(abs, mt, mt)
}

func (d *device) read(p string) string {
	abs, _ := d.Roots.Abs(p)
	b, err := os.ReadFile(abs)
	if err != nil {
		return "<missing>"
	}
	return string(b)
}

func (d *device) sync(t *testing.T) Result {
	t.Helper()
	res, err := d.Sync(context.Background())
	if err != nil {
		t.Fatalf("sync: %v (%+v)", err, res)
	}
	return res
}

func connect(t *testing.T, d *device, url string, media bool) {
	t.Helper()
	pass := "secret"
	if _, err := d.Configure(context.Background(), Settings{URL: url + "/dav", User: "me", Pass: &pass, Folder: "Coursive/备份", Video: &media}); err != nil {
		t.Fatal(err)
	}
}

func TestWebDAVSettingsFailurePreservesPendingSyncAndMediaBaseline(t *testing.T) {
	srv := davServer(t)
	d := newDevice(t)
	password := "secret"
	in := Settings{URL: srv.URL + "/dav", User: "me", Pass: &password, Auto: true, Video: new(true)}
	if _, err := d.Configure(t.Context(), in); err != nil {
		t.Fatal(err)
	}
	const media = "library/" + testContent + "courses/course/lecture/video.mp4"
	d.mu.Lock()
	d.cfg.Base = map[string]Entry{media: {}}
	d.mu.Unlock()
	d.Soon(t.Context())
	d.mu.Lock()
	pending := d.pendingSync
	d.mu.Unlock()
	t.Cleanup(func() {
		d.mu.Lock()
		defer d.mu.Unlock()
		d.cancelPendingSyncLocked()
	})
	if pending == nil {
		t.Fatal("missing pending sync")
	}
	if err := os.Rename(d.path(), d.path()+".previous"); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(d.path(), 0700); err != nil {
		t.Fatal(err)
	}
	in.Auto, in.Video, in.Pass = false, new(false), nil
	if _, err := d.Configure(t.Context(), in); !errors.Is(err, errConfigSave) {
		t.Fatalf("WebDAV settings save: %v", err)
	}
	if _, err := d.SetAuto(false); !errors.Is(err, errConfigSave) {
		t.Fatalf("automatic sync settings save: %v", err)
	}
	d.mu.Lock()
	defer d.mu.Unlock()
	if !d.cfg.Auto || !*d.cfg.Video || d.pendingSync != pending || d.pass != password {
		t.Fatal("failed save changed WebDAV settings, credentials or pending sync")
	}
	if _, ok := d.cfg.Base[media]; !ok {
		t.Fatal("failed save discarded the live media baseline")
	}
}

func TestScopeKeepsSecretsAndScratchOut(t *testing.T) {
	r := Roots{Library: "/lib", Data: "/data"}
	for _, p := range []string{
		"library/../x", "library/.cache/1.mp4", "library/library.db", "library/a/video.mp4.part",
		"library/" + testContent + "courses/course/lecture/video.mp4.part.json", "library/" + testContent + "courses/course/lecture/courseware/original.pdf.part.json",
		"data/agent/sessions/1.jsonl", "data/seal.key", "data/session.json", "data/agent/keys.json", "data/agent/auth.json", "data/agent/models.json",
		"data/agent/plugins/x/storage.json", "/etc/passwd", "library//a", "library/a/../../b",
	} {
		if _, ok := r.Abs(p); ok {
			t.Errorf("%s accepted", p)
		}
	}
	for _, p := range []string{"library/" + testContent + "courses/海洋/笔记.md", "library/" + testTranscript("1"), "data/agent/bot/memory/a.md", "data/agent/tasks.json"} {
		if _, ok := r.Abs(p); !ok {
			t.Errorf("%s rejected", p)
		}
	}
}

func TestWebDAVRefreshesLocallyMergedLogEvenWhenUploadIsCanceled(t *testing.T) {
	for _, canceled := range []bool{false, true} {
		name := "uploaded"
		if canceled {
			name = "canceled"
		}
		t.Run(name, func(t *testing.T) {
			url := davServer(t).URL
			a, b := newDevice(t), newDevice(t)
			connect(t, a, url, false)
			connect(t, b, url, false)
			file := "library/" + testTranscript("first")
			const before = "{\"id\":\"first\",\"type\":\"session\"}\n"
			putTranscript(t, a.Roots.Library, "first", before)
			a.sync(t)
			b.sync(t)
			a.write(t, file, before+"{\"id\":\"peer\"}\n", 5*time.Minute)
			b.write(t, file, before+"{\"id\":\"local\"}\n", time.Minute)
			a.sync(t)
			ctx, cancel := context.WithCancel(t.Context())
			defer cancel()
			if canceled {
				b.HC = &http.Client{Transport: webdavRoundTrip(func(req *http.Request) (*http.Response, error) {
					if req.Method == http.MethodPut && strings.Contains(req.URL.Path, "/devices/") {
						cancel()
						return nil, context.Canceled
					}
					return http.DefaultTransport.RoundTrip(req)
				})}
			}
			const want = before + "{\"id\":\"local\"}\n{\"id\":\"peer\"}\n"
			refreshes := 0
			b.Changed = func(ctx context.Context, scope RefreshScope) RefreshScope {
				refreshes++
				if ctx.Err() != nil || !scope.Library || !scope.Assistant || b.read(file) != want {
					t.Errorf("refresh saw the wrong change: scope=%+v err=%v body=%q", scope, ctx.Err(), b.read(file))
				}
				if _, ok := ctx.Deadline(); !ok {
					t.Error("refresh has no deadline")
				}
				return RefreshScope{}
			}
			if _, err := b.Sync(ctx); (canceled && !errors.Is(err, context.Canceled)) || (!canceled && err != nil) {
				t.Fatalf("sync error = %v", err)
			}
			if b.read(file) != want || refreshes != 1 {
				t.Fatalf("local merge = %q, refresh count = %d", b.read(file), refreshes)
			}
		})
	}
}

func TestWebDAVConnectionStaysStableDuringManifestPublication(t *testing.T) {
	url := davServerForAccounts(t, map[string]string{"me": "secret", "other": "other-secret"}).URL
	d := newDevice(t)
	connect(t, d, url, true)
	const note = "library/" + testContent + "notes/local.md"
	d.write(t, note, "local review note", time.Hour)
	started := make(chan struct{}, 1)
	resume := make(chan struct{})
	ctx, cancel := context.WithTimeout(t.Context(), 10*time.Second)
	defer cancel()
	d.HC = &http.Client{Transport: webdavRoundTrip(func(req *http.Request) (*http.Response, error) {
		if req.Method == http.MethodPut && strings.Contains(req.URL.Path, "/devices/") {
			started <- struct{}{}
			select {
			case <-resume:
			case <-req.Context().Done():
				return nil, req.Context().Err()
			}
		}
		return http.DefaultTransport.RoundTrip(req)
	})}
	done := make(chan error, 1)
	go func() {
		_, err := d.Sync(ctx)
		done <- err
	}()
	select {
	case <-started:
	case <-ctx.Done():
		t.Fatal("sync did not reach manifest publication")
	}
	next := Settings{URL: url + "/dav", Folder: "Another collection", User: "me", Video: new(false)}
	if _, err := d.Configure(ctx, next); !errors.Is(err, ErrBusy) {
		t.Errorf("configuration changed during publication: %v", err)
	}
	if err := d.Disconnect(); !errors.Is(err, ErrBusy) {
		t.Errorf("connection disconnected during publication: %v", err)
	}
	close(resume)
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	if st := d.Status(); st.Folder != "Coursive/备份" || !*st.Video || st.Files != 2 || st.Last == nil {
		t.Errorf("finished round attached to the wrong connection: %+v", st)
	}
	unchanged := Settings{URL: url + "/dav/", Folder: "/Coursive/备份/", User: " me ", Video: new(true)}
	if st, err := d.Configure(ctx, unchanged); err != nil || st.Files != 2 || st.Last == nil {
		t.Fatalf("saving the same connection lost its baseline: %+v, %v", st, err)
	}
	st, err := d.Configure(ctx, next)
	if err != nil || st.Folder != next.Folder || *st.Video || st.Files != 0 || st.Last != nil {
		t.Fatalf("connection did not start with a fresh baseline: %+v, %v", st, err)
	}
	if res := d.sync(t); res.Uploaded != 2 {
		t.Fatalf("new collection did not establish its own baseline: %+v", res)
	}
	pass := "other-secret"
	next.User, next.Pass = "other", &pass
	st, err = d.Configure(ctx, next)
	if err != nil || st.User != "other" || st.Files != 0 || st.Last != nil {
		t.Fatalf("account inherited the previous user's baseline: %+v, %v", st, err)
	}
	if err := d.Disconnect(); err != nil || d.Status().Configured {
		t.Fatalf("idle disconnect failed: %v", err)
	}
	if got := d.read(note); got != "local review note" {
		t.Fatalf("disconnect changed the working file: %q", got)
	}
}

func TestWebDAVProtocolSwitchKeepsLocalFiles(t *testing.T) {
	url := davServer(t).URL
	d := newDevice(t)
	pass := "secret"
	ctx := t.Context()
	const note = "library/" + testContent + "courses/pilot/note.md"
	d.write(t, "library/"+testContent+"courses/pilot/course.json", `{"id":"pilot","title":"Review"}`, time.Hour)
	d.write(t, note, "local review note", time.Hour)
	in := Settings{Kind: "folder", URL: url + "/dav", Folder: "Coursive", User: "me", Pass: &pass}
	if _, err := d.Configure(ctx, in); err != nil {
		t.Fatal(err)
	}
	if before := d.sync(t); before.Uploaded == 0 || d.Status().Files == 0 {
		t.Fatalf("folder transport did not establish a baseline: %+v", before)
	}
	in.Kind = "webdav"
	st, err := d.Configure(ctx, in)
	if err != nil {
		t.Fatal(err)
	}
	if st.Files != 3 || st.Last == nil {
		t.Errorf("plain WebDAV lost the folder protocol baseline: %+v", st)
	}
	if after := d.sync(t); after.Deleted != 0 || after.Uploaded != 0 || d.read(note) != "local review note" {
		t.Fatalf("a first sync removed local data after switching protocols: %+v, note=%q", after, d.read(note))
	}
	in.Kind = "folder"
	if st, err := d.Configure(ctx, in); err != nil || st.Files != 3 || st.Last == nil {
		t.Fatalf("folder lost the plain WebDAV status: %+v, %v", st, err)
	}
	if after := d.sync(t); after.Deleted != 0 || d.read(note) != "local review note" {
		t.Fatalf("switching back removed local data: %+v, note=%q", after, d.read(note))
	}
}

func TestRefreshRetryOnlyReopensTheFailedScope(t *testing.T) {
	d := newDevice(t)
	all := RefreshScope{Library: true, Assistant: true}
	want := RefreshScope{Library: true}
	d.Changed = func(_ context.Context, scope RefreshScope) RefreshScope {
		if scope != all {
			t.Fatalf("initial refresh = %+v", scope)
		}
		return want
	}
	if err := d.WithLibraryWrite(func() error {
		if failed := d.refreshFiles(t.Context(), all, syncIndexTimeout); failed != want {
			t.Fatalf("failed scopes = %+v, want %+v", failed, want)
		}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	if err := d.Disconnect(); err != nil {
		t.Fatal(err)
	}
	other := &Service{Roots: Roots{Library: t.TempDir(), Data: d.Roots.Data}}
	other.Changed = func(_ context.Context, scope RefreshScope) RefreshScope {
		t.Fatalf("pending refresh targeted a different library: %+v", scope)
		return RefreshScope{}
	}
	if err := other.WithLibraryWrite(func() error {
		other.refreshFiles(t.Context(), RefreshScope{}, syncIndexTimeout)
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	resumed := &device{Service: &Service{Roots: d.Roots, Seal: d.Seal, Unseal: d.Unseal}}
	connect(t, resumed, davServer(t).URL, false)
	calls := 0
	resumed.Changed = func(_ context.Context, scope RefreshScope) RefreshScope {
		calls++
		if scope != want {
			t.Fatalf("retry reloaded an unaffected reader: %+v", scope)
		}
		return RefreshScope{}
	}
	for i := range 2 {
		if r := resumed.sync(t); r.Downloaded+r.Deleted != 0 || r.Uploaded != 1-i || r.Partial || len(r.Errors) != 0 {
			t.Fatalf("refresh changed a transfer-free WebDAV round: %+v", r)
		}
	}
	if calls != 1 {
		t.Fatalf("expected one retry across independent service instances, got %d", calls)
	}
}

func TestWebDAVSyncBetweenDevices(t *testing.T) {
	srv := davServer(t)
	a, b := newDevice(t), newDevice(t)
	connect(t, a, srv.URL, false)
	connect(t, b, srv.URL, false)

	a.write(t, "library/"+testContent+"notes/一.md", "first", time.Hour)
	a.write(t, "library/"+testContent+"notes/二.md", "second", time.Hour)
	a.write(t, "library/"+testContent+"courses/c/l/video.mp4", "big", time.Hour)
	putTranscript(t, a.Roots.Library, "s1", "{\"type\":\"session\",\"id\":\"s1\"}\n")
	os.MkdirAll(filepath.Join(a.Roots.Library, ".cache"), 0o755)
	os.WriteFile(filepath.Join(a.Roots.Library, ".cache", "x.mp3"), []byte("scratch"), 0o644)
	if res := a.sync(t); res.Uploaded != 5 {
		t.Fatalf("first upload = %+v", res)
	}
	if res := b.sync(t); res.Downloaded != 4 || b.changedLib != 1 || b.changedData != 1 {
		t.Fatalf("first download = %+v lib=%d data=%d", res, b.changedLib, b.changedData)
	}
	if b.read("library/"+testContent+"notes/一.md") != "first" || b.read("library/"+testContent+"courses/c/l/video.mp4") != "<missing>" {
		t.Fatal("files did not arrive, or media came without asking")
	}
	if res := b.sync(t); res.Uploaded+res.Downloaded+res.Deleted != 0 {
		t.Fatalf("idle sync changed things: %+v", res)
	}

	// An edit and a deletion on b reach a; the deleted file goes to the trash.
	b.write(t, "library/"+testContent+"notes/一.md", "edited on b", 0)
	os.Remove(filepath.Join(b.Roots.Library, testContent+"notes", "二.md"))
	b.sync(t)
	a.sync(t)
	if a.read("library/"+testContent+"notes/一.md") != "edited on b" || a.read("library/"+testContent+"notes/二.md") != "<missing>" {
		t.Fatalf("a = %q, %q", a.read("library/"+testContent+"notes/一.md"), a.read("library/"+testContent+"notes/二.md"))
	}
	trash, _ := filepath.Glob(filepath.Join(a.Roots.Library, TrashDir, "*", "library", testContent+"notes", "二.md"))
	if len(trash) != 1 {
		t.Fatal("deleted file not kept in the trash")
	}

	// Both edit: the newer edit wins and the other is kept aside.
	a.write(t, "library/"+testContent+"notes/一.md", "older edit on a", 10*time.Minute)
	b.write(t, "library/"+testContent+"notes/一.md", "newer edit on b", time.Minute)
	a.sync(t)
	res := b.sync(t)
	if res.ConflictDir != "" {
		t.Fatalf("unexpected conflict copy: %+v", res)
	}
	a.sync(t)
	if a.read("library/"+testContent+"notes/一.md") != "newer edit on b" {
		t.Fatalf("a kept %q", a.read("library/"+testContent+"notes/一.md"))
	}

	// Logs changed on both sides keep every line.
	a.write(t, "data/agent/usage.jsonl", "{\"a\":1}\n", time.Hour)
	a.sync(t)
	b.sync(t)
	a.write(t, "data/agent/usage.jsonl", "{\"a\":1}\n{\"a\":2}\n", 0)
	b.write(t, "data/agent/usage.jsonl", "{\"a\":1}\n{\"b\":1}\n", 0)
	a.sync(t)
	b.sync(t)
	a.sync(t)
	for _, d := range []*device{a, b} {
		if got := d.read("data/agent/usage.jsonl"); got != "{\"a\":1}\n{\"b\":1}\n{\"a\":2}\n" && got != "{\"a\":1}\n{\"a\":2}\n{\"b\":1}\n" {
			t.Fatalf("merged log = %q", got)
		}
	}
}

func TestWebDAVWrongPassword(t *testing.T) {
	srv := davServer(t)
	d := newDevice(t)
	bad := "nope"
	_, err := d.Configure(context.Background(), Settings{URL: srv.URL, User: "me", Pass: &bad})
	if err == nil || !strings.Contains(err.Error(), "密码") {
		t.Fatalf("err = %v", err)
	}
	if d.Status().Configured {
		t.Fatal("a rejected account was saved")
	}
}

// Servers that check the create permission first answer 403 to MKCOL of
// a folder that is already there; a 403 says what was refused.
func TestWebDAVForbiddenFolders(t *testing.T) {
	ctx := context.Background()
	fs := webdav.NewMemFS()
	fs.Mkdir(ctx, "/a", 0o755)
	fs.Mkdir(ctx, "/a/b", 0o755)
	h := &webdav.Handler{FileSystem: fs, LockSystem: webdav.NewMemLS()}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == "MKCOL" {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		h.ServeHTTP(w, r)
	}))
	defer srv.Close()
	base, _ := url.Parse(srv.URL + "/")
	c := &Client{Base: base}
	if err := c.MkdirAll(ctx, "a/b"); err != nil {
		t.Fatalf("existing folders: %v", err)
	}
	if err := c.MkdirAll(ctx, "a/c"); err == nil || !strings.Contains(err.Error(), "新建文件夹 a/c") {
		t.Fatalf("missing folder: %v", err)
	}
}

// Some servers answer 403 for a file whose folder is missing, and a read-only
// account is refused when connecting, not on the first sync.
func TestWebDAVForbiddenWrites(t *testing.T) {
	ctx := context.Background()
	readOnly := false
	h := &webdav.Handler{FileSystem: webdav.NewMemFS(), LockSystem: webdav.NewMemLS()}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodPut {
			if _, err := h.FileSystem.Stat(ctx, r.URL.Path[:strings.LastIndex(r.URL.Path, "/")+1]); err != nil || readOnly {
				w.WriteHeader(http.StatusForbidden)
				return
			}
		}
		h.ServeHTTP(w, r)
	}))
	defer srv.Close()
	base, _ := url.Parse(srv.URL + "/")
	if _, err := (&Client{Base: base}).Put(ctx, "state/library.json", func() (io.ReadCloser, int64, error) {
		return io.NopCloser(strings.NewReader("{}")), 2, nil
	}, ""); err != nil {
		t.Fatalf("put into a missing folder: %v", err)
	}
	readOnly = true
	d := newDevice(t)
	if _, err := d.Configure(ctx, Settings{URL: srv.URL, Folder: "Coursive"}); err == nil || !strings.Contains(err.Error(), "上传 objects/write-check") {
		t.Fatalf("read-only account: %v", err)
	}
}

func TestWebDAVCloudflareBlock(t *testing.T) {
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Server", "cloudflare")
		w.Header().Set("Content-Type", "text/html; charset=UTF-8")
		w.WriteHeader(http.StatusForbidden)
	}))
	defer srv.Close()
	base, _ := url.Parse(srv.URL + "/")
	_, _, err := (&Client{Base: base}).Get(context.Background(), "manifest.json")
	if err == nil || !strings.Contains(err.Error(), "Cloudflare") || !strings.Contains(err.Error(), "下载 manifest.json") {
		t.Fatalf("err %v", err)
	}
}

func TestWebDAVStateMerges(t *testing.T) {
	srv := davServer(t)
	a, b := newDevice(t), newDevice(t)
	var got []string
	a.State = func(context.Context) ([]byte, error) { return []byte(`{"from":"a"}`), nil }
	a.MergeState = func(_ context.Context, b []byte) (bool, error) { return false, nil }
	b.State = func(context.Context) ([]byte, error) { return []byte(`{"from":"b"}`), nil }
	b.MergeState = func(_ context.Context, in []byte) (bool, error) { got = append(got, string(in)); return true, nil }
	connect(t, a, srv.URL, false)
	connect(t, b, srv.URL, false)
	a.sync(t)
	b.sync(t)
	if len(got) != 1 || got[0] != `{"from":"a"}` || b.changedLib != 1 {
		t.Fatalf("b merged %q (lib changes %d)", got, b.changedLib)
	}
}

func TestBackupRoundTrip(t *testing.T) {
	ctx := context.Background()
	a, b := newDevice(t), newDevice(t)
	a.write(t, "library/"+testContent+"notes/n.md", "note", time.Hour)
	a.write(t, "library/"+testContent+"courses/c/l/slides/0001.jpg", "jpg", time.Hour)
	a.write(t, "library/"+testContent+"courses/c/l/video.mp4", "video", time.Hour)
	a.write(t, "data/agent/tasks.json", "[]", time.Hour)
	os.WriteFile(filepath.Join(a.Roots.Data, "seal.key"), []byte("k"), 0o600)
	var merged string
	a.State = func(context.Context) ([]byte, error) { return []byte(`{"playback":{}}`), nil }
	b.MergeState = func(_ context.Context, in []byte) (bool, error) { merged = string(in); return true, nil }

	if e := a.Estimate(); e.Files != 4 || e.MediaFiles != 1 {
		t.Fatalf("estimate = %+v", e)
	}
	var buf bytes.Buffer
	if err := a.Export(ctx, &buf, false); err != nil {
		t.Fatal(err)
	}
	zr, _ := zip.NewReader(bytes.NewReader(buf.Bytes()), int64(buf.Len()))
	for _, f := range zr.File {
		if strings.Contains(f.Name, "seal.key") || strings.HasSuffix(f.Name, ".mp4") {
			t.Fatalf("backup contains %s", f.Name)
		}
	}

	b.write(t, "library/"+testContent+"notes/n.md", "newer here", 0)
	pv, err := b.Receive(ctx, bytes.NewReader(buf.Bytes()))
	if err != nil {
		t.Fatal(err)
	}
	if pv.Files != 4 || pv.New != 2 || pv.Older != 1 || !pv.State {
		t.Fatalf("preview = %+v", pv)
	}
	res, err := b.Restore(ctx, pv.ID, "merge")
	if err != nil {
		t.Fatal(err)
	}
	if res.Written != 2 || res.Kept != 2 || b.read("library/"+testContent+"notes/n.md") != "newer here" || merged == "" {
		t.Fatalf("merge restore = %+v, note %q, state %q", res, b.read("library/"+testContent+"notes/n.md"), merged)
	}
	if b.read("data/agent/tasks.json") != "[]" || b.changedData != 1 {
		t.Fatal("assistant data not restored")
	}

	pv, _ = b.Receive(ctx, bytes.NewReader(buf.Bytes()))
	res, err = b.Restore(ctx, pv.ID, "overwrite")
	if err != nil || b.read("library/"+testContent+"notes/n.md") != "note" || res.Conflict == "" {
		t.Fatalf("overwrite restore = %+v, %v", res, err)
	}
	if kept, _ := os.ReadFile(filepath.Join(res.Conflict, testContent+"notes", "n.md")); string(kept) != "newer here" {
		t.Fatalf("replaced newer file not kept: %q", kept)
	}
}

func TestRestoreRejectsEscapingPaths(t *testing.T) {
	ctx := context.Background()
	d := newDevice(t)
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	w, _ := zw.Create(manifestName)
	w.Write([]byte(`{"format":"coursive-backup","version":1}`))
	for _, name := range []string{"library/../../evil.txt", "data/agent/sessions/1.jsonl", "data/seal.key", "data/agent/keys.json", "library/" + testContent + "ok.md"} {
		w, _ := zw.Create(name)
		w.Write([]byte("x"))
	}
	zw.Close()
	pv, err := d.Receive(ctx, &buf)
	if err != nil {
		t.Fatal(err)
	}
	if pv.Files != 1 || pv.Skipped != 4 {
		t.Fatalf("preview = %+v", pv)
	}
	if _, err := d.Restore(ctx, pv.ID, "overwrite"); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(filepath.Dir(d.Roots.Library), "evil.txt")); err == nil {
		t.Fatal("zip slip")
	}
	for _, rel := range []string{"seal.key", "agent/keys.json", "agent/sessions/1.jsonl"} {
		if _, err := os.Stat(filepath.Join(d.Roots.Data, rel)); !os.IsNotExist(err) {
			t.Fatalf("unexpected private or obsolete entry %s: %v", rel, err)
		}
	}
	if d.read("library/"+testContent+"ok.md") != "x" {
		t.Fatal("valid entry not restored")
	}
	if _, err := d.Receive(ctx, strings.NewReader("not a zip")); err != ErrNotBackup {
		t.Fatalf("err = %v", err)
	}
}

// The assistant's data gets the same protection as library files: a losing
// edit, a remote deletion and a file replaced by a restore are kept aside.
func TestAssistantDataIsKeptAside(t *testing.T) {
	ctx := context.Background()
	srv := davServer(t)
	a, b := newDevice(t), newDevice(t)
	connect(t, a, srv.URL, false)
	connect(t, b, srv.URL, false)
	const mem = "data/agent/bot/memory/profile.md"
	a.write(t, mem, "v1", time.Hour)
	a.sync(t)
	b.sync(t)

	a.write(t, mem, "older edit on a", 10*time.Minute)
	b.write(t, mem, "newer edit on b", time.Minute)
	a.sync(t)
	res := b.sync(t)
	if res.ConflictDir != "" || b.read(mem) != "newer edit on b" {
		t.Fatalf("ordinary file did not converge: %+v", res)
	}

	a.sync(t)
	abs, _ := b.Roots.Abs(mem)
	os.Remove(abs)
	b.sync(t)
	a.sync(t)
	trash, _ := filepath.Glob(filepath.Join(a.Roots.Library, TrashDir, "*", "data", "agent", "bot", "memory", "profile.md"))
	if a.read(mem) != "<missing>" || len(trash) != 2 {
		t.Fatalf("remote deletion: file %q, trash %v", a.read(mem), trash)
	}

	c := newDevice(t)
	c.write(t, "data/agent/tasks.json", "[]", time.Hour)
	var buf bytes.Buffer
	if err := c.Export(ctx, &buf, false); err != nil {
		t.Fatal(err)
	}
	d := newDevice(t)
	d.write(t, "data/agent/tasks.json", `[{"id":"newer"}]`, 0)
	pv, err := d.Receive(ctx, bytes.NewReader(buf.Bytes()))
	if err != nil {
		t.Fatal(err)
	}
	r, err := d.Restore(ctx, pv.ID, "overwrite")
	if err != nil || d.read("data/agent/tasks.json") != "[]" {
		t.Fatalf("overwrite restore = %+v, %v", r, err)
	}
	if kept, _ := os.ReadFile(filepath.Join(r.Conflict, "data", "agent", "tasks.json")); string(kept) != `[{"id":"newer"}]` {
		t.Fatalf("replaced newer data not kept: %q", kept)
	}
}

func TestCanvasConversationBackupRoundTrip(t *testing.T) {
	a, b := newDevice(t), newDevice(t)
	files := map[string]string{
		"library/" + testContent + "courses/c/l/study-conversations/thread.json": `{"version":1,"draft":"draft","turns":[{"question":"q","answer":"a","context_key":"scope"}]}`,
	}
	for p, value := range files {
		a.write(t, p, value, time.Hour)
	}
	var archive bytes.Buffer
	if e := a.Export(t.Context(), &archive, false); e != nil {
		t.Fatal(e)
	}
	preview, e := b.Receive(t.Context(), bytes.NewReader(archive.Bytes()))
	if e != nil {
		t.Fatal(e)
	}
	if _, e = b.Restore(t.Context(), preview.ID, "merge"); e != nil {
		t.Fatal(e)
	}
	for p, value := range files {
		if b.read(p) != value {
			t.Fatalf("canvas/conversation data changed: %s", p)
		}
	}
}

func TestConfirmedWriteIndependentOfSync(t *testing.T) {
	var s Service
	if !s.control.TryLock() {
		t.Fatal("control")
	}
	defer s.control.Unlock()
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if e := s.WaitForLibraryWrite(ctx, func() error { t.Fatal("canceled write"); return nil }); e != context.Canceled {
		t.Fatal(e)
	}
	short, stop := context.WithTimeout(t.Context(), 200*time.Millisecond)
	defer stop()
	if err := s.WaitForLibraryWrite(short, func() error { return nil }); err != nil {
		t.Fatal(err)
	}
}

func TestRestoreWaitsForFolderSyncAndKeepsCanceledPreview(t *testing.T) {
	a, b := newDevice(t), newDevice(t)
	const note = "library/" + testContent + "notes/demo.md"
	a.write(t, note, "course demo", time.Hour)
	var backup bytes.Buffer
	if err := a.Export(t.Context(), &backup, false); err != nil {
		t.Fatal(err)
	}
	pv, err := b.Receive(t.Context(), &backup)
	if err != nil {
		t.Fatal(err)
	}
	if !b.control.TryLock() {
		t.Fatal("could not simulate active folder sync")
	}
	wait, cancel := context.WithTimeout(t.Context(), 30*time.Millisecond)
	defer cancel()
	if _, err := b.Restore(wait, pv.ID, "merge"); err != context.DeadlineExceeded {
		t.Fatalf("canceled restore: %v", err)
	}
	if b.read(note) != "<missing>" {
		t.Fatal("canceled restore wrote the note")
	}
	done := make(chan error, 1)
	go func() { _, err := b.Restore(t.Context(), pv.ID, "merge"); done <- err }()
	select {
	case err := <-done:
		t.Fatalf("restore finished during active sync: %v", err)
	case <-time.After(20 * time.Millisecond):
	}
	b.control.Unlock()
	select {
	case err := <-done:
		if err != nil {
			t.Fatal(err)
		}
	case <-time.After(time.Second):
		t.Fatal("confirmed restore did not resume")
	}
	if b.read(note) != "course demo" {
		t.Fatal("restored note missing")
	}
}
