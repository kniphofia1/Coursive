package server

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/events"
	"github.com/walkerkiller/coursive/daemon/internal/library"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func scheduleFixture(t *testing.T) (*Server, func(method, path, body string) *httptest.ResponseRecorder) {
	t.Helper()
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
	server := &Server{Token: "schedule-test", St: st, Lib: lib, Bus: events.New()}
	router := server.Handler()
	return server, func(method, path, body string) *httptest.ResponseRecorder {
		req := httptest.NewRequest(method, path, strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer schedule-test")
		w := httptest.NewRecorder()
		router.ServeHTTP(w, req)
		return w
	}
}

func TestScheduleAPIRollsBackWhenSnapshotCannotBeWritten(t *testing.T) {
	for _, method := range []string{http.MethodPost, http.MethodPatch, http.MethodDelete} {
		t.Run(method, func(t *testing.T) {
			s, call := scheduleFixture(t)
			ctx := context.Background()
			const endpoint = "/api/schedule"
			const entry = `{"title":"考试","due_date":"2026-12-05","kind":"exam"}`
			path, body := endpoint, entry
			var previous []store.ScheduleItem
			if method != http.MethodPost {
				w := call(http.MethodPost, endpoint, entry)
				var out struct{ Item store.ScheduleItem }
				if err := json.Unmarshal(w.Body.Bytes(), &out); w.Code != 200 || err != nil || out.Item.ID == "" {
					t.Fatalf("setup POST: %d %s", w.Code, w.Body.String())
				}
				path += "/" + out.Item.ID
				body = `{"done":true}`
				previous = []store.ScheduleItem{out.Item}
			}
			if err := os.Remove(s.Lib.Abs(s.Lib.Native.Snapshot().Personal().Dir() + "/space.json")); err != nil {
				t.Fatal(err)
			}
			if err := os.Mkdir(s.Lib.Abs(s.Lib.Native.Snapshot().Personal().Dir()+"/space.json"), 0700); err != nil {
				t.Fatal(err)
			}
			inbound, unsubscribe := s.Bus.Subscribe()
			defer unsubscribe()
			if w := call(method, path, body); w.Code < 400 {
				t.Errorf("reported success despite a blocked snapshot: %d %s", w.Code, w.Body.String())
			}
			current, err := s.St.Schedule(ctx, store.ScheduleQuery{})
			if err != nil || len(current) != len(previous) || (len(current) == 1 && current[0] != previous[0]) {
				t.Errorf("mutation leaked into the index: %+v, %v", current, err)
			}
			select {
			case event := <-inbound:
				t.Errorf("emitted an event for an uncommitted change: %s", event)
			default:
			}
		})
	}
}

func TestScheduleSnapshotKeepsItemsPastAPIReadLimit(t *testing.T) {
	s, call := scheduleFixture(t)
	// Populate the index in one statement. The real HTTP write still owns publication.
	_, err := s.St.DB.Exec(`WITH RECURSIVE seed(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM seed WHERE i<1000)
INSERT INTO schedule(id,title,due_date,created_at,updated_at) SELECT printf('item-%04d',i), '已有日程', '2026-12-01', 1, 1 FROM seed`)
	if err != nil {
		t.Fatal(err)
	}
	w := call(http.MethodPost, "/api/schedule", `{"title":"超过界面上限的日程","due_date":"2026-12-05"}`)
	var out struct{ Item store.ScheduleItem }
	if err := json.Unmarshal(w.Body.Bytes(), &out); w.Code != 200 || err != nil || out.Item.ID == "" {
		t.Fatalf("POST: %d %s", w.Code, w.Body.String())
	}
	visible, err := s.St.Schedule(context.Background(), store.ScheduleQuery{})
	if err != nil || len(visible) != 1000 {
		t.Fatalf("unexpected public list size: %d, %v", len(visible), err)
	}
	for _, item := range visible {
		if item.ID == out.Item.ID {
			t.Fatal("fixture was not beyond the capped list")
		}
	}
	path := "/api/schedule/" + out.Item.ID
	w = call(http.MethodGet, path, "")
	var read store.ScheduleItem
	if err := json.Unmarshal(w.Body.Bytes(), &read); w.Code != 200 || err != nil || read.ID != out.Item.ID {
		t.Fatalf("exact GET: %d %s", w.Code, w.Body.String())
	}
	w = call(http.MethodGet, "/api/schedule/missing", "")
	if w.Code != http.StatusNotFound {
		t.Fatalf("missing GET: %d %s", w.Code, w.Body.String())
	}
	unauthed := httptest.NewRecorder()
	s.Handler().ServeHTTP(unauthed, httptest.NewRequest(http.MethodGet, path, nil))
	if unauthed.Code != http.StatusUnauthorized {
		t.Fatalf("unauthenticated GET: %d", unauthed.Code)
	}
	const changedTitle = "用户移动到复习计划"
	w = call(http.MethodPatch, path, `{"title":"`+changedTitle+`"}`)
	if w.Code != http.StatusOK {
		t.Fatalf("manual PATCH: %d %s", w.Code, w.Body.String())
	}
	file := s.Lib.Abs(s.Lib.Native.Snapshot().Personal().Dir() + "/space.json")
	previous, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}
	stale, err := json.Marshal(map[string]any{"done": true, "base": read})
	if err != nil {
		t.Fatal(err)
	}
	w = call(http.MethodPatch, path, string(stale))
	if w.Code != http.StatusConflict {
		t.Fatalf("stale PATCH: %d %s", w.Code, w.Body.String())
	}
	if after, err := os.ReadFile(file); err != nil || string(after) != string(previous) {
		t.Fatalf("stale PATCH changed persisted schedule: %v", err)
	}
	indexed, err := s.St.ScheduleItem(t.Context(), out.Item.ID)
	if err != nil || indexed.Title != changedTitle || indexed.Done {
		t.Fatalf("stale PATCH changed indexed schedule: %+v, %v", indexed, err)
	}
	if _, err := s.St.DB.Exec("DELETE FROM schedule"); err != nil {
		t.Fatal(err)
	}
	n, err := s.Lib.Reindex(context.Background())
	if err != nil || n != 1001 {
		t.Errorf("reindex restored %d rows, want %d: %v", n, 1001, err)
	}
	restored, err := s.St.ScheduleItem(context.Background(), out.Item.ID)
	if err != nil || restored.Title != changedTitle || restored.Done {
		t.Fatalf("last schedule item not restored: %+v, %v", restored, err)
	}
}

