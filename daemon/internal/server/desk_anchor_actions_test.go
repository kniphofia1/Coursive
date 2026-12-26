package server

import (
	"bytes"
	"context"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/jobs"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// The candidate exists in tests only. No client argument, grant or runtime
// configuration can enable it on a production server.
func newAnchorFixture(t *testing.T) *appFixture {
	f := newAppFixture(t)
	f.server.draftDeskTools = map[string]deskPolicy{
		"read_material_pages_batch":  {workspaceContent, false, true},
		"bind_canvas_course":         {workspaceContent, true, true},
		"request_lecture_transcribe": {requestReview, true, false},
	}
	return f
}

func TestPublicDeskExposesLinksWithoutDraftTools(t *testing.T) {
	f := newAppFixture(t)
	_, key := f.createBound(f.grant()["key"].(string))
	for _, name := range []string{"bind_canvas_course", "request_lecture_transcribe", "read_material_pages_batch"} {
		f.tool(key, name, map[string]any{}, 404)
	}
	add := func(id string) map[string]any {
		return map[string]any{"op": "add", "id": id, "layer": "main", "title": id, "text": "Definition", "x": 10, "y": 20}
	}
	term := add("term")
	term["op"], term["scope"], term["slug"] = "upsert_term_card", "course", "sample"
	link := map[string]any{"op": "link_anchor", "id": "link", "source": map[string]any{"kind": "card", "card": "a"},
		"target": map[string]any{"kind": "card", "card": "b"}, "relation": "define", "preview": "See definition"}
	boundDraft(f, key, []map[string]any{term, add("a"), add("b"), link}, 200)
}

func TestDeskAnchorProposalAndUndo(t *testing.T) {
	f := newAppFixture(t)
	canvas, key := f.createBound(f.grant()["key"].(string))
	accept := func(ops ...map[string]any) string {
		task := boundDraft(f, key, ops, 200)["task"].(string)
		path := "/api/desk/notebook/" + strings.TrimPrefix(canvas, "nb:") + "/drafts/" + task
		f.call("POST", path+"/accepted", f.server.Token, nil, 200)
		return path
	}
	add := map[string]any{"op": "add", "id": "a", "layer": "main", "title": "Reading", "text": "A🌱 definition", "x": 10, "y": 20}
	term := map[string]any{"op": "upsert_term_card", "id": "t", "scope": "course", "slug": "seed", "title": "Seed", "text": "Meaning", "layer": "main", "x": 450, "y": 20}
	link := map[string]any{"op": "link_anchor", "id": "e", "source": map[string]any{"kind": "text", "card": "a", "start": 1, "end": 3, "quote": "🌱"}, "target": map[string]any{"kind": "card", "card": "t"}, "preview": "Read the definition", "relation": "define"}
	route := accept(add, term, link)
	mapped := f.call("POST", "/desk/tool/canvas_map", key, map[string]any{}, 200).(map[string]any)
	if len(mapped["anchor_links"].([]any)) != 1 {
		t.Fatal("missing link")
	}
	summary := mapped["anchor_links"].([]any)[0].(map[string]any)
	if _, ok := summary["source"].(map[string]any)["quote"]; ok || summary["relation"] != "define" {
		t.Fatal("expected navigation metadata without quoted source content", summary)
	}
	term["text"] = "New meaning"
	_, key = f.bindAction(f.grant()["key"].(string), "open_canvas", map[string]any{"canvas_id": canvas})
	edit := accept(term)
	d, e := f.server.documentFor(t.Context(), canvas)
	if e != nil || len(d.Objects) != 2 || d.Objects[1].Text != "New meaning" {
		t.Fatal("upsert", e, d.Objects)
	}
	f.call("POST", edit+"/undone", f.server.Token, nil, 200)
	f.call("POST", route+"/undone", f.server.Token, nil, 200)
	d, e = f.server.documentFor(t.Context(), canvas)
	if e != nil || len(d.Objects) != 0 {
		t.Fatal("undo", e, d.Objects)
	}
}
func TestDeskBatchAndCourseBinding(t *testing.T) {
	f := newAnchorFixture(t)
	f.policy("full")
	key := f.grant()["key"].(string)
	id := f.tool(key, "create_canvas", map[string]any{"title": "Fixture", "course_id": "math", "open_in_app": false}, 200).(map[string]any)["receipt"].(map[string]any)["canvas_id"].(string)
	b, e := os.ReadFile(filepath.Join("..", "library", "testdata", "study-office", "slides.pptx"))
	if e != nil {
		t.Fatal(e)
	}
	if _, e = f.server.Lib.UploadFolderMaterial(t.Context(), id, "slides.pptx", bytes.NewReader(b)); e != nil {
		t.Fatal(e)
	}
	q := map[string]any{"canvas_id": id, "path": "slides.pptx", "pages": []int{2, 1}}
	pages := f.tool(key, "read_material_pages_batch", q, 200).(map[string]any)["pages"].([]any)
	p := pages[0].(map[string]any)
	if len(pages) != 2 || p["page"] != float64(2) || p["source_token"] == nil || p["source_token"] == pages[1].(map[string]any)["source_token"] {
		t.Fatal("page proof")
	}
	for _, bad := range [][]int{{1, 1}, {0}, {1, 2, 3, 4, 5, 6, 7, 8, 9}} {
		q["pages"] = bad
		f.tool(key, "read_material_pages_batch", q, 400)
	}
	questions := []map[string]any{}
	for _, kind := range []string{"short_answer", "flashcard"} {
		questions = append(questions, map[string]any{"kind": kind, "stem": "Explain " + kind, "reference_points": []string{"Key point"}, "source_token": p["source_token"]})
	}
	result := f.tool(key, "create_quiz", map[string]any{"canvas_id": id, "title": "Recall", "course_id": "math", "difficulty": "easy", "questions": questions}, 200).(map[string]any)
	quiz, e := f.server.St.Quiz(t.Context(), result["receipt"].(map[string]any)["quiz_id"].(string))
	if e != nil || len(quiz.Questions) != 2 || quiz.Questions[0].Kind != "short_answer" || quiz.Questions[1].Ref == "" || deskPracticeCard(quiz).Blocks[1].Answer != "Key point" {
		t.Fatal("quiz lost", e)
	}
	bind := f.tool(key, "bind_canvas_course", map[string]any{"canvas_id": id, "course_id": "science", "request_id": "bind"}, 200).(map[string]any)
	check := func(ids ...string) {
		t.Helper()
		s, e := f.server.Lib.Boards.CanvasSummaryOf(t.Context(), id)
		if e != nil || !slices.Equal(s.PackIDs, ids) {
			t.Fatal(e, s.PackIDs)
		}
	}
	check("math", "science")
	f.tool(key, "undo_action", map[string]any{"receipt_id": bind["receipt_id"]}, 200)
	check("math")
}
func TestDeskTranscriptionRechecksPolicyAndExistingTask(t *testing.T) {
	f := newAnchorFixture(t)
	ctx := t.Context()
	m := jobs.New(f.server.St, f.server.Lib, nil, nil, nil, f.server.Bus)
	f.server.Jobs = m
	a := &appAction{Name: "request_lecture_transcribe", ID: "task", Input: []byte(`{"lecture_ids":["math-1"],"kinds":["video"]}`)}
	if err := f.server.applyStudyTask(ctx, a); err == nil {
		t.Fatal("accepted video after review")
	}
	if _, err := m.EnqueueReviewedDownload(ctx, "math-1", []string{"transcript"}); err != nil {
		t.Fatal(err)
	}
	a.Input = []byte(`{"lecture_ids":["math-1"],"kinds":["transcript"]}`)
	err := f.server.applyStudyTask(ctx, a)
	if status, ok := err.(apiError); !ok || status.Code != 409 {
		t.Fatalf("expected a policy conflict, got %v", err)
	}
}

func TestDeskTranscriptionRequestStatus(t *testing.T) {
	f := newAnchorFixture(t)
	f.policy("full")
	key := f.grant()["key"].(string)
	f.server.bridge.download = func(ctx context.Context, id string, kinds []string) ([]store.Job, error) {
		if id != "math-1" || !slices.Equal(kinds, []string{"transcript"}) {
			t.Fatal("unexpected download", kinds)
		}
		j := store.Job{ID: "math-1-transcript", CourseID: "math", LectureID: id, Kind: "transcript", State: "running", Progress: .4, Stage: "ASR"}
		return []store.Job{j}, f.server.St.PutJob(ctx, j)
	}
	q := map[string]any{"lecture_ids": []string{"math-1"}, "keep_video": true}
	f.tool(key, "request_lecture_transcribe", q, 400)
	q["keep_video"] = false
	a := f.tool(key, "request_lecture_transcribe", q, 200).(map[string]any)
	if a["state"] == "pending" {
		f.decide(a["request_id"].(string), "accept")
	}
	status := f.tool(key, "get_action_status", map[string]any{"request_id": a["request_id"]}, 200).(map[string]any)
	if status["jobs"] == nil || status["jobs"].([]any)[0].(map[string]any)["progress"] != .4 {
		t.Fatal(status)
	}
}

func TestDeskLinkExistingCardsPartialPatch(t *testing.T) {
	f := newAnchorFixture(t)
	id, key := f.createBound(f.grant()["key"].(string))
	base := "/api/desk/notebook/" + strings.TrimPrefix(id, "nb:") + "/drafts/"
	a := map[string]any{"op": "add", "id": "a", "title": "source", "text": "before data", "x": 10, "y": 10, "layer": "main"}
	b := map[string]any{"op": "add", "id": "b", "title": "target", "text": "example", "x": 410, "y": 10, "layer": "main"}
	task := boundDraft(f, key, []map[string]any{a, b}, 200)["task"].(string)
	f.call("POST", base+task+"/accepted", f.server.Token, nil, 200)
	_, key = f.bindAction(f.grant()["key"].(string), "open_canvas", map[string]any{"canvas_id": id})
	src := map[string]any{"kind": "text", "card": "a", "start": 0, "end": 4, "quote": "missing"}
	link := map[string]any{"op": "link_anchor", "id": "anchor", "relation": "expand", "preview": "Example", "source": src, "target": map[string]any{"kind": "card", "card": "b"}}
	boundDraft(f, key, []map[string]any{link}, 409)
	src["quote"] = "data"
	task = boundDraft(f, key, []map[string]any{link}, 200)["task"].(string)
	f.call("POST", base+task+"/accepted", f.server.Token, nil, 200)
	d, e := f.server.documentFor(t.Context(), id)
	if e != nil || len(d.Connections) != 1 || d.Connections[0].AnchorLink == nil || d.Connections[0].AnchorLink.Source.Start != 7 {
		t.Fatal("existing card link", e)
	}
	f.call("POST", base+task+"/undone", f.server.Token, nil, 200)
	d, e = f.server.documentFor(t.Context(), id)
	if e != nil || len(d.Connections) != 0 || len(d.Objects[0].AnchorLinks) != 0 || d.Objects[0].Text != "before data" {
		t.Fatal("partial patch", e)
	}
}

func TestDeskTranscriptSearchCoordinates(t *testing.T) {
	f := newAnchorFixture(t)
	_, scope := f.createBound(f.grant()["key"].(string))
	if err := f.server.St.ReplaceSegments(t.Context(), "math-1", []store.Segment{{StartMs: 0, EndMs: 812, Text: "locator"}}); err != nil {
		t.Fatal(err)
	}
	rows := f.tool(scope, "search_library", map[string]any{"query": "locator", "kinds": []string{"transcript"}}, 200).([]any)
	if len(rows) != 1 {
		t.Fatal(rows)
	}
	h := rows[0].(map[string]any)
	if h["start_ms"] != float64(0) || h["end_ms"] != float64(812) {
		t.Fatal(h)
	}
}

func TestDeskBatchRejectsExpiredWorkspace(t *testing.T) {
	f := newAnchorFixture(t)
	id, key := f.createBound(f.grant()["key"].(string))
	f.call("POST", "/api/desk/notebook/"+strings.TrimPrefix(id, "nb:")+"/focus/"+strings.Repeat("a", 32)+"/close", f.server.Token, nil, 200)
	f.tool(key, "read_material_pages_batch", map[string]any{"path": "slides.pdf", "pages": []int{1}}, 401)
	f.tool(key, "bind_canvas_course", map[string]any{"canvas_id": id, "course_id": "science"}, 401)
}
