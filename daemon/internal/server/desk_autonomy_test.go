package server

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"errors"
	"image/png"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"

	canvasdoc "github.com/walkerkiller/coursive/daemon/internal/canvas"

	"github.com/walkerkiller/coursive/daemon/internal/agent"
	"github.com/walkerkiller/coursive/daemon/internal/jobs"
	"github.com/walkerkiller/coursive/daemon/internal/pdftest"
)

func TestFullHeadlessStudyTask(t *testing.T) {
	for _, edited := range []bool{false, true} {
		label := map[bool]string{false: "untouched", true: "learner edits"}[edited]
		t.Run(label, func(t *testing.T) { runHeadlessStudyTask(t, newAppFixture(t), edited, false) })
		t.Run("anchor draft/"+label, func(t *testing.T) { runHeadlessStudyTask(t, newAnchorFixture(t), edited, true) })
	}
}
func runHeadlessStudyTask(t *testing.T, f *appFixture, edited, anchors bool) {
	f.policy("full")
	key := f.grant()["key"].(string)
	call := func(name string, q map[string]any) map[string]any { return f.tool(key, name, q, 200).(map[string]any) }
	create := func(name string, q map[string]any) map[string]any {
		q["request_id"] = name + "1"
		q["task_id"] = "study-session"
		out := call(name, q)
		if out["state"] != "accepted" {
			t.Fatalf("%s: %v", name, out)
		}
		return out["receipt"].(map[string]any)
	}
	c := create("create_course", map[string]any{"title": "Mechanics", "term": "Autumn", "description": "Lab notes"})["course_id"].(string)
	lec := create("create_lecture", map[string]any{"course_id": c, "title": "Motion", "date": "2026-12-09", "order": 3})["lecture_id"].(string)
	source, e := filepath.EvalSymlinks(t.TempDir())
	if e != nil {
		t.Fatal(e)
	}
	file := filepath.Join(source, "handout.md")
	if e = os.WriteFile(file, []byte("# Motion\nMomentum is conserved."), 0600); e != nil {
		t.Fatal(e)
	}
	f.tool(key, "attach_lecture_materials", map[string]any{"lecture_id": lec, "paths": []string{f.server.DeskPairFile}}, 400)
	material := create("attach_lecture_materials", map[string]any{"lecture_id": lec, "paths": []string{file}, "kinds": []string{"courseware"}})
	row, e := f.server.St.Lecture(t.Context(), lec)
	if e != nil {
		t.Fatal(e)
	}
	links, e := f.server.Lib.LectureAttachments(t.Context(), row)
	if e != nil || len(links) != 1 || links[0].Kind != "courseware" {
		t.Fatal("missing lesson attachment", links, e)
	}
	var rel string
	for _, raw := range material["changes"].([]any) {
		row := raw.(map[string]any)
		if strings.HasSuffix(row["to"].(string), ".md") {
			rel = row["to"].(string)
		}
	}
	canvas := create("create_canvas", map[string]any{"course_id": c, "title": "Motion notes", "open_in_app": false})["canvas_id"].(string)
	if f.server.activeDesk().epoch != "" {
		t.Fatal("silent creation changed focus")
	}
	get := func() map[string]any { return call("get_canvas", map[string]any{"canvas_id": canvas}) }
	other, e := f.server.Lib.CreateCanvas(t.Context(), "Foreground", nil)
	if e != nil {
		t.Fatal(e)
	}
	f.focusNotebook(other.ID)
	m := get()
	read := call("read_material_passage", map[string]any{"canvas_id": canvas, "path": rel})
	question := map[string]any{"stem": "What is conserved?", "answer": 0, "options": []map[string]string{{"text": "Momentum", "rationale": "The handout states it."}, {"text": "Speed", "rationale": "Speed may change."}}, "source_token": "invalid"}
	in := map[string]any{"title": "Motion", "canvas_id": canvas, "course_id": c, "difficulty": "easy", "questions": []map[string]any{question}}
	f.tool(key, "create_quiz", in, 403)
	question["source_token"] = read["source_token"]
	quiz := create("create_quiz", in)["quiz_id"].(string)
	ops := []map[string]any{{"op": "add", "id": "handout", "layer": "main", "x": 0, "y": 0, "title": "Notes", "text": "Motion", "sources": []any{read["source_token"]}}, {"op": "add_quiz_card", "id": "practice", "layer": "main", "layout": map[string]any{"mode": "flow"}, "quiz_id": quiz}, {"op": "connect", "id": "edge", "from": "handout", "to": "practice"}}
	if anchors {
		ops = append(ops, map[string]any{"op": "link_anchor", "id": "drill-motion", "relation": "drill", "preview": "Check the conservation law",
			"source": map[string]any{"kind": "text", "card": "handout", "start": 0, "end": 6, "quote": "Motion"},
			"target": map[string]any{"kind": "quiz_item", "card": "practice", "item_index": 0}})
	}
	proposal := map[string]any{"canvas_id": canvas, "base": m["base"], "title": "Desk", "operations": ops, "request_id": "layout", "task_id": "study-session"}
	added := call("propose", proposal)
	if added["state"] != "accepted" || len(added["object_ids"].([]any)) != len(ops) {
		t.Fatal(added)
	}
	retry := call("propose", proposal)
	if retry["receipt_id"] != added["receipt_id"] {
		t.Fatal("replayed twice")
	}
	f.tool(key, "propose", map[string]any{"canvas_id": canvas, "base": m["base"], "title": "stale", "operations": []map[string]any{{"op": "remove", "id": "practice"}}}, 409)
	update := call("propose", map[string]any{"canvas_id": canvas, "base": added["base"], "title": "Update", "operations": []map[string]any{{"op": "update", "id": "handout", "text": "updated"}}, "task_id": "study-session"})
	if update["base"] == added["base"] {
		t.Fatal("missing new base")
	}
	create("note_learning_progress", map[string]any{"canvas_id": canvas, "card_id": "handout", "mastery": "review", "summary": "Review conservation"})
	secret := "password: secret-value"
	denied := f.tool(key, "note_learning_progress", map[string]any{"canvas_id": canvas, "card_id": "handout", "summary": secret}, 400)
	audit, _ := os.ReadFile(filepath.Join(filepath.Dir(f.server.DeskPairFile), "desk-write-audit.jsonl"))
	if strings.Contains(denied.(map[string]any)["error"].(string), "secret-value") || bytes.Contains(audit, []byte(secret)) {
		t.Fatal("sensitive content escaped")
	}
	doc, e := f.server.documentFor(t.Context(), canvas)
	if e != nil {
		t.Fatal(e)
	}
	if len(doc.Objects) != 2 || doc.Objects[0].Text != "updated" || doc.Objects[1].Type != "practice" || len(doc.Objects[1].Blocks) != 1 || doc.Objects[1].DocumentID != quiz {
		t.Fatal(doc.Objects)
	}
	if doc.Objects[1].W != canvasdoc.QuizCardWidth || doc.Objects[1].H != canvasdoc.QuizCardHeight {
		t.Fatal("wrong quiz geometry")
	}
	if anchors {
		if len(doc.Connections) != 2 {
			t.Fatalf("expected layout and quiz edges: %v", doc.Connections)
		}
		link := doc.Connections[1].AnchorLink
		if link == nil || link.Target.Item == nil || *link.Target.Item != 0 {
			t.Fatalf("missing quiz anchor after edit: %v", link)
		}
	}
	if f.server.focusCanvas(f.server.activeDesk()) != other.ID {
		t.Fatal("background task changed focus")
	}
	ctx := canvasdoc.StandaloneContext(t.Context(), strings.TrimPrefix(canvas, "nb:"))
	if !edited {
		f.restartBridge()
		key = f.grant()["key"].(string)
		undo := call("undo_action", map[string]any{"receipt_id": added["receipt_id"]})
		if len(undo["retained"].([]any)) != 0 {
			rows, _, _ := f.server.receiptsMatching(func(r deskReceipt) bool { return r.Undone })
			for _, r := range rows {
				t.Logf("%s %s %v", r.Name, r.PendingTask, r.Retained)
			}
			t.Fatal("unexpected retained objects", undo)
		}
		if _, e := f.server.St.Course(ctx, c); !errors.Is(e, sql.ErrNoRows) {
			t.Fatal("course still present", e)
		}
		if _, e := f.server.St.Lecture(ctx, lec); !errors.Is(e, sql.ErrNoRows) {
			t.Fatal("lecture still present", e)
		}
		if _, e := f.server.St.Quiz(ctx, quiz); !errors.Is(e, sql.ErrNoRows) {
			t.Fatal("quiz still present", e)
		}
		if _, e := f.server.Lib.CanvasSummaryOf(ctx, canvas); e == nil {
			t.Fatal("notebook still present")
		}
		if _, e := os.Stat(file); e != nil {
			t.Fatal("lost original", e)
		}
		return
	}
	doc.Strokes = append(doc.Strokes, canvasdoc.StudyStroke{ID: "ink", Layer: "main", Anchor: "handout", Tool: "pen", Width: 3, Color: 0xff222222, Points: [][3]float64{{3, 4, 1}, {12, 19, 1}}})
	doc, e = f.server.Lib.SaveStudyCanvas(ctx, strings.TrimPrefix(canvas, "nb:"), doc)
	if e != nil {
		t.Fatal(e)
	}
	m = get()
	if len(m["ink_bounds"].([]any)) != 1 || m["strokes"] != nil {
		t.Fatal(m)
	}
	f.tool(key, "propose", map[string]any{"canvas_id": canvas, "base": m["base"], "title": "remove", "operations": []map[string]any{{"op": "remove", "id": "handout"}}}, 409)
	im := call("read_canvas_region", map[string]any{"canvas_id": canvas, "card_id": "handout"})
	data, e := base64.StdEncoding.DecodeString(im["data"].(string))
	if e != nil {
		t.Fatal(e)
	}
	if _, e = png.Decode(bytes.NewReader(data)); e != nil {
		t.Fatal(e)
	}
	if _, e = f.server.Lib.AddQuizAttempt(ctx, quiz, 1, []int{0}); e != nil {
		t.Fatal(e)
	}
	cur := "learner edit"
	if _, e = f.server.Lib.PatchCardMemory(ctx, canvas, "handout", canvasdoc.CardMemoryPatch{Summary: &cur}); e != nil {
		t.Fatal(e)
	}
	results := call("read_quiz_results", map[string]any{"canvas_id": canvas, "quiz_id": quiz})
	if len(results["attempts"].([]any)) != 1 {
		t.Fatal(results)
	}
	undone := call("undo_action", map[string]any{"receipt_id": added["receipt_id"]})
	if len(undone["retained"].([]any)) == 0 {
		t.Fatal(undone)
	}
	doc, e = f.server.documentFor(ctx, canvas)
	if e != nil || len(doc.Strokes) != 1 || len(doc.Objects) != 1 || doc.Objects[0].ID != "handout" {
		t.Fatal(doc, e)
	}
	if len(call("read_quiz_results", map[string]any{"quiz_id": quiz})["attempts"].([]any)) != 1 {
		t.Fatal("lost attempt")
	}
	mem, e := f.server.Lib.CanvasMemory(ctx, canvas)
	if e != nil || mem.Cards["handout"].Summary != cur {
		t.Fatal("lost learner memory", e)
	}
	if _, e = os.Stat(file); e != nil {
		t.Fatal("lost original", e)
	}
	f.policy("ask")
	f.tool(key, "get_canvas", map[string]any{"canvas_id": canvas}, 401)
}
func TestDeskPageProofChangesWithOriginal(t *testing.T) {
	pdftest.RequirePagedRenderer(t)
	f := newAppFixture(t)
	f.policy("full")
	key := f.grant()["key"].(string)
	out := f.tool(key, "create_canvas", map[string]any{"title": "Pages", "open_in_app": false}, 200).(map[string]any)
	canvas := out["receipt"].(map[string]any)["canvas_id"].(string)
	pdf := filepath.Join(t.TempDir(), "slides.pdf")
	pdftest.WriteTwoPagePDF(t, pdf)
	b, e := os.ReadFile(pdf)
	if e != nil {
		t.Fatal(e)
	}
	if _, e = f.server.Lib.UploadFolderMaterial(t.Context(), canvas, "slides.pdf", bytes.NewReader(b)); e != nil {
		t.Fatal(e)
	}
	result := f.tool(key, "read_material_page", map[string]any{"canvas_id": canvas, "path": "slides.pdf", "page": 2, "include_image": true}, 200).(map[string]any)
	if result["count"] != float64(2) || result["source_token"] == nil || result["data"] == nil || result["page"] != float64(2) {
		t.Fatal("invalid paged proof")
	}
	if len(result["boxes"].([]any)) == 0 {
		t.Fatal("missing PDF text geometry")
	}
	book := f.tool(key, "list_material_pages", map[string]any{"canvas_id": canvas, "path": "slides.pdf"}, 200).(map[string]any)
	pages := book["pages"].([]any)
	if len(pages) != 2 || pages[0].(map[string]any)["width"] == pages[1].(map[string]any)["width"] {
		t.Fatal("missing per-page geometry")
	}
	q := map[string]any{"canvas_id": canvas, "title": "Reading", "difficulty": "easy", "questions": []any{map[string]any{"stem": "Which page?", "options": []any{map[string]string{"text": "First", "rationale": "Different page."}, map[string]string{"text": "Second", "rationale": "Page two."}}, "answer": 1, "source_token": result["source_token"]}}}
	created := f.tool(key, "create_quiz", q, 200).(map[string]any)
	quiz, e := f.server.St.Quiz(t.Context(), created["receipt"].(map[string]any)["quiz_id"].(string))
	if e != nil {
		t.Fatal(e)
	}
	u, e := url.Parse(quiz.Questions[0].Ref)
	if e != nil || u.Host != "material" {
		t.Fatal("unusable material citation", u, e)
	}
	query := u.Query()
	query.Set("canvas", strings.TrimPrefix(u.Path, "/"))
	citation := "/api/desk-bridge/material-citation?" + query.Encode()
	shown := f.call("GET", citation, f.server.Token, nil, 200).(map[string]any)
	if shown["page"] != float64(2) || shown["text"] != result["text"] {
		t.Fatal("wrong citation page")
	}
	file, e := f.server.Lib.OpenFolderMaterial(t.Context(), canvas, "slides.pdf")
	if e != nil {
		t.Fatal(e)
	}
	name := file.Name()
	file.Close()
	if e = os.WriteFile(name, bytes.ReplaceAll(b, []byte("Second"), []byte("Edited")), 0600); e != nil {
		t.Fatal(e)
	}
	f.tool(key, "create_quiz", q, 412)
	f.call("GET", citation, f.server.Token, nil, 412)
}

