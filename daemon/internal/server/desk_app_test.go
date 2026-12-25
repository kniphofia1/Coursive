package server

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/agent"
	"github.com/walkerkiller/coursive/daemon/internal/events"
	"github.com/walkerkiller/coursive/daemon/internal/library"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

type appFixture struct {
	t       *testing.T
	server  *Server
	handler http.Handler
	pair    string
}

func newAppFixture(t *testing.T) *appFixture {
	t.Helper()
	ctx := context.Background()
	root := t.TempDir()
	data := t.TempDir()
	previous := vault.KeyPath
	vault.KeyPath = filepath.Join(data, "seal.key")
	t.Cleanup(func() { vault.KeyPath = previous })
	st, e := store.Open(filepath.Join(root, "library.db"))
	if e != nil {
		t.Fatal(e)
	}
	t.Cleanup(func() { st.Close() })
	for _, id := range []string{"math", "science"} {
		if e = st.UpsertCourse(ctx, store.Course{ID: id, Title: id}); e != nil {
			t.Fatal(e)
		}
		if e = st.UpsertLectures(ctx, []store.Lecture{{ID: id + "-1", CourseID: id, Title: "Lesson", Date: "2026-10-11"}}); e != nil {
			t.Fatal(e)
		}
	}
	lib, e := library.Open(root, st)
	if e != nil {
		t.Fatal(e)
	}
	for _, id := range []string{"math", "science"} {
		if _, e := lib.EnsureCourse(ctx, id); e != nil {
			t.Fatal(e)
		}
	}
	s := &Server{Token: "owner-fixture", ScheduledToken: "schedule-fixture", Agent: &agent.Supervisor{}, Bus: events.New(), St: st, Lib: lib, Ctx: ctx, DeskOrigin: "http://127.0.0.1:4321", DeskPairFile: filepath.Join(data, "active-desk.json")}
	file := filepath.Join(data, "app-desk.json")
	cleanup, e := s.EnableAppBridge(file)
	if e != nil {
		t.Fatal(e)
	}
	t.Cleanup(cleanup)
	content, e := os.ReadFile(file)
	if e != nil || bytes.Contains(content, []byte(s.Token)) {
		t.Fatal("invalid discovery descriptor")
	}
	var link struct{ Pair string }
	if json.Unmarshal(content, &link) != nil || link.Pair == "" {
		t.Fatal("missing pair")
	}
	return &appFixture{t, s, s.Handler(), link.Pair}
}
func (f *appFixture) call(method, path, key string, body any, want int) any {
	f.t.Helper()
	var raw []byte
	if body != nil {
		raw, _ = json.Marshal(body)
	}
	r := httptest.NewRequest(method, path, bytes.NewReader(raw))
	r.RemoteAddr = "127.0.0.1:1212"
	r.Host = "127.0.0.1:4321"
	r.Header.Set("Authorization", "Bearer "+key)
	w := httptest.NewRecorder()
	f.handler.ServeHTTP(w, r)
	if w.Code != want {
		f.t.Fatalf("%s %s: got %d, want %d (%s)", method, path, w.Code, want, w.Body.String())
	}
	var result any
	if json.Unmarshal(w.Body.Bytes(), &result) != nil {
		f.t.Fatalf("invalid response to %s", path)
	}
	return result
}
func (f *appFixture) grant() map[string]any {
	return f.call("POST", "/desk/app/attach", f.pair, nil, 200).(map[string]any)
}
func (f *appFixture) tool(key, name string, args any, status int) any {
	return f.call("POST", "/desk/app/tool/"+name, key, args, status)
}
func (f *appFixture) decide(id, decision string) map[string]any {
	return f.call("POST", "/api/desk-actions/"+id+"/"+decision, f.server.Token, nil, 200).(map[string]any)
}
func (f *appFixture) createBound(key string) (string, string) {
	f.t.Helper()
	return f.bindAction(key, "create_canvas", map[string]any{"title": "Workspace", "course_id": "math"})
}
func (f *appFixture) bindAction(key, name string, args map[string]any) (string, string) {
	f.t.Helper()
	return f.bindWithTrust(key, name, args, false)
}
func (f *appFixture) bindWithTrust(key, name string, args map[string]any, trusted bool) (string, string) {
	f.t.Helper()
	a := f.tool(key, name, args, 200).(map[string]any)
	id := a["request_id"].(string)
	var choice any
	if trusted {
		choice = map[string]bool{"trust_canvas": true}
	}
	accepted := f.call("POST", "/api/desk-actions/"+id+"/accept", f.server.Token, choice, 200).(map[string]any)
	canvas := accepted["receipt"].(map[string]any)["canvas_id"].(string)
	k, raw, e := f.server.Lib.ResolveCanvas(canvas)
	if e != nil {
		f.t.Fatal(e)
	}
	f.call("POST", "/api/desk/"+k+"/"+raw+"/focus/"+strings.Repeat("a", 32)+"/open", f.server.Token, nil, 200)
	status := f.tool(key, "get_action_status", map[string]string{"request_id": id}, 200).(map[string]any)
	if status["state"] != "accepted" || status["receipt"].(map[string]any)["base"] == nil {
		f.t.Fatal("missing confirmed binding")
	}
	return canvas, status["binding"].(map[string]any)["key"].(string)
}

