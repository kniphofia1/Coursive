package server

import (
	"net/url"
	"strings"
	"testing"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
)

func examplePlan() map[string]string {
	return map[string]string{"bottleneck": "slope versus height", "interaction": "move the point", "visual_mapping": "plot fills 70% of the view", "initial_example": "x = 2 on y = x²"}
}

func TestWidgetProposalReviewEditAndUndo(t *testing.T) {
	f := newAppFixture(t)
	canvas, scope := f.createBound(f.grant()["key"].(string))
	const source = "<button>Run</button><script>document.title='test'</script>"
	op := map[string]any{"op": "add_widget_card", "teaching_plan": examplePlan(), "id": "demo", "format": "html", "title": "Motion", "layer": "main", "x": 0, "y": 0, "text": source}
	route := func(edit map[string]any) string {
		t.Helper()
		task := boundDraft(f, scope, []map[string]any{edit}, 200)["task"].(string)
		return "/api/desk/notebook/" + strings.TrimPrefix(canvas, "nb:") + "/drafts/" + task
	}
	check := func(want, format string) {
		t.Helper()
		doc, err := f.server.documentFor(t.Context(), canvas)
		if err != nil {
			t.Fatal(err)
		}
		if want == "" {
			if len(doc.Objects) != 0 {
				t.Fatal("unexpected write", doc.Objects)
			}
			return
		}
		if len(doc.Objects) != 1 || doc.Objects[0].Type != "widget" || doc.Objects[0].Text != want || doc.Objects[0].Format != format {
			t.Fatalf("wrong materialization: %+v", doc.Objects)
		}
	}
	add := route(op)
	check("", "")
	f.call("POST", add+"/accepted", f.server.Token, nil, 200)
	check(source, "html")
	_, scope = f.bindAction(f.grant()["key"].(string), "open_canvas", map[string]any{"canvas_id": canvas})
	m := f.call("POST", "/desk/tool/canvas_map", scope, map[string]any{}, 200).(map[string]any)
	if strings.Contains(m["cards"].([]any)[0].(map[string]any)["summary"].(string), "script") {
		t.Error("source reached the map")
	}
	read := f.call("POST", "/desk/tool/source_slice", scope, map[string]any{"card": "demo", "revision": m["revision"]}, 200).(map[string]any)
	if strings.Contains(read["text"].(string), "<button>") || read["anchor"].(map[string]any)["kind"] != "text" {
		t.Error("invalid fallback or anchor", read)
	}
	edit := route(map[string]any{"op": "update", "id": "demo", "text": "<svg/>", "format": "svg", "sources": []string{read["source_token"].(string)}})
	f.call("POST", edit+"/accepted", f.server.Token, nil, 200)
	check("<svg/>", "svg")
	f.call("POST", edit+"/undone", f.server.Token, nil, 200)
	check(source, "html")
	f.call("POST", add+"/undone", f.server.Token, nil, 200)
	check("", "")
}

func TestReviewedWidgetMaterials(t *testing.T) {
	f := newAppFixture(t)
	canvas, scope := f.createBound(f.grant()["key"].(string))
	var ops []map[string]any
	html := strings.Repeat("界", 25000) + "<button>Test</button>"
	for ext, source := range map[string]string{"html": html, "svg": "<svg/>"} {
		name := "sample." + ext
		if _, err := f.server.Lib.UploadFolderMaterial(t.Context(), canvas, name, strings.NewReader(source)); err != nil {
			t.Fatal(err)
		}
		ops = append(ops, map[string]any{"op": "add_material_card", "id": "card-" + ext, "layer": "main", "path": name, "x": 0, "y": 0})
	}
	task := boundDraft(f, scope, ops, 200)["task"].(string)
	route := "/api/desk/notebook/" + strings.TrimPrefix(canvas, "nb:") + "/drafts/" + task
	preview := f.call("GET", route+"/material/card-html", f.server.Token, nil, 200).(map[string]any)
	if preview["text"] != html {
		t.Fatal("truncated widget preview")
	}
	f.call("POST", route+"/accepted", f.server.Token, nil, 200)
	doc, err := f.server.documentFor(t.Context(), canvas)
	if err != nil || len(doc.Objects) != 2 {
		t.Fatal(doc.Objects, err)
	}
	for _, card := range doc.Objects {
		if card.Type != "widget" || card.ID != "card-"+card.Format || card.Text == "" || card.Path != "" {
			t.Fatal(card)
		}
	}
	f.call("POST", route+"/undone", f.server.Token, nil, 200)
}

