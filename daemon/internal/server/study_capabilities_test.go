package server

import (
	"encoding/json"
	"errors"
	"maps"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/store"
)

type studyResult struct {
	State, Reason string
	Receipt       string `json:"receipt_id"`
	Values        struct {
		NoteID    string `json:"note_id"`
		CourseID  string `json:"course_id"`
		LectureID string `json:"lecture_id"`
		Title     string
		Note      store.Note
		Notes     []store.Note
		Chapters  []store.Chapter
		Slides    []studySlide
		Current   *studySlide
	}
}

func (f *appFixture) studyCall(key, id, request string, args any, want string) studyResult {
	f.t.Helper()
	body := struct {
		ID      string `json:"id"`
		Request string `json:"request_id"`
		Args    any    `json:"args"`
	}{id, request, args}
	status := 200
	switch want {
	case "invalid":
		status = 400
	case "conflict":
		status = 409
	}
	raw, err := json.Marshal(f.tool(key, "call_capability", body, status))
	var got studyResult
	if err != nil || json.Unmarshal(raw, &got) != nil {
		f.t.Fatal(err, string(raw))
	}
	if status == 200 && (got.State != want || (want == "refused" || want == "stale") && got.Reason == "") {
		f.t.Fatalf("%s: want %s, got %s", id, want, raw)
	}
	if changed := want == "done" && strings.HasSuffix(id, ".write"); changed != receiptPattern.MatchString(got.Receipt) {
		f.t.Fatalf("%s %s: unexpected receipt %q", id, want, got.Receipt)
	}
	return got
}

func (f *appFixture) undoStudy(key, receipt string, retained ...string) {
	f.t.Helper()
	raw, _ := json.Marshal(f.tool(key, "undo_action", map[string]string{"receipt_id": receipt}, 200))
	var got struct {
		Undone   bool
		Retained []string
	}
	if json.Unmarshal(raw, &got) != nil || !got.Undone || !slices.Equal(got.Retained, retained) {
		f.t.Fatalf("expected undo retaining %v, got %s", retained, raw)
	}
}

// Rebuild the server with just the same catalog session and library. Receipt
// replay must not depend on any in-memory command or action.
func (f *appFixture) reopenStudyGateway() {
	f.t.Helper()
	old := f.server
	s := &Server{Token: old.Token, St: old.St, Lib: old.Lib, Bus: old.Bus, Ctx: old.Ctx}
	if err := s.loadDeskTrust(old.bridge.trustPath); err != nil {
		f.t.Fatal(err)
	}
	s.bridge.enabled = true
	s.bridge.grants = maps.Clone(old.bridge.grants)
	f.server, f.handler = s, s.Handler()
}