func TestAppBridgeScopeReceiptsAndFocus(t *testing.T) {
	f := newAppFixture(t)
	grant := f.grant()
	key := grant["key"].(string)
	other := f.grant()["key"].(string)
	ctx := context.Background()
	f.call("GET", "/api/desk-actions", key, nil, 401)
	f.call("GET", "/api/desk-actions", f.server.ScheduledToken, nil, 403)
	f.call("POST", "/desk/app/attach", f.server.Token, nil, 401)
	if len(f.tool(key, "list_courses", map[string]string{}, 200).([]any)) != 2 {
		t.Fatal("catalog")
	}
	f.tool(key, "read_transcript", map[string]string{"lecture_id": "math-1"}, 403)
	args := map[string]any{"request_id": "open-once", "title": "Workspace", "course_id": "math"}
	staged := f.tool(key, "create_canvas", args, 200).(map[string]any)
	id := staged["request_id"].(string)
	if again := f.tool(key, "create_canvas", args, 200).(map[string]any); again["request_id"] != id {
		t.Fatal("duplicate request")
	}
	f.tool(other, "get_action_status", map[string]string{"request_id": id}, 404)
	if staged["state"] != "pending" || staged["binding"] != nil {
		t.Fatal("binding returned before the focus acknowledgment")
	}
	canvas, scope := f.bindAction(key, "create_canvas", args)
	f.tool(scope, "open_canvas", map[string]string{"canvas_id": "lec:science-1"}, 403)
	f.tool(scope, "create_canvas", map[string]string{"title": "Outside"}, 403)
	list, e := f.server.Lib.Notebooks("math")
	if e != nil || len(list) != 1 {
		t.Fatal("duplicate canvas", e, len(list))
	}
	if e = f.server.St.ReplaceSegments(ctx, "math-1", []store.Segment{{Idx: 1, StartMs: 100, EndMs: 1000, Text: "Evidence"}}); e != nil {
		t.Fatal(e)
	}
	passage := f.tool(scope, "read_transcript", map[string]any{"lecture_id": "math-1", "from_ms": 100, "to_ms": 1000}, 200).(map[string]any)
	if passage["text"] != "Evidence" || passage["source_token"] == nil {
		t.Fatal("missing passage/lease")
	}
	f.tool(scope, "read_transcript", map[string]any{"lecture_id": "science-1"}, 403)
	f.tool(scope, "list_folder", map[string]string{"canvas_id": "lec:science-1"}, 403)
	f.call("POST", "/desk/tool/canvas_map", scope, map[string]any{}, 200)
	if _, e = f.server.Lib.UploadFolderMaterial(ctx, canvas, "lesson.md", strings.NewReader("A😀B")); e != nil {
		t.Fatal(e)
	}
	part := f.tool(scope, "read_material_passage", map[string]any{"canvas_id": canvas, "path": "lesson.md", "offset": 1, "limit": 2}, 200).(map[string]any)
	if part["text"] != "😀" || part["anchor"].(map[string]any)["end"] != float64(3) {
		t.Fatal("invalid UTF-16 passage")
	}
	f.tool(scope, "read_material_passage", map[string]any{"canvas_id": canvas, "path": "missing.md"}, 404)
	f.call("POST", "/api/desk/notebook/"+strings.TrimPrefix(canvas, "nb:")+"/focus/"+strings.Repeat("a", 32)+"/close", f.server.Token, nil, 200)
	f.tool(scope, "list_folder", map[string]any{}, 401)
	f.call("DELETE", "/api/desk-bridge/sessions/"+grant["session"].(string), f.server.Token, nil, 200)
	f.tool(key, "list_canvases", map[string]any{}, 401)
}
func TestAppBridgeExpiryDismissAndLoopback(t *testing.T) {
	f := newAppFixture(t)
	key := f.grant()["key"].(string)
	a := f.tool(key, "create_canvas", map[string]any{"title": "Offline", "open_in_app": false}, 200).(map[string]any)
	if a["state"] != "pending" || a["receipt"] != nil {
		t.Fatal(a)
	}
	a = f.decide(a["request_id"].(string), "accept")
	if a["state"] != "accepted" || a["binding"] != nil {
		t.Fatal(a)
	}
	id := a["receipt"].(map[string]any)["canvas_id"]
	nav := f.tool(key, "open_canvas", map[string]any{"canvas_id": id}, 200).(map[string]any)
	if nav["binding"] != nil || nav["state"] != "pending" {
		t.Fatal(nav)
	}
	f.server.bridge.actions[nav["request_id"].(string)].Deadline = time.Now().Add(-time.Minute)
	status := f.tool(key, "get_action_status", map[string]any{"request_id": nav["request_id"]}, 200).(map[string]any)
	if status["state"] != "expired" || status["binding"] != nil {
		t.Fatal(status)
	}
	created := f.tool(key, "create_canvas", map[string]string{"title": "Created"}, 200).(map[string]any)
	createdID := created["request_id"].(string)
	f.decide(createdID, "accept")

	f.server.bridge.actions[createdID].Deadline = time.Now().Add(-time.Minute)
	status = f.tool(key, "get_action_status", map[string]string{"request_id": createdID}, 200).(map[string]any)
	if status["state"] != "accepted" || status["binding"] != nil || status["receipt"].(map[string]any)["canvas_id"] == "" {
		t.Fatal(status)
	}
	k := sha256.Sum256([]byte(key))
	lease := f.server.bridge.grants[k]
	lease.Until = time.Now().Add(-time.Second)
	f.server.bridge.grants[k] = lease
	f.tool(key, "list_courses", map[string]any{}, 401)
	for _, v := range []struct {
		peer, host string
		code       int
	}{{"127.0.0.1:1", "127.0.0.1:1", 200}, {"[::1]:1", "[::1]:1", 200}, {"192.0.2.1:1", "127.0.0.1:1", 403}, {"127.0.0.1:1", "localhost:1", 403}} {
		w := httptest.NewRecorder()
		r := httptest.NewRequest("POST", "/desk/app/attach", nil)
		r.Host = v.host
		r.RemoteAddr = v.peer
		r.Header.Set("Authorization", "Bearer "+f.pair)
		f.handler.ServeHTTP(w, r)
		if w.Code != v.code {
			t.Fatal(v, w.Code)
		}
	}
}