func TestRememberedCloudRequiresUnchangedCourseAndCredentials(t *testing.T) {
	f := newAppFixture(t)
	p := new(recordingCloud)
	p.mode.Store("flash")
	f.server.bridge.parser = p
	f.policy("full")
	key := f.grant()["key"].(string)
	canvas := f.tool(key, "create_canvas", map[string]any{"title": "Cloud", "course_id": "math", "open_in_app": false}, 200).(map[string]any)["receipt"].(map[string]any)["canvas_id"].(string)
	run := func(name string) string {
		if _, e := f.server.Lib.UploadFolderMaterial(t.Context(), canvas, name, strings.NewReader(name)); e != nil {
			t.Fatal(e)
		}
		return f.tool(key, "request_material_prepare", map[string]any{"canvas_id": canvas, "action": "mineru", "path": name}, 200).(map[string]any)["request_id"].(string)
	}
	id := run("first.pdf")
	ch := f.waitPhase(id, "provider")
	if p.bytes.Load() != 0 {
		t.Fatal("sent bytes without consent")
	}
	f.call("POST", "/api/desk-actions/"+id+"/consent", f.server.Token, map[string]any{"challenge": ch, "remember_course": true}, 200)
	f.waitPhase(id, "accepted")
	f.focusNotebook(canvas)
	f.policy("canvas")
	f.tool(key, "get_canvas", map[string]any{"canvas_id": canvas}, 401)
	f.restartBridge()
	f.server.bridge.parser = p
	key = f.grant()["key"].(string)
	restricted := run("manual.pdf")
	f.call("POST", "/api/desk-actions/"+restricted+"/accept", f.server.Token, nil, 200)
	f.waitPhase(restricted, "provider")
	if p.bytes.Load() != int64(len("first.pdf")) {
		t.Fatal("canvas mode reused cloud consent")
	}
	f.policy("full")
	key = f.grant()["key"].(string)
	f.waitPhase(run("second.pdf"), "accepted")
	authorized := int64(len("first.pdfsecond.pdf"))
	if p.bytes.Load() != authorized {
		t.Fatal("wrong number of bytes", p.bytes.Load())
	}
	p.credential.Add(1)
	id = run("third.pdf")
	f.waitPhase(id, "provider")
	f.policy("ask")
	if p.bytes.Load() != authorized {
		t.Fatal("sent bytes with a changed credential")
	}
	f.tool(key, "get_canvas", map[string]any{"canvas_id": canvas}, 401)
	f.restartBridge()
	if len(f.server.bridge.trust.Cloud) != 0 {
		t.Fatal("explicit revocation retained remembered cloud consent")
	}
}

