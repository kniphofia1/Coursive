package server

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/agent"
	canvaspkg "github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/events"
	"github.com/walkerkiller/coursive/daemon/internal/library"
	"github.com/walkerkiller/coursive/daemon/internal/pdftest"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestStudyCanvasAuthenticatedRoutes(t *testing.T) {
	ctx := context.Background()
	root := t.TempDir()
	st, e := store.Open(filepath.Join(root, "library.db"))
	if e != nil {
		t.Fatal(e)
	}
	defer st.Close()
	st.UpsertCourse(ctx, store.Course{ID: "c", Title: "演示"})
	st.UpsertLectures(ctx, []store.Lecture{{ID: "l", CourseID: "c", Title: "第一课"}, {ID: "other", CourseID: "c", Title: "另一课"}})
	lib, e := library.Open(root, st)
	if e != nil {
		t.Fatal(e)
	}
	s := &Server{Token: "fixture", St: st, Lib: lib, Bus: events.New(), Agent: &agent.Supervisor{}}
	h := s.Handler()
	call := func(method, p, body, token string) *httptest.ResponseRecorder {
		t.Helper()
		r := httptest.NewRequest(method, p, strings.NewReader(body))
		r.RemoteAddr = "127.0.0.1:43512"
		r.Host = "127.0.0.1:1234"
		r.Header.Set("Authorization", "Bearer "+token)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		return w
	}
	verifyDraftOrigin := func(t *testing.T, key, task string, want canvaspkg.DeskDraftOrigin) {
		t.Helper()
		current := call("POST", "/desk/tool/canvas_map", "{}", key)
		var canvas struct{ Base string }
		if current.Code != 200 || json.Unmarshal(current.Body.Bytes(), &canvas) != nil {
			t.Fatal("failed to read canvas", current.Code)
		}
		body, _ := json.Marshal(map[string]any{
			"title":      "Review origin",
			"base":       canvas.Base,
			"operations": []map[string]any{{"id": "proposal-" + task, "op": "add", "title": "Notes", "layer": "main", "x": 20, "y": 20}},
		})
		response := call("POST", "/desk/tool/propose", string(body), key)
		if response.Code != 200 {
			t.Fatal("proposal failed", response.Code, response.Body.String())
		}
		rows := call("GET", "/api/desk/lecture/l/drafts", "", "fixture")
		var listing []canvaspkg.DeskDraft
		if rows.Code != 200 || json.Unmarshal(rows.Body.Bytes(), &listing) != nil {
			t.Fatal("failed to list drafts", rows.Code)
		}
		for _, draft := range listing {
			if draft.ID == task && draft.Origin == want {
				return
			}
		}
		t.Fatal("missing authoritative origin", want, rows.Body.String())
	}
	t.Run("external client attaches only to the currently open view", func(t *testing.T) {
		s.DeskPairFile = filepath.Join(t.TempDir(), "active-desk.json")
		s.DeskOrigin = "http://127.0.0.1:1234"
		first := "/api/desk/lecture/l/focus/" + strings.Repeat("a", 32) + "/"
		second := "/api/desk/lecture/other/focus/" + strings.Repeat("b", 32) + "/"
		check := func(path, token string, want int) *httptest.ResponseRecorder {
			t.Helper()
			w := call("POST", path, "{}", token)
			if w.Code != want {
				t.Fatalf("%s returned %d, want %d", path, w.Code, want)
			}
			return w
		}
		check(first+"open", "fixture", 200)
		data, err := os.ReadFile(s.DeskPairFile)
		if err != nil {
			t.Fatal(err)
		}
		var pair struct{ Pair string }
		if json.Unmarshal(data, &pair) != nil || pair.Pair == "" {
			t.Fatal("missing pairing")
		}
		var grant struct{ Key, Task string }
		res := check("/desk/attach", pair.Pair, 200)
		if json.Unmarshal(res.Body.Bytes(), &grant) != nil || grant.Key == "" {
			t.Fatal("missing grant")
		}
		verifyDraftOrigin(t, grant.Key, grant.Task, canvaspkg.DeskDraftExternal)
		check("/desk/tool/canvas_map", pair.Pair, 401)
		check("/api/desk/lecture/l/drafts/"+grant.Task+"/accepted", grant.Key, 401)
		check(second+"open", "fixture", 200)
		check(first+"renew", "fixture", 409)
		check(first+"close", "fixture", 200)
		check(second+"renew", "fixture", 200)
		check("/desk/attach", pair.Pair, 401)
		check("/desk/tool/canvas_map", grant.Key, 401)
		check(second+"close", "fixture", 200)
		check(first+"open", "fixture", 200)
		check("/desk/tool/canvas_map", grant.Key, 401)
		check(first+"close", "fixture", 200)
		if _, err = os.Stat(s.DeskPairFile); !os.IsNotExist(err) {
			t.Fatal("closed view still published")
		}
	})
	t.Run("desk grant belongs to one board and cannot approve or survive revocation", func(t *testing.T) {
		const path = "/api/desk/lecture/l/sessions"
		if w := call("POST", path, "{}", "other"); w.Code != 401 {
			t.Fatal(w.Code)
		}
		w := call("POST", path, "{}", "fixture")
		var grant struct{ Key, Task string }
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &grant) != nil || grant.Key == "" {
			t.Fatalf("grant status %d", w.Code)
		}
		verifyDraftOrigin(t, grant.Key, grant.Task, canvaspkg.DeskDraftBuiltIn)
		if w = call("POST", "/desk/tool/canvas_map", "{}", grant.Key); w.Code != 200 {
			t.Fatal(w.Code, w.Body.String())
		}
		if w = call("POST", "/desk/tool/canvas_map", `{"id":"other"}`, grant.Key); w.Code < 400 {
			t.Fatal("scope override accepted")
		}
		if w = call("POST", "/api/desk/lecture/l/drafts/"+grant.Task+"/accepted", "{}", grant.Key); w.Code != 401 {
			t.Fatal("agent approved draft", w.Code)
		}
		if w = call("DELETE", "/api/desk/lecture/other/sessions/"+grant.Task, "", "fixture"); w.Code != 200 {
			t.Fatal(w.Code)
		}
		if w = call("POST", "/desk/tool/canvas_map", "{}", grant.Key); w.Code != 200 {
			t.Fatal("other board revoked grant")
		}
		if w = call("DELETE", path+"/"+grant.Task, "", "fixture"); w.Code != 200 {
			t.Fatal(w.Code)
		}
		if w = call("POST", "/desk/tool/canvas_map", "{}", grant.Key); w.Code != 401 {
			t.Fatal("revoked grant", w.Code)
		}
	})
	p := lectureBoardPath(t, lib, "l")
	other := lectureBoardPath(t, lib, "other")
	if w := call("GET", p+"/document", "", "wrong"); w.Code != 401 {
		t.Fatal(w.Code)
	}
	w := call("GET", p+"/document", "", "fixture")
	if w.Code != 200 {
		t.Fatal(w.Code, w.Body.String())
	}
	var d canvaspkg.StudyDocument
	if e = json.Unmarshal(w.Body.Bytes(), &d); e != nil {
		t.Fatal(e)
	}
	w = call("POST", p+"/assets?name=notes.md", "# study\nlocal text", "fixture")
	if w.Code != 200 {
		t.Fatal(w.Code, w.Body.String())
	}
	var imported canvaspkg.StudyImport
	json.Unmarshal(w.Body.Bytes(), &imported)
	d.Objects = append(d.Objects, imported.Objects...)
	d.Objects = append(d.Objects, canvaspkg.StudyObject{
		ID: "connection-target", Type: "text", Layer: "main", X: 430, Y: 10,
		W: 240, H: 100, Title: "Target", FitContent: true,
	})
	link := canvaspkg.StudyConnection{
		ID: "fixture-edge", From: imported.Objects[0].ID, To: "connection-target",
		FromEdge: "right", ToEdge: "top", Color: 0xffcf7733, Direction: "both", Label: "Example", ShowLabel: true,
	}
	d.Connections = append(d.Connections, link)
	b, _ := json.Marshal(d)
	if w = call("PUT", p+"/document", string(b), "fixture"); w.Code != 200 {
		t.Fatal(w.Code, w.Body.String())
	}
	t.Run("fit_content survives a canvas save and read", func(t *testing.T) {
		read := call("GET", p+"/document", "", "fixture")
		var saved canvaspkg.StudyDocument
		if read.Code != http.StatusOK || json.Unmarshal(read.Body.Bytes(), &saved) != nil {
			t.Fatal(read.Code, read.Body.String())
		}
		for _, card := range saved.Objects {
			if card.ID == "connection-target" && card.FitContent {
				return
			}
		}
		t.Fatal("saved fit_content was lost")
	})
	t.Run("desk map reads stored card relationships", func(t *testing.T) {
		session := call("POST", "/api/desk/lecture/l/sessions", "{}", "fixture")
		var grant struct{ Key string }
		if session.Code != 200 || json.Unmarshal(session.Body.Bytes(), &grant) != nil {
			t.Fatal(session.Code, session.Body.String())
		}
		mapResult := call("POST", "/desk/tool/canvas_map", "{}", grant.Key)
		var mapped struct{ Connections []canvaspkg.StudyConnection }
		if mapResult.Code != 200 || json.Unmarshal(mapResult.Body.Bytes(), &mapped) != nil ||
			len(mapped.Connections) != 1 || mapped.Connections[0] != link {
			t.Fatal("card relationship was lost", mapResult.Code, mapResult.Body.String())
		}
	})
	t.Run("the open canvas hears which card a desk assistant reads", func(t *testing.T) {
		session := call("POST", "/api/desk/lecture/l/sessions", "{}", "fixture")
		var grant struct{ Key, Task string }
		if session.Code != 200 || json.Unmarshal(session.Body.Bytes(), &grant) != nil {
			t.Fatal(session.Code, session.Body.String())
		}
		inbound, unsubscribe := s.Bus.Subscribe()
		defer unsubscribe()
		card := imported.Objects[0].ID
		body, _ := json.Marshal(map[string]any{"card": card, "revision": 1})
		if w := call("POST", "/desk/tool/source_slice", string(body), grant.Key); w.Code != 200 {
			t.Fatal(w.Code, w.Body.String())
		}
		for {
			var event struct {
				Type string
				Data map[string]any
			}
			if json.Unmarshal(<-inbound, &event) != nil || event.Type != "desk_reading" {
				continue
			}
			if event.Data["card"] != card || event.Data["id"] != "l" || event.Data["origin"] != "built_in" || event.Data["task"] != grant.Task {
				t.Fatal(event)
			}
			break
		}
	})
	q, _ := json.Marshal(canvaspkg.StudyContextRequest{Revision: 1, Objects: []string{imported.Objects[0].ID}, Selection: canvaspkg.StudySelection{ObjectID: imported.Objects[0].ID, Start: 8, End: 13}})
	if w = call("POST", p+"/context", string(q), "wrong"); w.Code != 401 {
		t.Fatal("context auth", w.Code)
	}
	w = call("POST", p+"/context", string(q), "fixture")
	var scope canvaspkg.StudyContext
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &scope) != nil || len(scope.Sources) != 1 || scope.Sources[0].Text != "local" {
		t.Fatal("actual selection", w.Code, w.Body.String())
	}
	if w = call("POST", other+"/context", string(q), "fixture"); w.Code != 409 {
		t.Fatal("cross-lecture context", w.Code)
	}
	if w = call("POST", p+"/context", `{"revision":0}`, "fixture"); w.Code != 409 {
		t.Fatal("stale context", w.Code)
	}
	if w = call("PUT", p+"/document", string(b), "fixture"); w.Code != 409 {
		t.Fatal(w.Code, w.Body.String())
	}
	if w = call("PUT", p+"/document", `{"broken":`, "fixture"); w.Code != 400 {
		t.Fatal(w.Code)
	}
	if w = call("POST", p+"/assets?path=../../outside", "", "fixture"); w.Code != 400 {
		t.Fatal(w.Code, w.Body.String())
	}
	if w = call("POST", other+"/assets?path="+imported.Objects[0].Source, "", "fixture"); w.Code != 200 {
		t.Fatal("same-space material unavailable", w.Code, w.Body.String())
	}
	if w = call("GET", "/api/canvases/missing/document", "", "fixture"); w.Code != 404 {
		t.Fatal(w.Code)
	}

	conversation := p + "/conversations/chat"
	if w = call("GET", conversation, "", "wrong"); w.Code != 401 {
		t.Fatal("chat auth", w.Code)
	}
	if w = call("PUT", conversation, `{"version":1,"id":"chat","revision":0,"draft":"my draft","query":{"objects":[]},"turns":[{"id":"one","question":"q","answer":"a","state":"done","context_key":"scope"}]}`, "fixture"); w.Code != 200 {
		t.Fatal(w.Code, w.Body.String())
	}
	if w = call("GET", conversation, "", "fixture"); w.Code != 200 || !strings.Contains(w.Body.String(), "my draft") {
		t.Fatal("chat restore", w.Body.String())
	}
	if w = call("GET", other+"/conversations/chat", "", "fixture"); w.Code != 200 || strings.Contains(w.Body.String(), "my draft") {
		t.Fatal("chat scope", w.Body.String())
	}
	if w = call("POST", p+"/media", `{"object_id":"lecture","from_ms":0,"to_ms":180001}`, "fixture"); w.Code != 400 {
		t.Fatal("unbounded media request", w.Code)
	}
	w = call("GET", other+"/document", "", "fixture")
	if w.Code != 200 || strings.Contains(w.Body.String(), "local text") {
		t.Fatal("lecture state leaked", w.Code, w.Body.String())
	}
}