func TestReadEvidenceRejectsChangedOriginalAndOldPair(t *testing.T) {
	f := newAppFixture(t)
	key := f.grant()["key"].(string)
	canvas, scope := f.createBound(key)
	args := map[string]any{"canvas_id": canvas, "path": "handout.md"}
	_, err := f.server.Lib.UploadFolderMaterial(t.Context(), canvas, "handout.md", strings.NewReader("one"))
	if err != nil {
		t.Fatal(err)
	}
	part := f.tool(scope, "read_material_passage", args, 200).(map[string]any)
	args["expected_fingerprint"] = part["original_fingerprint"]
	src, err := f.server.Lib.OpenFolderMaterial(t.Context(), canvas, "handout.md")
	if err != nil {
		t.Fatal(err)
	}
	filename := src.Name()
	src.Close()
	if err = os.WriteFile(filename, []byte("two"), 0600); err != nil {
		t.Fatal(err)
	}
	f.tool(scope, "read_material_passage", args, 412)
	_, err = f.server.Lib.UploadFolderMaterial(t.Context(), canvas, "unparsed.pdf", strings.NewReader("fixture"))
	if err != nil {
		t.Fatal(err)
	}
	f.tool(scope, "read_material_passage", map[string]any{"path": "unparsed.pdf"}, 409)
	restarted := newAppFixture(t)
	restarted.call("POST", "/desk/app/attach", f.pair, nil, 401)
	restarted.tool(key, "list_courses", map[string]any{}, 401)
	restarted.tool(scope, "list_folder", map[string]any{}, 401)
}