type fixtureDeskMemory struct {
	agent.AgentTransport
	files map[string]string
}

func (m *fixtureDeskMemory) Call(_ context.Context, method, route string, body, out any) error {
	if method == "GET" {
		u, e := url.Parse(route)
		if e != nil {
			return e
		}
		content, ok := m.files[u.Query().Get("path")]
		if !ok {
			return &agent.HostError{Status: 404}
		}
		b, _ := json.Marshal(map[string]any{"content": content})
		return json.Unmarshal(b, out)
	}
	if route != "/bot/memory/desk-compare" {
		return errors.New("unexpected memory route")
	}
	q := body.(map[string]any)
	p := q["path"].(string)
	expected := q["expected"].(*string)
	current, exists := m.files[p]
	if (expected == nil && exists) || (expected != nil && (!exists || *expected != digest([]byte(current)))) {
		return &agent.HostError{Status: 409}
	}
	if content := q["content"].(*string); content != nil {
		m.files[p] = *content
	} else {
		delete(m.files, p)
	}
	return nil
}
func TestDeskCourseMemorySharedScopePrivacyAndRestore(t *testing.T) {
	f := newAppFixture(t)
	const pref = "Use diagrams"
	const course = "courses/math.md"
	mem := &fixtureDeskMemory{files: map[string]string{"preferences.md": pref, course: "First observation", "courses/science.md": "Private"}}
	f.server.Agent = mem
	f.policy("full")
	key := f.grant()["key"].(string)
	read := func() map[string]any {
		return f.tool(key, "read_learning_memory", map[string]any{"course_id": "math"}, 200).(map[string]any)
	}
	view := read()
	files := view["files"].(map[string]any)
	if len(files) != 2 || files[course] != "First observation" || files["preferences.md"] != pref || view["is_evidence"] != false || view["source_token"] != nil || view["provenance"] != "learning_memory" {
		t.Fatal(view)
	}
	for _, value := range []string{"11010519491231002X", "4111 1111 1111 1111", "13812345678", "sk-abcdefghijklmnop1234", "password: secret-value"} {
		response := f.tool(key, "note_learning_progress", map[string]any{"course_id": "math", "observation": value}, 400)
		audit, e := os.ReadFile(filepath.Join(filepath.Dir(f.server.DeskPairFile), "desk-write-audit.jsonl"))
		if e != nil || strings.Contains(response.(map[string]any)["error"].(string), value) || bytes.Contains(audit, []byte(value)) {
			t.Fatal("sensitive observation escaped")
		}
	}
	write := func() string {
		return f.tool(key, "note_learning_progress", map[string]any{"course_id": "math", "observation": "Review energy\r\nLine two\rLine three\u2028Line four\n\nFinish"}, 200).(map[string]any)["receipt_id"].(string)
	}
	undo := func(id string) []any {
		return f.tool(key, "undo_action", map[string]any{"receipt_id": id}, 200).(map[string]any)["retained"].([]any)
	}
	id := write()
	want := "First observation\n[外部助手] Review energy\n[外部助手] Line two\n[外部助手] Line three\n[外部助手] Line four\n[外部助手] \n[外部助手] Finish\n"
	if mem.files[course] != want || read()["files"].(map[string]any)[course] != want {
		t.Fatal(mem.files)
	}
	if len(undo(id)) != 0 || mem.files[course] != "First observation" {
		t.Fatal("failed to restore exact image")
	}
	id = write()
	mem.files[course] = "My own correction"
	if len(undo(id)) != 1 || mem.files[course] != "My own correction" {
		t.Fatal("overwrote a later edit")
	}
}
func TestDeskStagedEditsAndOrderedEdgeUndo(t *testing.T) {
	f := newAppFixture(t)
	f.policy("full")
	key := f.grant()["key"].(string)
	canvas := f.tool(key, "create_canvas", map[string]any{"title": "Draft", "open_in_app": false}, 200).(map[string]any)["receipt"].(map[string]any)["canvas_id"].(string)
	read := func() canvasdoc.StudyDocument {
		d, e := f.server.documentFor(t.Context(), canvas)
		if e != nil {
			t.Fatal(e)
		}
		return d
	}
	edit := func(stage bool, ops ...map[string]any) map[string]any {
		return f.tool(key, "propose", map[string]any{"canvas_id": canvas, "stage_only": stage, "base": read().BaseHash, "title": "Sketch", "operations": ops}, 200).(map[string]any)
	}
	add := func(id string) map[string]any {
		return map[string]any{"op": "add", "id": id, "title": id, "layer": "main", "x": 5, "y": 6}
	}
	line := func(id, from, to string) map[string]any {
		return map[string]any{"op": "connect", "id": id, "from": from, "to": to}
	}
	original := edit(true, add("a"), add("b"), add("c"), line("ab", "a", "b"), line("bc", "b", "c"), line("ac", "a", "c"))
	if original["state"] != "pending" || len(read().Objects) != 0 {
		t.Fatal("staging edited canvas")
	}
	route := "/api/desk/notebook/" + strings.TrimPrefix(canvas, "nb:") + "/drafts/" + original["task"].(string) + "/accepted"
	f.call("POST", route, f.server.Token, nil, 200)
	undo := func(id any) {
		v := f.tool(key, "undo_action", map[string]any{"receipt_id": id}, 200).(map[string]any)
		if len(v["retained"].([]any)) != 0 {
			t.Fatal(v)
		}
	}
	disc := edit(false, map[string]any{"op": "disconnect", "id": "bc"})
	if len(read().Connections) != 2 {
		t.Fatal("edge remained")
	}
	undo(disc["receipt_id"])
	removed := edit(false, map[string]any{"op": "remove", "id": "b"})
	if d := read(); len(d.Objects) != 2 || len(d.Connections) != 1 || d.Connections[0].ID != "ac" {
		t.Fatal("incorrect incident edges")
	}
	undo(removed["receipt_id"])
	if d := read(); len(d.Objects) != 3 || d.Objects[1].ID != "b" || len(d.Connections) != 3 || d.Connections[1].ID != "bc" {
		t.Fatal("lost original order")
	}
	undo(original["receipt_id"])
	if d := read(); len(d.Objects)+len(d.Connections) != 0 {
		t.Fatal("staged undo failed")
	}
}
func TestDeskLiveSealFailureRevokesQueuedDownloads(t *testing.T) {
	f := newAppFixture(t)
	f.server.Jobs = jobs.New(f.server.St, f.server.Lib, nil, nil, nil, f.server.Bus)
	f.policy("full")
	key := f.grant()["key"].(string)
	out := f.tool(key, "request_lecture_download", map[string]any{"lecture_ids": []string{"math-1"}, "kinds": []string{"slides"}}, 200).(map[string]any)
	if out["state"] != "accepted" {
		t.Fatal(out)
	}
	if e := os.WriteFile(f.server.bridge.trustPath, []byte(`{"mode":"full"}`), 0600); e != nil {
		t.Fatal(e)
	}
	f.tool(key, "list_courses", nil, 401)
	job, e := f.server.St.Job(t.Context(), "math-1-slides")
	if e != nil || job.State != "canceled" || f.server.bridge.trust.Mode != "ask" {
		t.Fatal(job, e)
	}
}

