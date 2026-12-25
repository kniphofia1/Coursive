package server

import (
	"bytes"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"image/png"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"reflect"
	"slices"
	"strings"
	"testing"
	"time"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/pdftest"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func drawerTestClient(t *testing.T, s *Server) func(string, string, any, int) map[string]any {
	t.Helper()
	h := s.Handler()
	return func(method, route string, body any, code int) map[string]any {
		t.Helper()
		b, _ := json.Marshal(body)
		req := httptest.NewRequest(method, route, bytes.NewReader(b))
		req.Header.Set("Authorization", "Bearer fixture")
		req.Header.Set(HostKeyHeader, s.HostKey)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		if w.Code != code {
			t.Fatalf("%s: %d %.350s", route, w.Code, w.Body.String())
		}
		var out map[string]any
		if err := json.Unmarshal(w.Body.Bytes(), &out); err != nil {
			t.Fatal(err)
		}
		return out
	}
}

func TestDrawerReadsWorksheetAndPreservesLaterWork(t *testing.T) {
	pdftest.RequirePagedRenderer(t)
	s := folderIntegratedServer(t, t.TempDir())
	s.HostKey = "fixture-host"
	ctx := s.Ctx
	canvas, e := s.Lib.CreateCanvas(ctx, "作业", nil)
	if e != nil {
		t.Fatal(e)
	}
	other, e := s.Lib.CreateCanvas(ctx, "其他画布", nil)
	if e != nil {
		t.Fatal(e)
	}
	// Folder materials are shared within a Space. Give the other canvas
	// its own Space so both originals exist under the same relative name.
	root, e := os.OpenRoot(s.Lib.Root)
	if e != nil {
		t.Fatal(e)
	}
	defer root.Close()
	catalog := s.Lib.Native
	target, e := catalog.AddSpace(root, catalog.Snapshot().Format.NewSpace("other", "其他空间"))
	if e != nil {
		t.Fatal(e)
	}
	if e = catalog.MoveCanvas(ctx, root, other.ID, target.ID, nil); e != nil {
		t.Fatal(e)
	}
	id := canvas.ID
	pdf := filepath.Join(t.TempDir(), "worksheet.pdf")
	pdftest.WriteCircuitWorksheet(t, pdf)
	raw, e := os.ReadFile(pdf)
	if e != nil {
		t.Fatal(e)
	}
	placed, e := s.Lib.ImportNotebookAsset(ctx, id, "worksheet.pdf", bytes.NewReader(raw), true)
	if e != nil {
		t.Fatal(e)
	}
	d, e := s.Lib.NotebookCanvas(ctx, id, nil)
	if e != nil {
		t.Fatal(e)
	}
	card := placed.Objects[0]
	card.ID = "sheet"
	card.Layer = "main"
	card.Page = 2
	d.Layers = append(d.Layers, board.StudyLayer{ID: "hidden", Name: "hidden", Visible: false})
	d.Objects = append(d.Objects, card, board.StudyObject{ID: "note", Type: "text", Layer: "main", Title: "文字笔记", Text: "notes", W: 120, H: 80}, board.StudyObject{ID: "private", Type: "text", Layer: "hidden", Title: "hidden title", Text: "hidden body", W: 120, H: 80})
	d, e = s.Lib.NotebookCanvas(ctx, id, &d)
	if e != nil {
		t.Fatal(e)
	}
	_, e = s.Lib.UploadFolderMaterial(ctx, canvas.ID, "worksheet.pdf", bytes.NewReader(raw))
	if e != nil {
		t.Fatal(e)
	}
	_, e = s.Lib.UploadFolderMaterial(ctx, other.ID, "worksheet.pdf", strings.NewReader("other original"))
	if e != nil {
		t.Fatal(e)
	}
	call := drawerTestClient(t, s)
	base := "/api/canvases/" + url.PathEscape(canvas.ID)
	q := "?session=chat&turn=first&run=run1"
	call("PUT", base+"/sessions/chat", nil, 200)
	tool := func(name, query string, body any, code int) map[string]any {
		t.Helper()
		return call("POST", base+"/workspace/"+name+q+query, body, code)
	}
	lookup := func(page int) map[string]any {
		return map[string]any{"card_id": "sheet", "page": page, "revision": d.Revision}
	}
	checkPNG := func(out map[string]any) []byte {
		t.Helper()
		b, e := base64.StdEncoding.DecodeString(out["data"].(string))
		if e != nil {
			t.Fatal(e)
		}
		if _, e = png.Decode(bytes.NewReader(b)); e != nil {
			t.Fatal(e)
		}
		return b
	}
	leasesBefore := len(s.bridge.proofs.items)
	for _, list := range []string{"list_canvas_cards", "list_canvas_annotations", "list_workspace_materials", "list_material_pages"} {
		args := map[string]any{}
		if list == "list_material_pages" {
			args["path"] = "worksheet.pdf"
		}
		out := tool(list, "", args, 200)
		if _, issued := out["source_token"]; issued || len(s.bridge.proofs.items) != leasesBefore {
			t.Fatalf("%s issued evidence for a listing", list)
		}
	}
	m := tool("list_canvas_cards", "", map[string]any{}, 200)
	if m["total"] != float64(2) || strings.Contains(fmt.Sprint(m), "private") {
		t.Fatal(m)
	}
	tool("read_canvas_card", "", map[string]any{"card_id": "private", "revision": d.Revision}, 400)
	call("POST", "/api/canvases/"+url.PathEscape(other.ID)+"/workspace/read_material_page"+q, map[string]any{"path": "worksheet.pdf", "page": 1}, 403)
	off := tool("read_canvas_card", "", lookup(1), 200)
	if off["data"] != nil || off["visual_needed"] != true {
		t.Fatal("visual policy", off)
	}
	current := tool("read_canvas_card", "&visuals=1", lookup(0), 200)
	if strings.TrimSpace(current["source"].(map[string]any)["text"].(string)) != "2" {
		t.Fatal("current page")
	}
	second := checkPNG(current)
	material := map[string]any{"path": "worksheet.pdf", "page": 3, "include_image": true}
	file := tool("read_material_page", "&visuals=1", material, 200)
	if bytes.Equal(checkPNG(file), second) {
		t.Fatal("page images did not change")
	}
	pages := tool("list_material_pages", "", map[string]any{"path": "worksheet.pdf"}, 200)
	if pages["count"] != float64(3) {
		t.Fatal(pages)
	}
	token := file["source_token"]
	quiz := tool("create_canvas_quiz", "&quiz=1", map[string]any{"title": "练习", "questions": []any{map[string]any{"stem": "选择正确的输出。", "source_token": token, "options": []any{map[string]string{"text": "0", "rationale": "输入为低。"}, map[string]string{"text": "1", "rationale": "输入不匹配。"}}, "answer": 0}}}, 200)
	if quiz["quiz_id"] == nil {
		t.Fatal(quiz)
	}
	ops := []any{map[string]any{"op": "add", "id": "summary", "layer": "main", "title": "解题笔记", "text": "核对输出。", "x": 600, "y": 100, "sources": []any{token}}, map[string]any{"op": "add_quiz_card", "id": "practice", "quiz_id": quiz["quiz_id"], "title": "练习", "x": 600, "y": 450, "layer": "main"}}
	proposal := map[string]any{"title": "讲解与练习", "base": m["base"], "operations": ops}
	tool("propose", "", proposal, 403)
	call("POST", base+"/workspace/propose"+strings.Replace(q, "run1", "another", 1)+"&edit=1", proposal, 403)
	receipt := tool("propose", "&edit=1&auto_apply=1", proposal, 200)
	if receipt["state"] != "accepted" {
		t.Fatal(receipt)
	}
	d, e = s.Lib.NotebookCanvas(ctx, id, nil)
	if e != nil {
		t.Fatal(e)
	}
	d.Strokes = append(d.Strokes, board.StudyStroke{ID: "later", Layer: "main", Anchor: "summary", Tool: "pen", Width: 2, Points: [][3]float64{{610, 110, 1}, {620, 115, 1}}})
	d, e = s.Lib.NotebookCanvas(ctx, id, &d)
	if e != nil {
		t.Fatal(e)
	}
	if _, e = s.Lib.AddQuizAttempt(ctx, quiz["quiz_id"].(string), 1, []int{0}); e != nil {
		t.Fatal(e)
	}
	undone := call("POST", "/api/desk/notebook/"+id+"/drafts/"+receipt["task"].(string)+"/undone", nil, 200)
	if !strings.Contains(fmt.Sprint(undone["retained"]), "summary") {
		t.Fatal(undone)
	}
	d, e = s.Lib.NotebookCanvas(ctx, id, nil)
	if e != nil || len(d.Strokes) != 1 || d.Strokes[0].Anchor != "summary" {
		t.Fatal("lost ink", e)
	}
	attempts, e := s.St.QuizAttempts(ctx, quiz["quiz_id"].(string))
	if e != nil || len(attempts) != 1 {
		t.Fatal("lost practice attempt", e)
	}
}