func TestScheduleAgentCreateKeepsScopeAndSettlesConcurrentDuplicates(t *testing.T) {
	s, call := scheduleFixture(t)
	const endpoint = "/api/schedule"
	parse := func(w *httptest.ResponseRecorder) (store.ScheduleItem, bool) {
		t.Helper()
		var out struct {
			Item      store.ScheduleItem
			Duplicate bool
		}
		if err := json.Unmarshal(w.Body.Bytes(), &out); w.Code != 200 || err != nil || out.Item.ID == "" {
			t.Fatalf("POST: %d %s", w.Code, w.Body.String())
		}
		return out.Item, out.Duplicate
	}
	course, _ := parse(call(http.MethodPost, endpoint, `{"title":"期末考试","due_date":"2026-12-05","course_id":"os"}`))
	inbound, unsubscribe := s.Bus.Subscribe()
	defer unsubscribe()
	start := make(chan struct{})
	results := make(chan *httptest.ResponseRecorder, 12)
	for range cap(results) {
		go func() {
			<-start
			results <- call(http.MethodPost, endpoint, `{"title":"期末，考试","due_date":"2026-12-05","source":"agent"}`)
		}()
	}
	close(start)
	var globalID string
	created := 0
	all := make([]*httptest.ResponseRecorder, 0, cap(results))
	for range cap(results) {
		all = append(all, <-results)
	}
	for _, response := range all {
		item, duplicate := parse(response)
		if item.CourseID != "" || item.ID == course.ID || globalID != "" && item.ID != globalID {
			t.Fatalf("created or matched an item outside the one global item: %+v", item)
		}
		globalID = item.ID
		if !duplicate {
			created++
		}
	}
	if created != 1 {
		t.Fatalf("want a single creation, got %d", created)
	}
	if len(inbound) != 1 {
		t.Fatalf("want one change event, got %d", len(inbound))
	}
	manual, duplicate := parse(call(http.MethodPost, endpoint, `{"title":"期末考试","due_date":"2026-12-05"}`))
	if duplicate || manual.ID == globalID || manual.ID == course.ID {
		t.Fatalf("user creation was deduplicated: %+v", manual)
	}
}