func TestStudyCapabilitiesDiscoveryAndTrust(t *testing.T) {
	f := newAppFixture(t)
	calls := map[string]map[string]string{
		"outline.read":  {"lecture_id": "math-1"},
		"outline.write": {"lecture_id": "math-1", "text": "00:00-01:00 Introduction"},
		"note.read":     {"course_id": "math"},
		"note.write":    {"course_id": "math", "title": "Notes", "body": "Content"},
		"slides.read":   {"lecture_id": "math-1"},
	}
	key := f.grant()["key"].(string)
	for id := range calls {
		raw, _ := json.Marshal(f.tool(key, "find_capabilities", map[string]string{"query": id}, 200))
		var found struct{ Capabilities []capabilitySummary }
		if json.Unmarshal(raw, &found) != nil || len(found.Capabilities) != 1 || found.Capabilities[0].ID != id || found.Capabilities[0].Use != "call_capability" {
			t.Fatalf("find %s: %s", id, raw)
		}
		raw, _ = json.Marshal(f.tool(key, "describe_capability", map[string]string{"id": id}, 200))
		var d struct {
			ID, Use string
			Input   argSchema
		}
		if json.Unmarshal(raw, &d) != nil || d.ID != id || d.Use != "call_capability" || d.Input.Properties["lecture_id"] == nil {
			t.Fatalf("describe %s: %s", id, raw)
		}
	}
	for _, trust := range []string{"ask", "canvas"} {
		f.policy(trust)
		key = f.grant()["key"].(string)
		for id, args := range calls {
			f.studyCall(key, id, "", args, "refused")
		}
	}
	f.policy("full")
	key = f.grant()["key"].(string)
	for _, tc := range []struct {
		id   string
		args map[string]string
	}{
		{"outline.read", nil},
		{"outline.write", map[string]string{"lecture_id": "math-1", "text": "no chapters"}},
		{"outline.read", map[string]string{"lecture_id": "absent"}},
		{"note.read", nil},
		{"note.read", map[string]string{"course_id": "absent"}},
		{"note.read", map[string]string{"lecture_id": "absent"}},
		{"note.read", map[string]string{"note_id": "absent"}},
		{"note.write", map[string]string{"title": "X", "body": "B"}},
		{"note.write", map[string]string{"note_id": "absent", "body": "B"}},
		{"note.write", map[string]string{"course_id": "math", "lecture_id": "science-1", "title": "X", "body": "B"}},
		{"slides.read", map[string]string{"lecture_id": "absent"}},
	} {
		f.studyCall(key, tc.id, "", tc.args, "refused")
	}
}

func TestStudyCapabilityInputBounds(t *testing.T) {
	f := newAppFixture(t)
	f.policy("full")
	key := f.grant()["key"].(string)
	for _, row := range []string{
		`{"start_sec":0}`, `{"title":"X","start_sec":-1}`, `{"title":"X","start_sec":1.1}`,
		`{"title":"X","start_sec":1,"extra":true}`, `{"title":"X","start_sec":1,"summary":2}`, `"bad"`,
		strings.Repeat(`{"title":"X","start_sec":1},`, 200) + `{"title":"X","start_sec":1}`,
	} {
		f.studyCall(key, "outline.write", "", json.RawMessage(`{"lecture_id":"math-1","chapters":[`+row+`]}`), "invalid")
	}
	f.studyCall(key, "outline.write", "", map[string]string{"lecture_id": "math-1", "text": strings.Repeat("x", 65537)}, "invalid")
	f.studyCall(key, "note.write", "", map[string]string{"course_id": "math", "title": "T", "body": strings.Repeat("x", 262145)}, "invalid")
	f.studyCall(key, "app.open", "", map[string]string{"target": "note", "note_id": strings.Repeat("字", 86)}, "invalid")
	f.studyCall(key, "slides.read", "", json.RawMessage(`{"lecture_id":"math-1","at_sec":-1}`), "invalid")
	schema := argSchema{Type: "array", MinItems: new(1), Items: &argSchema{Type: "boolean"}}
	if schema.problem("items", []any{}) == "" || schema.problem("items", []any{true}) != "" {
		t.Fatal("array minimum")
	}
}

