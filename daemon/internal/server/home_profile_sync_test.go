package server

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"net/http/httptest"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	dp "github.com/walkerkiller/coursive/daemon/internal/displayprofile"
	"github.com/walkerkiller/coursive/daemon/internal/sources"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func homeRequest(t *testing.T, s *Server, method, path string, body []byte, status int) *httptest.ResponseRecorder {
	t.Helper()
	req := httptest.NewRequest(method, path, bytes.NewReader(body))
	req.Header.Set("Authorization", "Bearer "+s.Token)
	resp := httptest.NewRecorder()
	s.Handler().ServeHTTP(resp, req)
	if resp.Code != status {
		t.Fatalf("%s %s: %d %s", method, path, resp.Code, resp.Body)
	}
	return resp
}
func homeJSON(t *testing.T, s *Server, method, path string, input, output any) {
	t.Helper()
	body, err := json.Marshal(input)
	if err != nil {
		t.Fatal(err)
	}
	resp := homeRequest(t, s, method, path, body, 200)
	if output != nil {
		if err := json.Unmarshal(resp.Body.Bytes(), output); err != nil {
			t.Fatal(err)
		}
	}
}

func TestHomeStateAcrossThreeReplicasAndBackup(t *testing.T) {
	exchange := t.TempDir()
	device := func() *Server {
		s := folderIntegratedServer(t, exchange)
		s.Sources = &sources.Registry{}
		s.Data.State = s.UserState
		s.Data.MergeState = s.MergeUserState
		return s
	}
	a, b, c := device(), device(), device()
	seedCourse(t, a, "pilot", "Pilot")
	seedLecture(t, a, "pilot", "one", "One")
	seedCourse(t, a, "alpha", "Alpha")
	if _, err := a.Lib.Reindex(t.Context()); err != nil {
		t.Fatal(err)
	}
	course := "/api/courses/pilot"
	homeJSON(t, a, "PATCH", course, map[string]any{"pinned": true, "alias": "Review", "color": "#13AF99"}, nil)
	var notebook, other canvas.CanvasSummary
	homeJSON(t, a, "POST", "/api/canvases", map[string]string{"title": "First"}, &notebook)
	homeJSON(t, a, "POST", "/api/canvases", map[string]string{"title": "Second"}, &other)
	doc, err := a.Lib.StudyCanvas(t.Context(), "one")
	if err != nil {
		t.Fatal(err)
	}
	doc.Objects = append(doc.Objects, canvas.StudyObject{ID: "q", Type: "text", Layer: "main", Text: "Review", W: 160, H: 90})
	if _, err := a.Lib.SaveStudyCanvas(t.Context(), "one", doc); err != nil {
		t.Fatal(err)
	}
	visit := func(s *Server, id string) {
		homeJSON(t, s, "PATCH", "/api/canvases/"+id, map[string]int{"last_opened_at": 1}, nil)
	}
	visit(a, syncCanvasID(t, a, "one"))
	visit(a, notebook.ID)
	p := dp.Default()
	p.Nickname = "Sky"
	p.Frame = "flower"
	p.Tone = 3
	p.ShowQuote = false
	homeJSON(t, a, "PUT", "/api/profile", p, nil)
	photo, err := base64.StdEncoding.DecodeString("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+X2ZkAAAAASUVORK5CYII=")
	if err != nil {
		t.Fatal(err)
	}
	resp := homeRequest(t, a, "PUT", "/api/profile/avatar", photo, 200)
	if err := json.Unmarshal(resp.Body.Bytes(), &p); err != nil {
		t.Fatal(err)
	}
	if p.Kind != "file" || p.Nickname != "Sky" || !dp.Allowed(p.Value) {
		t.Fatal(p)
	}
	oldName := p.Value
	check := func(s *Server, want dp.Profile, pinned bool, first string) {
		t.Helper()
		var got dp.Profile
		homeJSON(t, s, "GET", "/api/profile", nil, &got)
		if !reflect.DeepEqual(got, want) {
			t.Fatalf("profile %+v != %+v", got, want)
		}
		if want.Kind == "file" {
			r := homeRequest(t, s, "GET", "/api/profile/avatar", nil, 200)
			if !bytes.Equal(r.Body.Bytes(), photo) || r.Header().Get("Content-Type") != "image/png" {
				t.Fatal("avatar bytes")
			}
		}
		var courses []store.Course
		homeJSON(t, s, "GET", "/api/courses", nil, &courses)
		if len(courses) != 2 {
			t.Fatal(courses)
		}
		index := 1
		if pinned {
			index = 0
		}
		v := courses[index]
		if v.ID != "pilot" || v.Pinned != pinned || v.Color != "#13AF99" || v.Alias != "Review" {
			t.Fatal(courses)
		}
		var canvases []canvas.CanvasSummary
		homeJSON(t, s, "GET", "/api/canvases", nil, &canvases)
		if len(canvases) != 3 || canvases[0].ID != first {
			t.Fatalf("recent canvases %v; expected %s first", canvases, first)
		}
	}
	syncIntegrated(t, a)
	for _, s := range []*Server{a, b, c} {
		syncIntegrated(t, s)
		check(s, p, true, notebook.ID)
	}
	backup := homeRequest(t, a, "GET", "/api/data/export", nil, 200)
	restored := device()
	var preview struct{ ID string }
	resp = homeRequest(t, restored, "POST", "/api/data/import", backup.Body.Bytes(), 200)
	if err := json.Unmarshal(resp.Body.Bytes(), &preview); err != nil {
		t.Fatal(err)
	}
	homeJSON(t, restored, "POST", "/api/data/import/"+preview.ID+"/apply", map[string]string{"mode": "merge"}, nil)
	check(restored, p, true, notebook.ID)
	homeJSON(t, b, "PATCH", course, map[string]bool{"pinned": false}, nil)
	visit(b, other.ID)
	syncIntegrated(t, b)
	events, stop := a.Bus.Subscribe()
	defer stop()
	round, err := a.Data.Sync(a.Ctx)
	if err != nil || round.Downloaded != 0 || round.Partial {
		t.Fatalf("expected state-only round: %+v, %v", round, err)
	}
	seen := map[string]bool{}
	for len(events) > 0 {
		var event struct{ Type string }
		if err := json.Unmarshal(<-events, &event); err != nil {
			t.Fatal(err)
		}
		seen[event.Type] = true
	}
	if !seen["courses_changed"] || !seen["canvas_changed"] {
		t.Fatal("state-only merge events:", seen)
	}
	p.Kind = "emoji"
	p.Value = "🌱"
	homeJSON(t, b, "PUT", "/api/profile", p, &p)
	syncIntegrated(t, b)
	for _, s := range []*Server{a, b, c} {
		syncIntegrated(t, s)
		check(s, p, false, other.ID)
		if _, err := os.Lstat(filepath.Join(s.Data.Roots.Data, "profile", oldName)); !os.IsNotExist(err) {
			t.Fatal("old avatar remains", err)
		}
	}
	p.Kind = "url"
	p.Value = "file:///invalid"
	bad, _ := json.Marshal(p)
	homeRequest(t, a, "PUT", "/api/profile", bad, 400)
	homeRequest(t, a, "PUT", "/api/profile/avatar", bytes.Repeat([]byte{0}, dp.AvatarLimit+1), 413)
	homeRequest(t, a, "PUT", "/api/profile/avatar", []byte("plain"), 400)
	p.Kind = "file"
	p.Value = "avatar-" + strings.Repeat("0", 64) + ".txt"
	bad, _ = json.Marshal(p)
	homeRequest(t, a, "PUT", "/api/profile", bad, 400)
}