func TestScheduleAgentDeduplicationReadsPastPublicListLimit(t *testing.T) {
	s, call := scheduleFixture(t)
	_, err := s.St.DB.Exec(`WITH RECURSIVE seed(i) AS (SELECT 1 UNION ALL SELECT i+1 FROM seed WHERE i<1000)
INSERT INTO schedule(id,title,due_date,created_at,updated_at) SELECT printf('item-%04d',i), '占位', '2026-12-05', 1, 1 FROM seed`)
	if err != nil {
		t.Fatal(err)
	}
	existing := store.ScheduleItem{ID: "z-target", Kind: "task", Source: "user", Title: "最后一条", DueDate: "2026-12-05", CreatedAt: 1}
	if err = s.St.PutScheduleItem(context.Background(), existing); err != nil {
		t.Fatal(err)
	}
	w := call(http.MethodPost, "/api/schedule", `{"title":"最后一条","due_date":"2026-12-05","source":"agent"}`)
	var out struct {
		Item      store.ScheduleItem
		Duplicate bool
	}
	if err = json.Unmarshal(w.Body.Bytes(), &out); w.Code != 200 || err != nil || !out.Duplicate || out.Item.ID != existing.ID {
		t.Fatalf("failed to match beyond the public cap: %d %s", w.Code, w.Body.String())
	}
	if len(s.Lib.Native.Snapshot().Personal().Schedule) != 0 {
		t.Fatal("duplicate changed snapshot")
	}
}

func TestConfirmedScheduleDeleteUsesTheCurrentDurableRow(t *testing.T) {
	s, call := scheduleFixture(t)
	const endpoint = "/api/schedule"
	w := call(http.MethodPost, endpoint, `{"title":"复习","due_date":"2026-12-05","source":"agent"}`)
	var created struct{ Item store.ScheduleItem }
	if err := json.Unmarshal(w.Body.Bytes(), &created); w.Code != 200 || err != nil || created.Item.ID == "" {
		t.Fatalf("POST: %d %s", w.Code, w.Body.String())
	}
	id := created.Item.ID
	path := endpoint + "/" + id + "/confirmed-delete"
	remove := func(path string, base store.ScheduleItem, want int) {
		t.Helper()
		body, err := json.Marshal(map[string]any{"base": base})
		if err != nil {
			t.Fatal(err)
		}
		if w := call(http.MethodPost, path, string(body)); w.Code != want {
			t.Fatalf("confirmed delete: got %d want %d: %s", w.Code, want, w.Body.String())
		}
	}
	w = call(http.MethodPatch, endpoint+"/"+id, `{"title":"改过的复习"}`)
	var current store.ScheduleItem
	if err := json.Unmarshal(w.Body.Bytes(), &current); w.Code != 200 || err != nil || current.Title != "改过的复习" {
		t.Fatalf("PATCH: %d %s", w.Code, w.Body.String())
	}
	file := s.Lib.Abs(s.Lib.Native.Snapshot().Personal().Dir() + "/space.json")
	prior, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}
	remove(path, created.Item, http.StatusConflict)
	if after, err := os.ReadFile(file); err != nil || string(after) != string(prior) {
		t.Fatalf("stale deletion changed snapshot: %v", err)
	}
	base := current
	base.Source = "user"
	remove(path, base, http.StatusBadRequest)
	remove(endpoint+"/missing/confirmed-delete", current, http.StatusBadRequest)
	base.ID, base.Source = "lms:fixture", "agent"
	remove(endpoint+"/lms:fixture/confirmed-delete", base, http.StatusBadRequest)
	if w := call(http.MethodPost, path, `{"base":{"id":"`+id+`","source":"agent"}}`); w.Code != http.StatusBadRequest {
		t.Fatalf("malformed base: %d %s", w.Code, w.Body.String())
	}
	current.CourseTitle = "a display value from before a course rename"
	remove(path, current, http.StatusOK)
	remove(path, current, http.StatusOK)
	if rows, err := s.St.Schedule(t.Context(), store.ScheduleQuery{}); err != nil || len(rows) != 0 {
		t.Fatalf("deleted row survived: %+v %v", rows, err)
	}
}
