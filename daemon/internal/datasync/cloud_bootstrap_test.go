package datasync

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync/atomic"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/cloudsync"
)

func TestPinnedBootstrapRevalidatesBytesBeforeReuse(t *testing.T) {
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	tls, pin, err := cloudsync.Identity(root)
	if err != nil {
		t.Fatal(err)
	}
	const token = "fixture"
	h := &cloudsync.Handler{Root: root, Token: token}
	var hits, legacy atomic.Int32
	var old, wrongTag atomic.Bool
	srv := httptest.NewUnstartedServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "GET" || r.Header.Get("If-None-Match") == "" {
			h.ServeHTTP(w, r)
			return
		}
		if wrongTag.Load() {
			w.Header().Set("ETag", `"different"`)
			w.WriteHeader(304)
			return
		}
		if old.Load() {
			legacy.Add(1)
			r.Header.Del("If-None-Match")
		}
		rec := httptest.NewRecorder()
		h.ServeHTTP(rec, r)
		if rec.Code == 304 {
			if rec.Body.Len() != 0 || rec.Header().Get("ETag") != r.Header.Get("If-None-Match") {
				t.Error("invalid validation response")
			}
			hits.Add(1)
		}
		for k, v := range rec.Header() {
			w.Header()[k] = v
		}
		w.WriteHeader(rec.Code)
		w.Write(rec.Body.Bytes())
	}))
	srv.TLS = tls
	srv.StartTLS()
	defer srv.Close()
	d := newDevice(t)
	awaitSwitch(t, d.Service, Settings{Kind: "cloud", URL: srv.URL, TLSPin: pin, User: "owner", Pass: new(token), Folder: "Study", Auto: true})
	d.sync(t)
	d.sync(t)
	hits.Store(0)
	d.sync(t)
	if hits.Load() != 1 {
		t.Fatal("unchanged bootstrap sent again", hits.Load())
	}
	old.Store(true)
	d.sync(t)
	if legacy.Load() != 1 {
		t.Fatal("old server did not receive conditional request")
	}
	old.Store(false)
	wrongTag.Store(true)
	if _, err := d.Sync(t.Context()); err == nil {
		t.Fatal("accepted mismatched ETag")
	}
	wrongTag.Store(false)
	prefix := sum([]byte("owner\x00Study")) + "/"
	b, err := root.ReadFile(prefix + "library.json")
	if err != nil {
		t.Fatal(err)
	}
	m, err := decodeMarker(b)
	if err != nil {
		t.Fatal(err)
	}
	name := prefix + "objects/" + m.BootstrapManifest
	original, err := root.ReadFile(name)
	if err != nil {
		t.Fatal(err)
	}
	if err := root.WriteFile(name, []byte(strings.Repeat("x", len(original))), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := d.Sync(t.Context()); !errors.Is(err, errObjectMismatch) {
		t.Fatal("same length corruption", err)
	}
	if err := root.Remove(name); err != nil {
		t.Fatal(err)
	}
	if res, err := d.Sync(t.Context()); err != nil || !res.Partial || res.Waiting == 0 {
		t.Fatal("missing manifest was hidden", res, err)
	}
	if err := root.WriteFile(name, original, 0600); err != nil {
		t.Fatal(err)
	}
	d.sync(t)
}