func TestOutlineCapabilityReplayAndUndo(t *testing.T) {
	f := newAppFixture(t)
	f.policy("full")
	key := f.grant()["key"].(string)
	read := func() []store.Chapter {
		return f.studyCall(key, "outline.read", "", map[string]string{"lecture_id": "math-1"}, "done").Values.Chapters
	}
	first := map[string]string{"lecture_id": "math-1", "text": "00:00-01:00 Intro"}
	create := f.studyCall(key, "outline.write", "a", first, "done")
	before := read()
	if len(before) != 1 || before[0].Title != "Intro" {
		t.Fatal(before)
	}
	next := json.RawMessage(`{"lecture_id":"math-1","chapters":[{"title":" Next ","start_sec":30,"summary":"Examples"},{"start_sec":3,"title":"Basics"}]}`)
	edit := f.studyCall(key, "outline.write", "b", next, "done")
	if got := read(); len(got) != 2 || got[0].Title != "Basics" || got[0].StartMs != 0 || got[1].StartMs != 30000 || got[1].Title != "Next — Examples" {
		t.Fatal(got)
	}
	f.studyCall(key, "outline.write", "c", next, "unchanged")
	f.studyCall(key, "outline.write", "b", first, "conflict")
	f.undoStudy(key, edit.Receipt)
	if got := read(); !slices.Equal(got, before) {
		t.Fatal(got)
	}
	f.decide(create.Receipt, "undo")
	if got := read(); len(got) != 0 {
		t.Fatal(got)
	}
	lec, err := f.server.St.Lecture(t.Context(), "math-1")
	if err != nil || lec.Dir == "" {
		t.Fatal(lec.Dir, err)
	}
	if _, err = os.Stat(filepath.Join(f.server.Lib.Root, lec.Dir, "timeline.txt")); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("outline file remained", err)
	}

	made := f.studyCall(key, "outline.write", "d", next, "done")
	f.call("PUT", "/api/lectures/math-1/timeline", f.server.Token, first, 200)
	f.reopenStudyGateway()
	if again := f.studyCall(key, "outline.write", "d", next, "done"); !reflect.DeepEqual(again, made) {
		t.Fatal(again)
	}
	f.undoStudy(key, made.Receipt, "课程大纲")
	if got := read(); !slices.Equal(got, before) {
		t.Fatal("overwrote learner outline", got)
	}
}

func TestNoteCapabilityCreationAndUndo(t *testing.T) {
	f := newAppFixture(t)
	f.policy("full")
	key := f.grant()["key"].(string)
	body := strings.Repeat("# Markdown 笔记\n", 64)
	args := map[string]string{"lecture_id": "math-1", "title": "Draft", "body": body}
	created := f.studyCall(key, "note.write", "n1", args, "done")
	id := created.Values.NoteID
	if id == "" || created.Values.CourseID != "math" || created.Values.LectureID != "math-1" || created.Values.Title != "Draft" {
		t.Fatal(created)
	}
	f.reopenStudyGateway()
	if again := f.studyCall(key, "note.write", "n1", args, "done"); !reflect.DeepEqual(again, created) {
		t.Fatal(again)
	}
	f.studyCall(key, "note.write", "n1", map[string]string{"note_id": id, "title": "Another"}, "conflict")
	f.studyCall(key, "outline.write", "n1", map[string]string{"lecture_id": "math-1", "text": "00:00-00:30 Intro"}, "conflict")
	n := f.studyCall(key, "note.read", "", map[string]string{"note_id": id}, "done").Values.Note
	if n.ID != id || n.Body != body || n.Source != "agent" {
		t.Fatal(n)
	}
	for _, filter := range []map[string]string{{"course_id": "math"}, {"lecture_id": "math-1"}} {
		got := f.studyCall(key, "note.read", "", filter, "done").Values.Notes
		if len(got) != 1 || got[0].ID != id || got[0].Body != "" {
			t.Fatal(got)
		}
	}
	f.undoStudy(key, created.Receipt)
	f.undoStudy(key, created.Receipt)
	f.studyCall(key, "note.read", "", map[string]string{"note_id": id}, "refused")
	if _, err := os.Stat(filepath.Join(f.server.Lib.Root, n.Path)); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("note file remained", err)
	}
	if again := f.studyCall(key, "note.write", "n1", args, "done"); again.Receipt != created.Receipt || again.Reason == "" {
		t.Fatal(again)
	}
	if got := f.studyCall(key, "note.read", "", map[string]string{"course_id": "math"}, "done").Values.Notes; len(got) != 0 {
		t.Fatal(got)
	}

	second := f.studyCall(key, "note.write", "n2", args, "done")
	f.call("DELETE", "/api/notes/"+second.Values.NoteID, f.server.Token, nil, 200)
	f.undoStudy(key, second.Receipt)
}

