package server

import (
	"encoding/json"
	"fmt"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"
	"testing"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestCanvasManifestWireBudgetAndOwnership(t *testing.T) {
	s := folderIntegratedServer(t, t.TempDir())
	s.HostKey = "fixture-host"
	h := s.Handler()
	send := func(method, path string, host bool) *httptest.ResponseRecorder {
		req := httptest.NewRequest(method, path, nil)
		req.Header.Set("Authorization", "Bearer fixture")
		if host {
			req.Header.Set(HostKeyHeader, s.HostKey)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		return w
	}
	one, err := s.Lib.CreateCanvas(s.Ctx, "索引", nil)
	if err != nil {
		t.Fatal(err)
	}
	two, err := s.Lib.CreateCanvas(s.Ctx, "独立", nil)
	if err != nil {
		t.Fatal(err)
	}
	base := "/api/canvases/" + url.PathEscape(one.ID)
	other := "/api/canvases/" + url.PathEscape(two.ID)
	raw := strings.TrimPrefix(one.ID, "nb:")
	d, err := s.Lib.NotebookCanvas(s.Ctx, raw, nil)
	if err != nil {
		t.Fatal(err)
	}
	layer := d.Layers[0].ID
	for i := range 100 {
		d.Objects = append(d.Objects, board.StudyObject{ID: fmt.Sprintf("c%03d", i), Layer: layer, Type: "text", Title: "卡<&>" + fmt.Sprint(i), Text: "PRIVATE BODY", X: float64(i * 100), W: 80, H: 60})
	}
	d.Objects[0].X = -50000
	d.Connections = []board.StudyConnection{{ID: "edge", From: "c088", To: "c089", Label: "邻近", FromEdge: "right", ToEdge: "left"}}
	if _, err = s.Lib.NotebookCanvas(s.Ctx, raw, &d); err != nil {
		t.Fatal(err)
	}
	if _, err = s.Lib.CreateMaterialDirectory(s.Ctx, one.ID, "讲义"); err != nil {
		t.Fatal(err)
	}
	if _, err = s.Lib.UploadFolderMaterial(s.Ctx, one.ID, "讲义/地址.md", strings.NewReader("PRIVATE ORIGINAL")); err != nil {
		t.Fatal(err)
	}
	w := send("GET", base+"/manifest?x=8800&y=0&w=180&h=60&max_bytes=1024", false)
	var m board.CanvasManifest
	if w.Code != 200 || w.Body.Len() > 1024 || strings.Contains(w.Body.String(), "PRIVATE") || json.Unmarshal(w.Body.Bytes(), &m) != nil {
		t.Fatal(w.Code, w.Body.String())
	}
	if !m.Truncated || len(m.Cards) < 2 || m.Cards[0].ID != "c088" && m.Cards[0].ID != "c089" || len(m.Edges) != 1 || m.Edges[0].ToEdge != "left" || !slices.Contains(m.Files, "讲义/地址.md") {
		t.Fatal(m)
	}
	w = send("GET", base+"/manifest?max_bytes=1024", false)
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &m) != nil || len(m.Cards) == 0 || m.Cards[0].ID != "c000" {
		t.Fatal("missing viewport must preserve document order", w.Body.String())
	}
	for _, query := range []string{"?w=200", "?x=0&y=0&w=0&h=0", "?max_bytes=120", "?x=NaN&y=0&w=1&h=1"} {
		if got := send("GET", base+"/manifest"+query, false); got.Code != 400 {
			t.Fatal(query, got.Code)
		}
	}
	if got := send("GET", other+"/manifest", false); got.Code != 200 {
		t.Fatal(got.Body.String())
	}
	if _, err := os.Stat(filepath.Join(s.Lib.Root, "notebooks", strings.TrimPrefix(two.ID, "nb:"), "materials")); !os.IsNotExist(err) {
		t.Fatal("manifest created a material directory", err)
	}
	putFolderIntegration(t, s.Data.Roots.Data, "agent/sessions-meta.json", `{"existing":{"kind":"chat","extra":true}}`)
	putAssistantLog(t, s, "legacy", "{\"type\":\"session\",\"id\":\"legacy\"}\n")
	if got := send("PUT", base+"/sessions/no-key", false); got.Code != 403 {
		t.Fatal(got.Code)
	}
	for _, id := range []string{"existing", "legacy"} {
		if got := send("PUT", base+"/sessions/"+id, true); got.Code != 409 {
			t.Fatal(id, got.Code, got.Body.String())
		}
	}
	var wg sync.WaitGroup
	for i := range 20 {
		wg.Add(1)
		go func() {
			defer wg.Done()
			w := send("PUT", base+fmt.Sprintf("/sessions/s%02d", i), true)
			if w.Code != 200 {
				t.Error(w.Code, w.Body.String())
			}
		}()
	}
	wg.Wait()
	if got := send("PUT", base+"/sessions/s00", true); got.Code != 200 {
		t.Fatal(got.Code)
	}
	if got := send("PUT", other+"/sessions/s00", true); got.Code != 409 {
		t.Fatal(got.Code)
	}
	var list struct{ Sessions []string }
	w = send("GET", base+"/sessions", false)
	if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), &list) != nil || len(list.Sessions) != 20 || !slices.IsSorted(list.Sessions) {
		t.Fatal(w.Code, w.Body.String())
	}
	if w = send("GET", other+"/sessions", false); w.Code != 200 || strings.Contains(w.Body.String(), "s00") {
		t.Fatal(w.Code, w.Body.String())
	}
}

