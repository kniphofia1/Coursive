package server

import (
	"bytes"
	"encoding/json"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/agent"
	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/events"
	"github.com/walkerkiller/coursive/daemon/internal/library"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestMediaBindingOnlyServesMatchingFilesAndNeverSyncsPaths(t *testing.T) {
	ctx := t.Context()
	root := t.TempDir()
	db, e := store.Open(filepath.Join(root, "library.db"))
	if e != nil {
		t.Fatal(e)
	}
	defer db.Close()
	l, e := library.Open(root, db)
	if e != nil {
		t.Fatal(e)
	}
	b, e := l.CreateCanvas(ctx, "Video", nil)
	if e != nil {
		t.Fatal(e)
	}
	api := (&Server{Token: "fixture", St: db, Lib: l, Bus: events.New(), Agent: &agent.Supervisor{}}).Handler()
	path := "/api/canvases/" + url.PathEscape(b.ID) + "/"
	call := func(method, op string, body any, code int) []byte {
		t.Helper()
		buf, _ := json.Marshal(body)
		if raw, ok := body.([]byte); ok {
			buf = raw
		}
		req := httptest.NewRequest(method, path+op, bytes.NewReader(buf))
		req.Header.Set("Authorization", "Bearer fixture")
		w := httptest.NewRecorder()
		api.ServeHTTP(w, req)
		if w.Code != code {
			t.Fatalf("%s %d: %s", op, w.Code, w.Body.String())
		}
		return w.Body.Bytes()
	}
	data := []byte("private video bytes")
	video := filepath.Join(t.TempDir(), "local-secret.mp4")
	if e = os.WriteFile(video, data, 0600); e != nil {
		t.Fatal(e)
	}
	f, e := os.Open(video)
	if e != nil {
		t.Fatal(e)
	}
	m, e := canvas.FingerprintVideo(ctx, f)
	f.Close()
	if e != nil {
		t.Fatal(e)
	}
	doc, e := l.NotebookCanvas(ctx, b.ID, nil)
	if e != nil {
		t.Fatal(e)
	}
	doc.Objects = append(doc.Objects, canvas.StudyObject{ID: "test", MediaRef: &m, Type: "video", Layer: doc.Layers[0].ID, W: 500, H: 360})
	public := canvas.MediaRef{Kind: "public", Provider: "bilibili", ID: "BV1234567890"}
	doc.Objects = append(doc.Objects, canvas.StudyObject{ID: "public", MediaRef: &public, Type: "video", Layer: doc.Layers[0].ID, W: 500, H: 360})
	// Two source identities can point to the same bytes. Reject the second
	// insert regardless of map order to reproduce a partial upload failure.
	alias := m
	alias.Kind, alias.Provider, alias.ID = "provider", "fixture", "lesson"
	doc.Objects = append(doc.Objects, canvas.StudyObject{ID: "alias", MediaRef: &alias, Type: "video", Layer: doc.Layers[0].ID, W: 500, H: 360})
	if _, e = l.NotebookCanvas(ctx, b.ID, &doc); e != nil {
		t.Fatal(e)
	}
	if _, e = db.DB.ExecContext(ctx, `CREATE TRIGGER device.reject_second BEFORE INSERT ON media_bindings
		WHEN EXISTS (SELECT 1 FROM media_bindings) BEGIN SELECT RAISE(ABORT, 'fixture'); END`); e != nil {
		t.Fatal(e)
	}
	call("POST", "media-binding?upload=1&offset_ms=5", data, 400)
	var count int
	if e = db.DB.QueryRowContext(ctx, "SELECT count(*) FROM device.media_bindings").Scan(&count); e != nil || count != 0 {
		t.Fatalf("failed upload retained %d bindings: %v", count, e)
	}
	if entries, err := os.ReadDir(filepath.Join(root, ".cache", "bound-video")); err != nil || len(entries) != 0 {
		t.Fatalf("failed upload left %d cache files: %v", len(entries), err)
	}
	if _, e = db.DB.ExecContext(ctx, "DROP TRIGGER device.reject_second"); e != nil {
		t.Fatal(e)
	}
	before := call("GET", "document", nil, 200)
	bind := func(action string) []byte {
		return call("POST", "media-binding", bindingRequest{Object: "test", Action: action, Path: video, Offset: 153}, 200)
	}
	if !bytes.Contains(bind("resolve"), []byte("transcript")) {
		t.Fatal("unexpected player")
	}
	if !bytes.Contains(bind("match"), []byte("\"matched\":1")) || !bytes.Contains(bind("resolve"), []byte("153")) {
		t.Fatal("binding not active")
	}
	if !bytes.Equal(call("GET", "media-file/test", nil, 200), data) {
		t.Fatal("incorrect video")
	}
	if got := call("POST", "media-binding", bindingRequest{Action: "subtitles", Object: "test", Subtitles: "1\n00:00:01,100 --> 00:00:02,000\nmy own cues\n"}, 200); !bytes.Contains(got, []byte("my own cues")) {
		t.Fatal(string(got))
	}
	bind("forget")
	call("GET", "media-file/test", nil, 404)
	call("POST", "media-binding?upload=1&object_id=test&offset_ms=5", data, 200)
	if !bytes.Equal(call("GET", "media-file/test", nil, 200), data) {
		t.Fatal("streamed binding failed")
	}
	bind("forget")
	if result := call("POST", "media-binding?upload=1&offset_ms=7", data, 200); !bytes.Contains(result, []byte(`"matched":2`)) {
		t.Fatal("missing bindings on retry", string(result))
	}
	if !bytes.Equal(call("GET", "media-file/alias", nil, 200), data) {
		t.Fatal("second source did not resolve")
	}
	recording := []byte("\x00\x00\x00\x18ftypmp42video")
	call("POST", "media-binding?upload=1&restore=1&offset_ms=0&object_id=public", recording, 200)
	if !bytes.Equal(call("GET", "media-file/public", nil, 200), recording) {
		t.Fatal("did not bind public video")
	}
	if after := call("GET", "document", nil, 200); !bytes.Equal(before, after) || bytes.Contains(after, []byte("local-secret")) {
		t.Fatal("device binding changed shared document")
	}
}
