package server

import (
	"bytes"
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/events"
	"github.com/walkerkiller/coursive/daemon/internal/lms"
	"github.com/walkerkiller/coursive/daemon/internal/sources"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// lmsTestPlatform serves a fixed assignment list so the HTTP boundary can be
// exercised without a source-provider process.
type lmsTestPlatform struct {
	assignments []sources.Assignment
}

func (p *lmsTestPlatform) LMSCourses(context.Context) ([]sources.LMSCourse, error) {
	return []sources.LMSCourse{{ID: "c1", Title: "Course"}}, nil
}

func (p *lmsTestPlatform) Assignments(context.Context, string) ([]sources.Assignment, error) {
	return slices.Clone(p.assignments), nil
}

func (p *lmsTestPlatform) Announcements(context.Context, []string, time.Time) ([]sources.Announcement, error) {
	return nil, nil
}

func (p *lmsTestPlatform) LMSFiles(context.Context, string) ([]sources.File, error) {
	return nil, nil
}

func (p *lmsTestPlatform) LMSFileAddress(context.Context, sources.File) (sources.Address, error) {
	return sources.Address{}, nil
}

func lmsScheduleTestServer(t *testing.T, assignments []sources.Assignment) (*Server, *lmsTestPlatform) {
	t.Helper()
	root := t.TempDir()
	st, err := store.Open(filepath.Join(root, "library.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	platform := &lmsTestPlatform{assignments: assignments}
	svc := &lms.Service{Path: filepath.Join(root, "lms.json"), Sources: func() []lms.Source {
		return []lms.Source{{ID: "demo/main", Title: "Demo", Platform: platform}}
	}}
	if err := svc.Sync(context.Background()); err != nil {
		t.Fatal(err)
	}
	return &Server{Token: "test", St: st, Bus: events.New(), LMS: svc}, platform
}

// Marking an assignment done must be acknowledged and persisted even when
// the assignment is visible only in its platform course.
func TestPatchLMSAssignmentDoneWithoutDueDate(t *testing.T) {
	due := time.Now().Add(time.Hour)
	s, _ := lmsScheduleTestServer(t, []sources.Assignment{
		{ID: "due", Course: "c1", Title: "Due", DueAt: &due},
		{ID: "no-due", Course: "c1", Title: "No due"},
	})
	h := s.Handler()
	for _, id := range []string{"lms:demo/main:due", "lms:demo/main:no-due"} {
		req := httptest.NewRequest(http.MethodPatch, "/api/schedule/"+url.PathEscape(id), strings.NewReader(`{"done":true}`))
		req.Header.Set("Authorization", "Bearer test")
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		if w.Code != http.StatusOK {
			t.Fatalf("%s: PATCH returned %d: %s", id, w.Code, w.Body.String())
		}
		var got map[string]any
		if err := json.Unmarshal(w.Body.Bytes(), &got); err != nil {
			t.Fatal(err)
		}
		if got["id"] != id || got["done"] != true {
			t.Fatalf("%s: unexpected response %v", id, got)
		}
	}
	// The override must survive a daemon restart; the platform is not changed.
	reloaded := &lms.Service{Path: s.LMS.Path}
	for _, id := range []string{"lms:demo/main:due", "lms:demo/main:no-due"} {
		it, err := reloaded.Item(id)
		if err != nil || !it.Done {
			t.Fatalf("%s: done state not persisted: %+v, %v", id, it, err)
		}
	}
}

func TestPatchLMSAssignmentChecksConfirmedStateBeforeWriting(t *testing.T) {
	s, platform := lmsScheduleTestServer(t, []sources.Assignment{{ID: "work", Course: "c1", Title: "Work"}})
	h := s.Handler()
	id := "lms:demo/main:work"
	send := func(method, id string, body map[string]any, want int) map[string]any {
		t.Helper()
		wire, err := json.Marshal(body)
		if err != nil {
			t.Fatal(err)
		}
		req := httptest.NewRequest(method, "/api/schedule/"+url.PathEscape(id), bytes.NewReader(wire))
		req.Header.Set("Authorization", "Bearer test")
		res := httptest.NewRecorder()
		h.ServeHTTP(res, req)
		if res.Code != want {
			t.Fatalf("%s %s returned %d, want %d: %s", method, id, res.Code, want, res.Body.String())
		}
		var out map[string]any
		if err := json.Unmarshal(res.Body.Bytes(), &out); err != nil {
			t.Fatal(err)
		}
		return out
	}
	readState := func() []byte {
		t.Helper()
		b, err := os.ReadFile(s.LMS.Path)
		if err != nil {
			t.Fatal(err)
		}
		return b
	}
	reject := func(body map[string]any, want int) {
		t.Helper()
		before := readState()
		send(http.MethodPatch, id, body, want)
		if !bytes.Equal(before, readState()) {
			t.Fatal("rejected operation changed the persisted state")
		}
	}

	open := send(http.MethodGet, id, nil, http.StatusOK)
	applied := send(http.MethodPatch, id, map[string]any{"done": true, "base": open}, http.StatusOK)
	if applied["done"] != true {
		t.Fatalf("confirm did not mark assignment done: %v", applied)
	}
	undone := send(http.MethodPatch, id, map[string]any{"done": false, "base": applied}, http.StatusOK)
	if undone["done"] != false {
		t.Fatalf("undo did not restore assignment state: %v", undone)
	}
	reject(map[string]any{"done": false, "base": applied}, http.StatusConflict)

	platform.assignments[0].Submitted = true
	if err := s.LMS.Sync(context.Background()); err != nil {
		t.Fatal(err)
	}
	reject(map[string]any{"done": true, "base": open}, http.StatusConflict)
	current := send(http.MethodPatch, id, map[string]any{"done": false}, http.StatusOK)
	platform.assignments[0].Title = "Renamed by provider"
	if err := s.LMS.Sync(context.Background()); err != nil {
		t.Fatal(err)
	}
	reject(map[string]any{"done": true, "base": current}, http.StatusConflict)
	current = send(http.MethodPatch, id, map[string]any{"done": false}, http.StatusOK)
	send(http.MethodDelete, id, nil, http.StatusOK)
	send(http.MethodGet, id, nil, http.StatusNotFound)
	reject(map[string]any{"done": true, "base": current}, http.StatusConflict)
	send(http.MethodPatch, id, map[string]any{"hidden": false}, http.StatusOK)

	reject(map[string]any{"done": true, "base": map[string]any{"source": "lms", "kind": "homework"}}, http.StatusBadRequest)
	reject(map[string]any{"hidden": false, "base": current}, http.StatusBadRequest)
	send(http.MethodPatch, "lms:demo/main:missing", map[string]any{"done": true, "base": current}, http.StatusNotFound)
}

func TestLMSUserChangesStayUnappliedWhenTheStateCannotBeSaved(t *testing.T) {
	s, _ := lmsScheduleTestServer(t, []sources.Assignment{{ID: "work", Course: "c1", Title: "Work"}})
	if err := s.St.UpsertCourse(context.Background(), store.Course{ID: "library", Title: "Library"}); err != nil {
		t.Fatal(err)
	}
	h := s.Handler()
	const id = "lms:demo/main:work"
	schedule := "/api/schedule/" + url.PathEscape(id)
	path := s.LMS.Path
	saved := path + ".saved"
	type view struct {
		visible, done bool
		link          string
	}
	project := func(svc *lms.Service) view {
		t.Helper()
		item, err := svc.Item(id)
		return view{visible: err == nil, done: item.Done, link: svc.LinkedCourse("demo/main", "c1")}
	}
	send := func(method, endpoint, body string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(method, endpoint, strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer test")
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		return w
	}
	check := func(method, endpoint, body string, want view) {
		t.Helper()
		before := project(s.LMS)
		if err := os.Rename(path, saved); err != nil {
			t.Fatal(err)
		}
		if err := os.Mkdir(path, 0700); err != nil {
			t.Fatal(err)
		}
		inbound, unsubscribe := s.Bus.Subscribe()
		defer unsubscribe()
		failed := send(method, endpoint, body)
		if failed.Code != http.StatusInternalServerError || !strings.Contains(failed.Body.String(), "学习平台状态未保存") {
			t.Fatalf("blocked %s %s returned %d: %s", method, endpoint, failed.Code, failed.Body.String())
		}
		if got := project(s.LMS); got != before {
			t.Fatalf("failed write changed live state: got %+v, want %+v", got, before)
		}
		select {
		case event := <-inbound:
			t.Fatalf("failed write published an event: %s", event)
		default:
		}
		if err := os.Remove(path); err != nil {
			t.Fatal(err)
		}
		if err := os.Rename(saved, path); err != nil {
			t.Fatal(err)
		}
		if got := project(&lms.Service{Path: path}); got != before {
			t.Fatalf("failed write changed persisted state: got %+v, want %+v", got, before)
		}
		retry := send(method, endpoint, body)
		if retry.Code != http.StatusOK {
			t.Fatalf("retry %s %s returned %d: %s", method, endpoint, retry.Code, retry.Body.String())
		}
		if live, reloaded := project(s.LMS), project(&lms.Service{Path: path}); live != want || reloaded != want {
			t.Fatalf("retry did not persist the change: live %+v, reloaded %+v, want %+v", live, reloaded, want)
		}
	}
	check(http.MethodPatch, schedule, `{"done":true}`, view{visible: true, done: true})
	check(http.MethodDelete, schedule, "", view{})
	check(http.MethodPatch, schedule, `{"hidden":false}`, view{visible: true, done: true})
	check(http.MethodPut, "/api/lms/link", `{"source":"demo/main","course":"c1","library_course":"library"}`,
		view{visible: true, done: true, link: "library"})
}

func TestLocalNoteConfirmationAndUndo(t *testing.T) {
	s, _ := lmsScheduleTestServer(t, []sources.Assignment{{ID: "work", Course: "c1", Title: "Work"}})
	h := s.Handler()
	send := func(before, after string, want int) {
		raw, _ := json.Marshal(map[string]any{"local_note": after, "base": map[string]string{"local_note": before}})
		r := httptest.NewRequest("PATCH", "/api/lms/items/"+url.PathEscape("lms:demo/main:work"), bytes.NewReader(raw))
		r.Header.Set("Authorization", "Bearer test")
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != want {
			t.Fatal(w.Code, w.Body)
		}
		if want == 200 {
			var item store.ScheduleItem
			if json.Unmarshal(w.Body.Bytes(), &item) != nil || item.LocalNote != after {
				t.Fatal(w.Body)
			}
		}
	}
	send("", "chapter 2", 200)
	send("", "stale", 409)
	send("chapter 2", "", 200)
}