func TestDrawerReadsLatestRevisionAndReviewsBeforeWriting(t *testing.T) {
	s := folderIntegratedServer(t, t.TempDir())
	s.HostKey = "fixture-host"
	canvas, err := s.Lib.CreateCanvas(s.Ctx, "Review", nil)
	if err != nil {
		t.Fatal(err)
	}
	id := canvas.ID
	document := func(next *board.StudyDocument) board.StudyDocument {
		t.Helper()
		d, err := s.Lib.NotebookCanvas(s.Ctx, id, next)
		if err != nil {
			t.Fatal(err)
		}
		return d
	}
	d := document(nil)
	d.Objects = append(d.Objects, board.StudyObject{ID: "note", Type: "text", Layer: "main", Text: "first", W: 120, H: 80})
	d = document(&d)
	base := "/api/canvases/" + url.PathEscape(canvas.ID)
	call := drawerTestClient(t, s)
	call("PUT", base+"/sessions/chat", nil, 200)
	workspace := base + "/workspace/"
	run := "?session=chat&turn=first&run=run1"
	read := func() map[string]any {
		t.Helper()
		return call("POST", workspace+"read_canvas_card"+run, map[string]any{"card_id": "note", "revision": d.Revision}, 200)
	}
	original := read()
	d.Objects[0].Text = "learner revision"
	d.Strokes = append(d.Strokes, board.StudyStroke{ID: "ink", Tool: "pen", Layer: "main", Width: 2, Points: [][3]float64{{0, 0, 1}, {10, 10, 1}}})
	document(&d)
	before := document(nil)
	fresh := read()
	if before.Revision <= d.Revision || fresh["revision"] != float64(before.Revision) || fresh["source"].(map[string]any)["text"] != "learner revision" {
		t.Fatal("card read did not follow the learner edit", fresh)
	}
	op := map[string]any{"op": "add", "id": "summary", "title": "Summary", "text": "Reviewed note", "layer": "main", "x": 300, "y": 50, "sources": []any{fresh["source_token"]}}
	proposal := map[string]any{"base": d.BaseHash, "title": "Review", "operations": []any{op}}
	route := workspace + "propose" + run + "&edit=1"
	call("POST", route, proposal, 409)
	proposal["base"] = before.BaseHash
	op["sources"] = []any{original["source_token"]}
	call("POST", route, proposal, 412)
	op["sources"] = []any{fresh["source_token"]}
	receipt := call("POST", route, proposal, 200)
	if receipt["state"] != "pending" || !reflect.DeepEqual(before, document(nil)) {
		t.Fatal("staging changed the canvas before confirmation", receipt)
	}
	call("POST", "/api/desk/notebook/"+id+"/drafts/"+receipt["task"].(string)+"/accepted", nil, 200)
	after := document(nil)
	if after.Revision <= before.Revision || len(after.Objects) != len(before.Objects)+1 ||
		!slices.ContainsFunc(after.Objects, func(c board.StudyObject) bool { return c.ID == "summary" && c.Text == "Reviewed note" }) ||
		!reflect.DeepEqual(after.Strokes, before.Strokes) {
		t.Fatal("confirmation did not apply the reviewed card and preserve ink")
	}
}