func TestNoteCapabilityAcceptsTwoFullMarkdownBodies(t *testing.T) {
	f := newAppFixture(t)
	f.policy("full")
	key := f.grant()["key"].(string)
	before, after := strings.Repeat(">", 262144), strings.Repeat("<", 262144)
	made := f.studyCall(key, "note.write", "", map[string]string{"course_id": "math", "title": "Long", "body": before}, "done")
	id := made.Values.NoteID
	edit := f.studyCall(key, "note.write", "", map[string]string{"note_id": id, "expected_body": before, "body": after}, "done")
	status, _ := json.Marshal(f.tool(key, "get_action_status", map[string]string{"request_id": edit.Receipt}, 200))
	if len(status) > 1024 || !strings.Contains(string(status), id) {
		t.Fatal("note status must contain only metadata")
	}
	f.undoStudy(key, edit.Receipt)
	n, err := f.server.St.Note(t.Context(), id)
	if err != nil || n.Body != before {
		t.Fatal("original Markdown was not restored", err)
	}
}

func TestNoteCapabilityEditsPreserveLearnerChanges(t *testing.T) {
	f := newAppFixture(t)
	f.policy("full")
	key := f.grant()["key"].(string)
	created := f.studyCall(key, "note.write", "", map[string]string{"course_id": "math", "title": "Draft", "body": "First"}, "done")
	id := created.Values.NoteID
	read := func() store.Note {
		return f.studyCall(key, "note.read", "", map[string]string{"note_id": id}, "done").Values.Note
	}
	f.studyCall(key, "note.write", "", map[string]string{"note_id": id, "body": "\nFirst"}, "unchanged")
	f.studyCall(key, "note.write", "", map[string]string{"note_id": id, "expected_title": "Old", "body": "Second"}, "stale")
	edit := f.studyCall(key, "note.write", "e1", map[string]string{"note_id": id, "expected_body": "First", "body": "Second"}, "done")
	if n := read(); n.Title != "Draft" || n.Body != "Second" {
		t.Fatal(n)
	}
	f.undoStudy(key, edit.Receipt)
	if n := read(); n.Body != "First" {
		t.Fatal(n)
	}
	renamed := f.studyCall(key, "note.write", "", map[string]string{"note_id": id, "title": "New"}, "done")
	n := read()
	if n.Body != "First" || n.Title != "New" {
		t.Fatal(n)
	}
	n.Body = "Learner changes"
	f.call("PUT", "/api/notes", f.server.Token, n, 200)
	f.undoStudy(key, renamed.Receipt, "New")
	f.undoStudy(key, created.Receipt, "Draft")
	if n := read(); n.Body != "Learner changes" || n.Title != "New" {
		t.Fatal(n)
	}
}

func TestNoteCapabilityUndoChecksMarkdownBeforeDeleting(t *testing.T) {
	f := newAppFixture(t)
	f.policy("full")
	key := f.grant()["key"].(string)
	created := f.studyCall(key, "note.write", "", map[string]string{"course_id": "math", "title": "Draft", "body": "First"}, "done")
	n, err := f.server.St.Note(t.Context(), created.Values.NoteID)
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(f.server.Lib.Root, n.Path)
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	edited := string(raw) + "\nMore"
	if err := os.WriteFile(path, []byte(edited), 0600); err != nil {
		t.Fatal(err)
	}
	f.studyCall(key, "note.write", "", map[string]string{"note_id": n.ID, "body": "Second"}, "stale")
	f.undoStudy(key, created.Receipt, "Draft")
	if got, err := os.ReadFile(path); err != nil || string(got) != edited {
		t.Fatal("lost unindexed Markdown", err)
	}
}