func TestDeskSlidePagesFromLocalOriginals(t *testing.T) {
	for _, ext := range []string{"ppt", "pptx"} {
		t.Run(ext, func(t *testing.T) {
			f := newAppFixture(t)
			f.policy("full")
			key := f.grant()["key"].(string)
			canvas := f.tool(key, "create_canvas", map[string]any{"title": "Slides", "open_in_app": false}, 200).(map[string]any)["receipt"].(map[string]any)["canvas_id"].(string)
			name := "slides." + ext
			b, e := os.ReadFile(filepath.Join("..", "library", "testdata", "study-office", name))
			if e != nil {
				t.Fatal(e)
			}
			if _, e = f.server.Lib.UploadFolderMaterial(t.Context(), canvas, name, bytes.NewReader(b)); e != nil {
				t.Fatal(e)
			}
			value := f.tool(key, "read_material_page", map[string]any{"canvas_id": canvas, "path": name, "page": 1, "include_image": true}, 200).(map[string]any)
			if value["count"].(float64) < 2 || value["text"] == "" || value["source_token"] == nil || value["boxes"] == nil || len(value["boxes"].([]any)) == 0 {
				t.Fatalf("missing slide geometry or text: count %v, boxes %v, text %q", value["count"], value["boxes"], value["text"])
			}
			b, e = base64.StdEncoding.DecodeString(value["data"].(string))
			if e != nil {
				t.Fatal(e)
			}
			if _, e = png.Decode(bytes.NewReader(b)); e != nil {
				t.Fatal(e)
			}
		})
	}
}

