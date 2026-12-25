package server

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/agent"
	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/events"
	"github.com/walkerkiller/coursive/daemon/internal/library"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestCanvasRoutesBundleAndForkCards(t *testing.T) {
	root := t.TempDir()
	st, err := store.Open(filepath.Join(root, "library.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	lib, err := library.Open(root, st)
	if err != nil {
		t.Fatal(err)
	}
	bus := events.New()
	h := (&Server{Token: "fixture", St: st, Lib: lib, Bus: bus, Agent: &agent.Supervisor{}}).Handler()
	send := func(method, path, body string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(method, path, strings.NewReader(body))
		r.Header.Set("Authorization", "Bearer fixture")
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		return w
	}
	nb, err := lib.CreateCanvas(context.Background(), "复习 A", nil)
	if err != nil {
		t.Fatal(err)
	}
	messages, unsubscribe := bus.Subscribe()
	defer unsubscribe()
	if w := send("PATCH", "/api/canvases/"+url.PathEscape(nb.ID), `{"last_opened_at":1}`); w.Code != 200 {
		t.Fatal(w.Code)
	}
	var opened struct {
		Type string
		Data struct{ ID string }
	}
	for len(messages) > 0 && opened.Type != "canvas_opened" {
		if err = json.Unmarshal(<-messages, &opened); err != nil {
			t.Fatal(err)
		}
	}
	if opened.Type != "canvas_opened" || opened.Data.ID != nb.ID {
		t.Fatal("opaque id lost", opened)
	}
	w := send("GET", "/api/canvases/"+url.PathEscape(nb.ID)+"/bundle", "")
	if w.Code != 200 || w.Header().Get("Content-Type") != "application/zip" || !strings.Contains(w.Header().Get("Content-Disposition"), url.PathEscape("复习 A.coursive")) {
		t.Fatal(w.Code, w.Header(), w.Body.String())
	}
	got := send("POST", "/api/canvases/import-bundle", w.Body.String())
	var s canvas.CanvasSummary
	if got.Code != 200 || json.Unmarshal(got.Body.Bytes(), &s) != nil || s.Title != "复习 A" || s.ID == nb.ID {
		t.Fatal(got.Code, got.Body.String())
	}
	for query, want := range map[string]string{"": "share", "?mode=private": "private", "?mode=archive": "archive", "?media=1": "archive", "?mode=share&media=1": "share"} {
		pkg := send("GET", "/api/canvases/"+url.PathEscape(nb.ID)+"/bundle"+query, "")
		result := send("POST", "/api/canvases/import-bundle", pkg.Body.String())
		var summary struct {
			Mode string `json:"bundle_mode"`
		}
		if result.Code != 200 || json.Unmarshal(result.Body.Bytes(), &summary) != nil || summary.Mode != want {
			t.Fatalf("query %q expected %q, got %d %s", query, want, result.Code, result.Body)
		}
	}
	if w = send("GET", "/api/canvases/nb:missing/bundle", ""); w.Code != http.StatusNotFound {
		t.Fatal(w.Code, w.Body.String())
	}
	if w = send("POST", "/api/canvases/import-bundle", "not a zip"); w.Code != http.StatusBadRequest {
		t.Fatal(w.Code, w.Body.String())
	}
	ctx := context.Background()
	raw := strings.TrimPrefix(nb.ID, "nb:")
	d, err := lib.NotebookCanvas(ctx, raw, nil)
	if err != nil {
		t.Fatal(err)
	}
	d.Objects = append(d.Objects, canvas.StudyObject{ID: "card", Type: "text", Layer: d.Layers[0].ID, Title: "定义", Text: "页表", W: 200, H: 100})
	if _, err = lib.NotebookCanvas(ctx, raw, &d); err != nil {
		t.Fatal(err)
	}
	fork := func(card string) *httptest.ResponseRecorder {
		return send("POST", "/api/canvases/"+url.PathEscape(s.ID)+"/fork-card", `{"source_canvas_id":"`+nb.ID+`","source_card_id":"`+card+`"}`)
	}
	var forked canvas.ForkedCard
	if w = fork("card"); w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &forked) != nil || len(forked.Objects) != 1 || forked.Objects[0].Text != "页表" || forked.Objects[0].Origin.CardID != "card" {
		t.Fatal(w.Code, w.Body.String())
	}
	if w = fork("missing"); w.Code != http.StatusNotFound {
		t.Fatal(w.Code, w.Body.String())
	}
	summary := "页表"
	body := `{"summary":"` + summary + `","mastery":"review"}`
	if w = send("PATCH", "/api/canvases/"+url.PathEscape(nb.ID)+"/memory/cards/card", body); w.Code != 200 {
		t.Fatal(w.Code, w.Body.String())
	}
	var memory canvas.CanvasMemory
	if w = send("GET", "/api/canvases/"+url.PathEscape(nb.ID)+"/memory", ""); w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &memory) != nil || memory.Cards["card"].Mastery != "review" {
		t.Fatal(w.Code, w.Body.String())
	}
	if w = send("PATCH", "/api/canvases/"+url.PathEscape(nb.ID)+"/memory/cards/card", `{"notes":1}`); w.Code != http.StatusBadRequest {
		t.Fatal(w.Code, w.Body.String())
	}
}