func TestStandaloneNotebookRoundTrip(t *testing.T) {
	ctx := context.Background()
	root := t.TempDir()
	st, err := store.Open(filepath.Join(root, "library.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	if err = st.UpsertCourse(ctx, store.Course{ID: "os", Title: "操作系统"}); err != nil {
		t.Fatal(err)
	}
	handler := func() http.Handler {
		lib, e := library.Open(root, st)
		if e != nil {
			t.Fatal(e)
		}
		return (&Server{Token: "fixture", St: st, Lib: lib, Bus: events.New(), Agent: &agent.Supervisor{}}).Handler()
	}
	h := handler()
	call := func(t *testing.T, method, path, body string, code int, out any) {
		t.Helper()
		r := httptest.NewRequest(method, path, strings.NewReader(body))
		r.RemoteAddr = "127.0.0.1:43512"
		r.Host = "127.0.0.1:1234"
		r.Header.Set("Authorization", "Bearer fixture")
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != code {
			t.Fatalf("%s %s: %d %s", method, path, w.Code, w.Body.String())
		}
		if out != nil {
			if e := json.Unmarshal(w.Body.Bytes(), out); e != nil {
				t.Fatal(e)
			}
		}
	}
	var n canvaspkg.CanvasSummary
	call(t, "POST", "/api/canvases", `{"title":"进程与线程","pack_ids":["os"]}`, 200, &n)
	base := "/api/canvases/" + n.ID
	var d canvaspkg.StudyDocument
	call(t, "GET", base+"/document", "", 200, &d)
	if len(d.Objects) != 0 {
		t.Fatal("expected empty canvas")
	}
	var imported canvaspkg.StudyImport
	call(t, "POST", base+"/assets?name=snippet.md", "class notes", 200, &imported)
	d.Objects = imported.Objects
	d.Strokes = []canvaspkg.StudyStroke{{ID: "a", Layer: "main", Tool: "pen", Width: 2, Points: [][3]float64{{1, 2, 1}, {3, 4, 1}}}}
	d.Camera = canvaspkg.StudyCamera{X: 95, Y: -23, Z: 1.5}
	data, _ := json.Marshal(d)
	call(t, "PUT", base+"/document", string(data), 200, nil)
	call(t, "PUT", base+"/document", string(data), 409, nil)
	h = handler()
	var reopened canvaspkg.StudyDocument
	call(t, "GET", base+"/document", "", 200, &reopened)
	if reopened.Camera == d.Camera || len(reopened.Strokes) != 1 || reopened.Objects[0].Text != "class notes" {
		t.Fatal("lost document state")
	}
	var items []canvaspkg.CatalogItem
	call(t, "GET", "/api/library/catalog?pack_id=os", "", 200, &items)
	count := 0
	for _, item := range items {
		if item.CanvasID == n.ID {
			count++
		}
		if strings.Contains(item.Path, "/study-parts/") {
			t.Fatal("internal part exposed")
		}
	}
	if count != 1 {
		t.Fatal(items)
	}
	var docs []canvaspkg.CanvasSummary
	call(t, "GET", "/api/canvases?pack_id=os", "", 200, &docs)
	if len(docs) != 1 || docs[0].ID != n.ID || docs[0].SpaceID != n.SpaceID || docs[0].CardCount != len(reopened.Objects) {
		t.Fatal(docs)
	}
	call(t, "GET", "/api/canvases?pack_id=other", "", 200, &docs)
	if len(docs) != 0 {
		t.Fatal(docs)
	}
	t.Run("handout binding and timestamp URI survive notebook save and reopen", func(t *testing.T) {
		var book canvaspkg.CanvasSummary
		call(t, "POST", "/api/canvases", `{"title":"Handout bindings"}`, http.StatusOK, &book)
		path := "/api/canvases/" + book.ID + "/document"
		var doc canvaspkg.StudyDocument
		call(t, "GET", path, "", http.StatusOK, &doc)
		const text = "[12:48] note and [20:00](coursive://lecture/other?t=1200)"
		doc.Objects = []canvaspkg.StudyObject{
			{ID: "note", Type: "text", Layer: "main", W: 400, H: 240, Format: "markdown", Text: text},
			{ID: "film", Type: "video", Layer: "main", W: 400, H: 240, Generation: "desk-lecture", DocumentID: "lesson"},
		}
		doc.Connections = []canvaspkg.StudyConnection{{ID: "association", From: "note", To: "film"}}
		body, err := json.Marshal(doc)
		if err != nil {
			t.Fatal(err)
		}
		var saved, reopened canvaspkg.StudyDocument
		call(t, "PUT", path, string(body), http.StatusOK, &saved)
		h = handler()
		call(t, "GET", path, "", http.StatusOK, &reopened)
		if reopened.Revision != doc.Revision+1 || reopened.BaseHash != saved.BaseHash ||
			!reflect.DeepEqual(reopened.Objects, doc.Objects) || !reflect.DeepEqual(reopened.Connections, doc.Connections) {
			t.Fatalf("notebook binding did not round trip: %+v", reopened)
		}
	})
	t.Run("paged PDF upload and owner-scoped page lookup", func(t *testing.T) {
		pdftest.RequirePagedRenderer(t)
		path := filepath.Join(t.TempDir(), "two.pdf")
		pdftest.WriteTwoPagePDF(t, path)
		payload, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		var result canvaspkg.StudyImport
		call(t, "POST", base+"/assets?name=two.pdf&paged=1", string(payload), 200, &result)
		if len(result.Objects) != 1 || result.Objects[0].Type != "pdfdoc" {
			t.Fatalf("expected a single paged PDF card, got %+v", result.Objects)
		}
		reopened.Objects = append(reopened.Objects, result.Objects[0])
		canvas, err := json.Marshal(reopened)
		if err != nil {
			t.Fatal(err)
		}
		call(t, "PUT", base+"/document", string(canvas), 200, nil)
		var restored canvaspkg.StudyDocument
		call(t, "GET", base+"/document", "", 200, &restored)
		object := restored.Objects[len(restored.Objects)-1]
		if object.Type != "pdfdoc" || object.Source != result.Objects[0].Source {
			t.Fatalf("paged PDF lost during canvas round-trip: %+v", object)
		}
		query := "/pdf-page?page=2&source=" + url.QueryEscape(object.Source)
		var page canvaspkg.StudyPDFPage
		call(t, "GET", base+query, "", 200, &page)
		if page.Count != 2 || !strings.Contains(page.Text, "Second page") {
			t.Fatalf("unexpected page: %+v", page)
		}
		var other canvaspkg.CanvasSummary
		call(t, "POST", "/api/canvases", `{"title":"Other"}`, 200, &other)
		call(t, "GET", "/api/canvases/"+other.ID+query, "", 400, nil)
	})
}