func TestProfileCompareAndSwap(t *testing.T) {
	s := folderIntegratedServer(t, t.TempDir())
	handler := s.Handler()
	p := dp.Default()
	p.Nickname = "Legacy"
	var seeded dp.Profile
	homeJSON(t, s, "PUT", "/api/profile?expected_updated_at=0&adopt=1", p, &seeded)
	if seeded.UpdatedAt != dp.AdoptedVersion {
		t.Fatal(seeded)
	}
	p.Nickname = "New nickname"
	meta, err := json.Marshal(p)
	if err != nil {
		t.Fatal(err)
	}
	photo := []byte("GIF89a edited photo")
	start := make(chan struct{})
	results := make(chan int, 2)
	for url, body := range map[string][]byte{"/api/profile": meta, "/api/profile/avatar": photo} {
		go func() {
			req := httptest.NewRequest("PUT", url+"?expected_updated_at=1", bytes.NewReader(body))
			req.Header.Set("Authorization", "Bearer "+s.Token)
			res := httptest.NewRecorder()
			<-start
			handler.ServeHTTP(res, req)
			results <- res.Code
		}()
	}
	close(start)
	codes := map[int]int{}
	for range 2 {
		codes[<-results]++
	}
	if codes[200] != 1 || codes[412] != 1 {
		t.Fatal(codes)
	}
	var got dp.Profile
	homeJSON(t, s, "GET", "/api/profile", nil, &got)
	if got.UpdatedAt <= seeded.UpdatedAt {
		t.Fatal(got)
	}
	if got.Kind == "file" {
		res := homeRequest(t, s, "GET", "/api/profile/avatar", nil, 200)
		if !bytes.Equal(res.Body.Bytes(), photo) || got.Nickname != "Legacy" {
			t.Fatal(got)
		}
	} else if got.Nickname != "New nickname" {
		t.Fatal(got)
	}
	homeRequest(t, s, "PUT", "/api/profile/avatar?expected_updated_at=0&adopt=1", photo, 412)
}

func TestProfileRetainsNewerPeerFields(t *testing.T) {
	s := folderIntegratedServer(t, t.TempDir())
	photo := []byte{0xff, 0xd8, 0xff, 0xe0}
	body := homeRequest(t, s, "PUT", "/api/profile/avatar?expected_updated_at=0&adopt=1", photo, 200).Body
	var p dp.Profile
	if err := json.Unmarshal(body.Bytes(), &p); err != nil {
		t.Fatal(err)
	}
	if p.UpdatedAt != dp.AdoptedVersion || !strings.HasSuffix(p.Value, ".jpg") {
		t.Fatal(p)
	}
	alias := strings.TrimSuffix(p.Value, ".jpg") + ".jpeg"
	if _, err := dp.ValidateFile(alias, photo); err == nil || dp.Allowed(alias) {
		t.Fatal(alias)
	}
	file := filepath.Join(s.Data.Roots.Data, "profile", dp.Document)
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(body.Bytes(), &fields); err != nil {
		t.Fatal(err)
	}
	fields["future_theme"] = json.RawMessage(`{"palette":[1,2]}`)
	original, err := json.Marshal(fields)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(file, original, 0600); err != nil {
		t.Fatal(err)
	}
	homeRequest(t, s, "PUT", "/api/profile", original, 400)
	p.Nickname = "Changed"
	homeJSON(t, s, "PUT", "/api/profile?expected_updated_at=1", p, nil)
	after, _, err := dp.ReadLocal(file, dp.Document)
	if err != nil {
		t.Fatal(err)
	}
	var updated map[string]json.RawMessage
	if err := json.Unmarshal(after, &updated); err != nil || !bytes.Equal(updated["future_theme"], fields["future_theme"]) {
		t.Fatal(string(after), err)
	}
}
