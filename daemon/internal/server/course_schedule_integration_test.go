package server

import (
	"bytes"
	"encoding/json"
	"net/http/httptest"
	"net/url"
	"path/filepath"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/lms"
	"github.com/walkerkiller/coursive/daemon/internal/sources"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// A real course, schedule and HTTP router with one simulated campus provider.
func TestCourseScheduleHTTP(t *testing.T) {
	s := folderIntegratedServer(t, t.TempDir())
	course, err := s.Lib.CreateLocalCourse(t.Context(), "Course", "")
	if err != nil {
		t.Fatal(err)
	}
	due := time.Now().Add(48 * time.Hour)
	platform := &lmsTestPlatform{assignments: []sources.Assignment{{ID: "essay", Course: "c1", Title: "Essay", DueAt: &due}}}
	s.LMS = &lms.Service{Path: filepath.Join(s.Data.Roots.Data, "lms.json"), Sources: func() []lms.Source {
		return []lms.Source{{ID: "demo/main", Title: "Demo", Platform: platform}}
	}}
	h := s.Handler()
	call := func(method, path string, in, out any) {
		t.Helper()
		b, err := json.Marshal(in)
		if err != nil {
			t.Fatal(err)
		}
		req := httptest.NewRequest(method, path, bytes.NewReader(b))
		req.Header.Set("Authorization", "Bearer "+s.Token)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		if w.Code != 200 || json.Unmarshal(w.Body.Bytes(), out) != nil {
			t.Fatalf("%s: %d %s", path, w.Code, w.Body.String())
		}
	}
	apply := func(kind, action string) {
		t.Helper()
		in := map[string]string{"kind": kind}
		if kind == "ics" {
			in["spaceId"] = s.courseTarget(course.ID)
			in["data"] = "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Reading//EN\r\nBEGIN:VEVENT\r\nUID:exam\r\nDTSTART;TZID=Asia/Shanghai:20270101T110000\r\nSUMMARY:Review\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n"
		}
		var view lms.AssignmentReview
		call("POST", "/api/schedule/import", in, &view)
		if len(view.Changes) != 1 || view.Changes[0].Action != action || view.Token == "" {
			t.Fatalf("%s expected %s: %+v", kind, action, view)
		}
		in["token"] = view.Token
		call("POST", "/api/schedule/import", in, &view)
		// Retry the exact request after auto-linking has run.
		call("POST", "/api/schedule/import", in, &view)
	}
	check := func(n int) {
		t.Helper()
		var entries []store.ScheduleItem
		call("GET", "/api/schedule?course_id="+url.QueryEscape(course.ID), nil, &entries)
		if len(entries) != n {
			t.Fatalf("expected %d entries, got %+v", n, entries)
		}
		for _, v := range entries {
			if v.CourseID != course.ID {
				t.Fatalf("lost course: %+v", v)
			}
		}
	}
	apply("ics", "add")
	apply("ics", "skip")
	check(1)
	apply("lms", "add")
	apply("lms", "skip")
	check(2)
	later := due.Add(24 * time.Hour)
	platform.assignments[0].DueAt = &later
	apply("lms", "update")
	check(2)
	platform.assignments = []sources.Assignment{}
	apply("lms", "cancel")
	check(1)
}