func TestCanvasSessionOwnerAfterRemovingPack(t *testing.T) {
	s := folderIntegratedServer(t, t.TempDir())
	s.HostKey = "fixture-host"
	if err := s.St.UpsertCourse(s.Ctx, store.Course{ID: "course", Title: "Course"}); err != nil {
		t.Fatal(err)
	}
	canvas, err := s.Lib.CreateCanvas(s.Ctx, "笔记", []string{"course"})
	if err != nil {
		t.Fatal(err)
	}
	base := "/api/canvases/" + url.PathEscape(canvas.ID) + "/sessions/"
	h := s.Handler()
	put := func(path, body string) int {
		req := httptest.NewRequest("PUT", path, strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer fixture")
		req.Header.Set(HostKeyHeader, s.HostKey)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		return w.Code
	}
	if got := put(base+"attached", ""); got != 200 {
		t.Fatal(got)
	}
	packs := []string{}
	if _, err := s.Lib.PatchCanvas(s.Ctx, canvas.ID, board.CanvasPatch{PackIDs: &packs}); err != nil {
		t.Fatal(err)
	}
	if got := put(base+"attached", ""); got != 200 {
		t.Fatal(got)
	}
	raw, err := os.ReadFile(filepath.Join(s.Data.Roots.Data, "agent", "sessions-meta.json"))
	if err != nil {
		t.Fatal(err)
	}
	var meta map[string]map[string]any
	if err := json.Unmarshal(raw, &meta); err != nil || meta["attached"]["course_id"] != "course" {
		t.Fatal(string(raw), err)
	}

	for _, tc := range []struct {
		id     string
		status int
	}{
		{"id:with:colon", 200}, {strings.Repeat("a", 100), 200}, {strings.Repeat("b", 101), 200},
		{strings.Repeat("c", 256), 200}, {strings.Repeat("d", 257), 400}, {"a/b", 400}, {"a\\b", 400}, {"a\nb", 400},
	} {
		for _, route := range []string{base, "/api/agent/session-metadata/"} {
			// Distinct valid IDs avoid confusing ownership conflicts with ID validation.
			id := tc.id
			if route != base {
				id = "z" + id[1:]
			}
			if got := put(route+url.PathEscape(id), `{"kind":"chat"}`); got != tc.status {
				t.Errorf("%s (%q): status %d, want %d", route, id, got, tc.status)
			}
		}
	}
}

func TestMaterialPassageReportsMissingAndUnpreparedSeparately(t *testing.T) {
	s := folderIntegratedServer(t, t.TempDir())
	canvas, err := s.Lib.CreateCanvas(s.Ctx, "PDF", nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = s.Lib.UploadFolderMaterial(s.Ctx, canvas.ID, "paper.pdf", strings.NewReader("PDF fixture")); err != nil {
		t.Fatal(err)
	}
	for name, status := range map[string]int{"paper.pdf": 409, "missing.pdf": 404} {
		r := httptest.NewRequest("GET", "/api/canvases/"+url.PathEscape(canvas.ID)+"/folder/passage?path="+name, nil)
		r.Header.Set("Authorization", "Bearer fixture")
		w := httptest.NewRecorder()
		s.Handler().ServeHTTP(w, r)
		if w.Code != status || (status == 409 && !strings.Contains(w.Body.String(), "解析 PDF")) {
			t.Fatal(name, w.Code, w.Body.String())
		}
	}
}