func TestRememberedCanvasCannotInspectAnotherCourse(t *testing.T) {
	f := newAppFixture(t)
	home, e := f.server.Lib.CreateCanvas(t.Context(), "Home", []string{"math"})
	if e != nil {
		t.Fatal(e)
	}
	other, e := f.server.Lib.CreateCanvas(t.Context(), "Other", []string{"science"})
	if e != nil {
		t.Fatal(e)
	}
	f.focusNotebook(home.ID)
	f.policy("canvas")
	key := f.grant()["key"].(string)
	f.focusNotebook(other.ID)
	f.tool(key, "get_canvas", map[string]any{"canvas_id": home.ID}, 200)
	for _, tool := range []string{"get_canvas", "read_learning_memory", "list_annotations", "read_canvas_region", "list_quizzes"} {
		f.tool(key, tool, map[string]any{"canvas_id": other.ID}, 403)
	}
	if f.server.focusCanvas(f.server.activeDesk()) != other.ID {
		t.Fatal("changed visible canvas")
	}
}

func TestDeskRegionUsesEachCanvasOwnerViewport(t *testing.T) {
	f := newAppFixture(t)
	f.policy("full")
	key := f.grant()["key"].(string)
	first, err := f.server.Lib.CreateCanvas(t.Context(), "First", nil)
	if err != nil {
		t.Fatal(err)
	}
	second, err := f.server.Lib.CreateCanvas(t.Context(), "Second", nil)
	if err != nil {
		t.Fatal(err)
	}
	region := func(canvas string, rect []int, want int) map[string]any {
		return f.tool(key, "read_canvas_region", map[string]any{"canvas_id": canvas, "region": rect}, want).(map[string]any)
	}
	check := func(canvas string, rect, want []int) {
		t.Helper()
		got, _ := json.Marshal(region(canvas, rect, 200)["region"])
		expected, _ := json.Marshal(want)
		if string(got) != string(expected) {
			t.Fatalf("region = %s, want %s", got, expected)
		}
	}
	focus := func(canvas, action string, rect []int) {
		f.call("POST", "/api/desk/notebook/"+strings.TrimPrefix(canvas, "nb:")+"/focus/"+strings.Repeat("a", 32)+"/"+action, f.server.Token, map[string]any{"viewport": rect}, 200)
	}
	check(first.ID, []int{0, 0, 5, 5}, []int{0, 0, 5, 5})
	region(first.ID, []int{12000, 12000, 10, 10}, 400)
	focus(first.ID, "open", []int{150, 250, 190, 160})
	check(first.ID, []int{100, 200, 75, 100}, []int{150, 250, 25, 50})
	focus(first.ID, "renew", []int{10, 20, 80, 120})
	focus(second.ID, "open", []int{-500, -300, 30, 30})
	focus(first.ID, "close", []int{1000, 2000, 30, 30}) // A late close belongs to the previous window.
	check(first.ID, []int{-100, -100, 400, 400}, []int{10, 20, 80, 120})
	region(second.ID, []int{10, 20, 80, 120}, 400)
	f.restartBridge()
	key = f.grant()["key"].(string)
	check(second.ID, []int{-510, -305, 100, 100}, []int{-500, -300, 30, 30})
}
