package server

import (
	"encoding/json"
	"fmt"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
)

func TestScheduledCredentialCanStageButOnlyUserCanApply(t *testing.T) {
	s := folderIntegratedServer(t, t.TempDir())
	s.Data = nil
	s.ScheduledToken = "scheduled-fixture"
	h := s.Handler()
	request := func(token, method, path, body string, want int) string {
		t.Helper()
		r := httptest.NewRequest(method, path, strings.NewReader(body))
		r.Header.Set("Authorization", "Bearer "+token)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != want {
			t.Fatalf("%s %s: %d, want %d: %s", method, path, w.Code, want, w.Body)
		}
		return w.Body.String()
	}

	c, err := s.Lib.CreateNotebook(t.Context(), "Fixture", "")
	if err != nil {
		t.Fatal(err)
	}
	base := "/api/canvases/" + c.ID + "/document"
	drafts := "/api/desk/notebook/" + c.ID + "/drafts/" + strings.Repeat("a", 32)
	doc := request(s.ScheduledToken, "GET", base, "", 200)
	var original board.StudyDocument
	if err := json.Unmarshal([]byte(doc), &original); err != nil {
		t.Fatal(err)
	}
	body := fmt.Sprintf(`{"title":"Review","base":%q,"operations":[{"id":"review","op":"add","x":40,"y":80,"title":"Review","text":"Fixture","layer":%q}]}`, original.BaseHash, original.Layers[0].ID)
	staged := request(s.ScheduledToken, "POST", drafts, body, 200)
	var receipt struct{ State string }
	if err := json.Unmarshal([]byte(staged), &receipt); err != nil || receipt.State != "pending" {
		t.Fatalf("receipt %s", staged)
	}
	for _, target := range []struct{ method, path string }{
		{"PUT", base}, {"POST", drafts + "/accepted"}, {"POST", drafts + "/discarded"},
		{"POST", base + "/commits/old/revert"}, {"PATCH", base + "/memory/cards/old"}, {"PUT", "/api/lectures/old/study-canvas"},
		{"PUT", "/api/notebooks/old/canvas"}, {"PUT", "/api/notes"}, {"POST", "/api/schedule"}, {"POST", "/api/quizzes"},
		{"GET", "/api/lectures/old/media"}, {"POST", "/agent/tasks"}, {"GET", "/api/data/export"},
	} {
		request(s.ScheduledToken, target.method, target.path, "{}", 403)
	}
	request("unknown-fixture", "GET", base, "", 401)
	if got := request(s.Token, "GET", base, "", 200); got != doc {
		t.Fatal("staging changed the accepted document")
	}
	request(s.Token, "POST", drafts+"/accepted", "{}", 200)
	var accepted board.StudyDocument
	got := request(s.ScheduledToken, "GET", base, "", 200)
	if err := json.Unmarshal([]byte(got), &accepted); err != nil || len(accepted.Objects) != len(original.Objects)+1 || accepted.Objects[len(original.Objects)].ID != "review" || accepted.Revision <= original.Revision {
		t.Fatalf("accepted document = %s", got)
	}
}

func TestScheduledImageAccess(t *testing.T) {
	s := folderIntegratedServer(t, t.TempDir())
	s.ScheduledToken = "scheduled-fixture"
	h := s.Handler()
	get := func(path string, want int) string {
		t.Helper()
		r := httptest.NewRequest("GET", "/files/"+path, nil)
		r.Header.Set("Authorization", "Bearer "+s.ScheduledToken)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != want {
			t.Fatalf("%s: %d, want %d", path, w.Code, want)
		}
		return w.Body.String()
	}
	dir := seedCourse(t, s, "c", "C") + "/materials/courseware/"
	putFolderIntegration(t, s.Lib.Root, dir+"diagram.png", "figure")
	if get(dir+"diagram.png", 200) != "figure" {
		t.Fatal("image body")
	}
	get(dir, 404)
	get("library.db", 404)
	putFolderIntegration(t, s.Lib.Root, "private/internal.png", "private")
	get("private/internal.png", 404)
	if err := os.Symlink(filepath.Join(s.Lib.Root, "private"), filepath.Join(s.Lib.Root, "spaces", "alias")); err != nil {
		if os.IsPermission(err) {
			t.Skip("symlink privilege unavailable")
		}
		t.Fatal(err)
	}
	get("spaces/alias/internal.png", 404)
}

func TestScheduledTypedDocumentPermission(t *testing.T) {
	for _, method := range []string{"GET", "PUT", "PATCH", "POST", "DELETE"} {
		if scheduledRoute(method+" /api/canvases/{id}/document") != (method == "GET") {
			t.Fatalf("unexpected scheduled permission for %s", method)
		}
	}
}