func TestSlidesCapabilityReadsTheIndexWithoutExposingSourceURLs(t *testing.T) {
	f := newAppFixture(t)
	f.policy("full")
	key := f.grant()["key"].(string)
	path := filepath.Join(f.server.Lib.Root, "slide.png")
	if err := os.WriteFile(path, []byte("image"), 0600); err != nil {
		t.Fatal(err)
	}
	slides := []store.Slide{
		{Idx: 1, TSec: 0, Path: "missing.png"},
		{Idx: 2, TSec: 25, IsKey: true, Path: "slide.png", RemoteURL: "https://example.invalid/private"},
		{Idx: 3, TSec: 42},
	}
	if err := f.server.St.ReplaceSlides(t.Context(), "math-1", slides); err != nil {
		t.Fatal(err)
	}
	got := f.studyCall(key, "slides.read", "", json.RawMessage(`{"lecture_id":"math-1","local_only":true,"at_sec":25.5}`), "done").Values
	if len(got.Slides) != 3 || got.Slides[0].Abs != "" || got.Current == nil || got.Current.Idx != 2 || !got.Current.IsKey || got.Current.Abs != path {
		t.Fatal(got)
	}
	raw, _ := json.Marshal(f.tool(key, "call_capability", json.RawMessage(`{"id":"slides.read","args":{"lecture_id":"math-1"}}`), 200))
	if strings.Contains(string(raw), "remote_url") || strings.Contains(string(raw), "example.invalid") || !strings.Contains(string(raw), "slide.png") {
		t.Fatal(string(raw))
	}
	entries, err := f.server.bridge.audit.entries()
	if err != nil || slices.ContainsFunc(entries, func(e deskAuditEntry) bool { return e.Action == "call_capability" }) {
		t.Fatal("read capability wrote to desk-write-audit.jsonl", entries, err)
	}
}

func TestStudyNoteEdgeCasesAndOversizedPreviousReceipt(t *testing.T) {
	f := newAppFixture(t)
	f.policy("full")
	key := f.grant()["key"].(string)

	// Deleting an AI-edited note before undo reports retained instead of claiming restoration.
	created := f.studyCall(key, "note.write", "", map[string]string{"course_id": "math", "title": "Base", "body": "v1"}, "done")
	edited := f.studyCall(key, "note.write", "", map[string]string{"note_id": created.Values.NoteID, "body": "v2"}, "done")
	f.call("DELETE", "/api/notes/"+created.Values.NoteID, f.server.Token, nil, 200)
	f.undoStudy(key, edited.Receipt, "Base")

	// Unindexed frontmatter ownership change on disk blocks undo deletion.
	owned := f.studyCall(key, "note.write", "", map[string]string{"course_id": "math", "title": "Moved", "body": "same"}, "done")
	n, err := f.server.St.Note(t.Context(), owned.Values.NoteID)
	if err != nil {
		t.Fatal(err)
	}
	path := filepath.Join(f.server.Lib.Root, n.Path)
	raw, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	moved := strings.Replace(string(raw), `course_id: "math"`, `course_id: "science"`, 1)
	if err := os.WriteFile(path, []byte(moved), 0600); err != nil {
		t.Fatal(err)
	}
	f.undoStudy(key, owned.Receipt, "Moved")

	// Pre-existing oversized note on disk fails receipt size pre-check before mutating the note.
	huge, err := f.server.Lib.Courses.SaveNote(t.Context(), store.Note{
		CourseID: "math",
		Title:    "Huge",
		Body:     strings.Repeat("x", (2<<20)+64),
	})
	if err != nil {
		t.Fatal(err)
	}
	f.tool(key, "call_capability", map[string]any{
		"id":   "note.write",
		"args": map[string]string{"note_id": huge.ID, "body": "tiny"},
	}, 413)
	still, err := f.server.St.Note(t.Context(), huge.ID)
	if err != nil || len(still.Body) < 2<<20 {
		t.Fatal("oversized receipt mutated note before failing", err, len(still.Body))
	}
}