func TestDiscoveryRequiresLearnerAuthorization(t *testing.T) {
	f := newAppFixture(t)
	grant := f.grant()
	key := grant["key"].(string)
	for _, open := range []bool{true, false} {
		request := f.tool(key, "create_canvas", map[string]any{"title": "Review", "open_in_app": open}, 200).(map[string]any)
		if request["state"] != "pending" || request["receipt"] != nil {
			t.Fatal("unexpected creation")
		}
		f.decide(request["request_id"].(string), "dismiss")
	}
	if rows, e := f.server.Lib.Notebooks(""); e != nil || len(rows) != 0 {
		t.Fatal("unapproved creation changed library")
	}
	canvas, scope := f.createBound(key)
	visitor := f.grant()
	if visitor["binding"] != nil {
		t.Fatal("attach returned workspace")
	}
	other := visitor["key"].(string)
	f.tool(other, "open_canvas", map[string]string{"canvas_id": canvas}, 200)
	var link struct{ Pair string }
	raw, e := os.ReadFile(f.server.DeskPairFile)
	if e != nil || json.Unmarshal(raw, &link) != nil {
		t.Fatal("fixture focus descriptor")
	}
	f.call("POST", "/desk/app/bind", other, map[string]string{"pair": link.Pair}, 403)
	for _, name := range []string{"read_transcript", "read_material_passage", "search_library"} {
		f.tool(other, name, map[string]string{}, 403)
	}
	approved := f.tool(scope, "open_canvas", map[string]string{"canvas_id": canvas}, 200).(map[string]any)
	if approved["state"] != "accepted" {
		t.Fatal("existing grant should keep its view")
	}
	reviews := f.call("GET", "/api/desk-actions", f.server.Token, nil, 200).([]any)
	if len(reviews) != 1 || reviews[0].(map[string]any)["approved"] != false {
		t.Fatal("new session needs approval")
	}
	input := reviews[0].(map[string]any)["input"].(map[string]any)
	if input["canvas_id"] != canvas || input["title"] != "Workspace" {
		t.Fatal("review lacks the authorized target")
	}
}

func TestActionBudgetIsSessionLocal(t *testing.T) {
	f := newAppFixture(t)
	first, other := f.grant()["key"].(string), f.grant()["key"].(string)
	for i := 0; i < 256; i++ {
		f.tool(first, "create_canvas", map[string]string{"title": "Review"}, 200)
	}
	f.tool(first, "create_canvas", map[string]string{"title": "Limit"}, 429)
	f.tool(other, "create_canvas", map[string]string{"title": "Independent"}, 200)
}

func TestEvidenceClearedOnRevocationAndRotation(t *testing.T) {
	f := newAppFixture(t)
	for _, rotate := range []bool{false, true} {
		grant := f.grant()
		_, scope := f.createBound(grant["key"].(string))
		if e := f.server.St.ReplaceSegments(t.Context(), "math-1", []store.Segment{{Idx: 1, EndMs: 1000, Text: "sample"}}); e != nil {
			t.Fatal(e)
		}
		proof := f.tool(scope, "read_transcript", map[string]string{"lecture_id": "math-1"}, 200).(map[string]any)
		hash := sha256.Sum256([]byte(proof["source_token"].(string)))
		if _, ok := f.server.bridge.proofs.items[hash]; !ok {
			t.Fatal("missing issued proof")
		}
		if rotate {
			closeBridge, e := f.server.EnableAppBridge(filepath.Join(t.TempDir(), "app-desk.json"))
			if e != nil {
				t.Fatal(e)
			}
			t.Cleanup(closeBridge)
		} else {
			f.call("DELETE", "/api/desk-bridge/sessions/"+grant["session"].(string), f.server.Token, nil, 200)
		}
		if _, ok := f.server.bridge.proofs.items[hash]; ok {
			t.Fatal("revoked proof retained")
		}
		f.call("POST", "/desk/tool/canvas_map", scope, map[string]any{}, 401)
	}
}

func TestScopedSearchLimitsAfterKindAndCourse(t *testing.T) {
	f := newAppFixture(t)
	_, scope := f.createBound(f.grant()["key"].(string))
	notes := make([]store.Segment, 250)
	for i := range notes {
		notes[i] = store.Segment{Idx: i, StartMs: int64(i), EndMs: int64(i + 1), Text: "common"}
	}
	if e := f.server.St.ReplaceSegments(t.Context(), "science-1", notes); e != nil {
		t.Fatal(e)
	}
	if e := f.server.St.ReplaceSegments(t.Context(), "math-1", notes); e != nil {
		t.Fatal(e)
	}
	if _, e := f.server.St.DB.Exec("INSERT INTO notes(id,course_id,lecture_id,title,body,created_at,updated_at) VALUES ('local-note','math','math-1','course','common',1,1)"); e != nil {
		t.Fatal(e)
	}
	rows := f.tool(scope, "search_library", map[string]any{"query": "common", "kinds": []string{"note"}, "limit": 1}, 200).([]any)
	if len(rows) != 1 || rows[0].(map[string]any)["note_id"] != "local-note" {
		t.Fatal(rows)
	}
}