func TestDrawerWidgetGrantIsSingleAndReviewed(t *testing.T) {
	s := folderIntegratedServer(t, t.TempDir())
	s.HostKey = "fixture-host"
	canvas, err := s.Lib.CreateCanvas(s.Ctx, "Sketch", nil)
	if err != nil {
		t.Fatal(err)
	}
	call := drawerTestClient(t, s)
	base := "/api/canvases/" + url.PathEscape(canvas.ID)
	call("PUT", base+"/sessions/chat", nil, 200)
	query := "?session=chat&turn=demo&run=example&edit=1&auto_apply=1&widget=1"
	m := call("POST", base+"/workspace/list_canvas_cards"+query, map[string]any{}, 200)
	op := map[string]any{"op": "add", "layer": "main", "id": "demo", "title": "Demo", "text": "note", "x": 0, "y": 0}
	submit := func(status int) map[string]any {
		t.Helper()
		return call("POST", base+"/workspace/propose"+query, map[string]any{"base": m["base"], "title": "Demo", "operations": []any{op}}, status)
	}
	submit(400)
	op["op"], op["format"], op["text"] = "add_widget_card", "html", strings.Repeat("<", 256<<10)
	submit(400)
	op["teaching_plan"] = examplePlan()
	if receipt := submit(200); receipt["state"] != "pending" {
		t.Fatal(receipt)
	}
}

func TestDrawerWidgetSourceUpdateAlwaysWaitsForReview(t *testing.T) {
	s := folderIntegratedServer(t, t.TempDir())
	s.HostKey = "fixture-host"
	canvas, err := s.Lib.CreateCanvas(s.Ctx, "Sketch", nil)
	if err != nil {
		t.Fatal(err)
	}
	id := canvas.ID
	d, err := s.Lib.NotebookCanvas(s.Ctx, id, nil)
	if err != nil {
		t.Fatal(err)
	}
	const source = "<p>saved</p>"
	d.Objects = append(d.Objects, board.StudyObject{Type: "widget", ID: "demo", Layer: "main", Format: "html", Text: source, Responses: map[string]string{"widget_state": `{"saved":1}`}, W: 300, H: 300})
	if _, err = s.Lib.NotebookCanvas(s.Ctx, id, &d); err != nil {
		t.Fatal(err)
	}
	call := drawerTestClient(t, s)
	base := "/api/canvases/" + url.PathEscape(id)
	call("PUT", base+"/sessions/chat", nil, 200)
	query := "?session=chat&turn=edit&run=example&edit=1&auto_apply=1"
	m := call("POST", base+"/workspace/list_canvas_cards"+query, map[string]any{}, 200)
	op := map[string]any{"op": "update", "id": "demo", "text": "<p>replacement</p>"}
	receipt := call("POST", base+"/workspace/propose"+query, map[string]any{"base": m["base"], "title": "Edit", "operations": []any{op}}, 200)
	got, err := s.Lib.NotebookCanvas(s.Ctx, id, nil)
	if err != nil || receipt["state"] != "pending" || got.Objects[0].Text != source {
		t.Fatal(receipt, err)
	}
	route := "/api/desk/notebook/" + id + "/drafts/" + receipt["task"].(string)
	call("POST", route+"/accepted", nil, 200)
	got, err = s.Lib.NotebookCanvas(s.Ctx, id, nil)
	if err != nil || len(got.Objects[0].Responses) != 0 || got.Objects[0].Text != op["text"] {
		t.Error("stale state after update", got.Objects[0].Responses, err)
	}
	call("POST", route+"/undone", nil, 200)
	got, err = s.Lib.NotebookCanvas(s.Ctx, id, nil)
	if err != nil || got.Objects[0].Responses["widget_state"] != `{"saved":1}` || got.Objects[0].Text != source {
		t.Fatal("undo did not restore the original demo and its state", err)
	}
}

func TestDeskMaterialStopsAtWidgetLimit(t *testing.T) {
	r := strings.NewReader(strings.Repeat("a", 1<<20))
	if _, err := deskMaterialHash("demo.HTML", r); err != board.ErrStudyLimit || r.Len() != (1<<20)-(256<<10)-1 {
		t.Fatal(err, r.Len())
	}
}