func TestEmptyEvidenceCannotReserveLease(t *testing.T) {
	var proofs evidenceStore
	token, err := proofs.issue("session", "task", time.Now().Add(time.Minute), evidenceRead{})
	if err == nil || token != "" || len(proofs.items) != 0 {
		t.Fatal("empty evidence allocated a lease")
	}
}

func TestDrawerCourseResourcesRespectCanvasPacks(t *testing.T) {
	s := folderIntegratedServer(t, t.TempDir())
	ctx := s.Ctx
	for _, course := range []string{"selected", "other"} {
		lecture := course + "-lesson"
		seedCourse(t, s, course, course)
		lec := seedLecture(t, s, course, lecture, "演示课")
		file := lec.Dir + "/slides.pdf"
		if err := s.St.PutAsset(ctx, store.Asset{LectureID: lecture, Kind: "courseware", Path: file}); err != nil {
			t.Fatal(err)
		}
		putFolderIntegration(t, s.Lib.Root, file, course)
	}
	canvas, err := s.Lib.CreateCanvas(ctx, "读书", []string{"selected"})
	if err != nil {
		t.Fatal(err)
	}
	rows, err := s.Lib.DrawerCourseResources(ctx, canvas.ID, "")
	if err != nil || len(rows) != 2 {
		t.Fatalf("resources %v %v", rows, err)
	}
	for _, row := range rows {
		if row.Lecture != "selected-lesson" {
			t.Fatal(row)
		}
	}
	rows, err = s.Lib.DrawerCourseResources(ctx, canvas.ID, "slides")
	if err != nil || len(rows) != 1 || rows[0].Kind != "courseware" {
		t.Fatal(rows, err)
	}
	file, err := s.Lib.OpenDrawerCourseware(ctx, rows[0].Lecture, rows[0].Path)
	if err != nil {
		t.Fatal(err)
	}
	file.Close()
	if _, _, err = s.drawerPage(ctx, canvas.ID, "other-lesson", "courses/other/slides.pdf", 1); err == nil {
		t.Fatal("read outside the canvas course")
	}
}
