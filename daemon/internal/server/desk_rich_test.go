package server

import (
	"crypto/sha256"
	"encoding/json"
	"io/fs"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
	"time"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/library"
	"github.com/walkerkiller/coursive/daemon/internal/pdftest"
)

func boundDraft(f *appFixture, scope string, ops []map[string]any, want int) map[string]any {
	f.t.Helper()
	m := f.call("POST", "/desk/tool/canvas_map", scope, map[string]any{}, 200).(map[string]any)
	return f.call("POST", "/desk/tool/propose", scope, map[string]any{"base": m["base"], "title": "Review", "operations": ops}, want).(map[string]any)
}
func TestDeskAnnotationAnchorsDistinguishHiddenAndMissingCards(t *testing.T) {
	doc := board.StudyDocument{
		Layers: []board.StudyLayer{{ID: "main", Visible: true}, {ID: "hidden"}},
		Objects: []board.StudyObject{
			{ID: "note", Layer: "main", Type: "text", Generation: "markdown-annotation", Sources: []board.StudyAnchor{
				{ObjectID: "sheet", Quote: "visible"}, {ObjectID: "sheet", Quote: "former text"},
				{ObjectID: "private", Quote: "hidden"}, {ObjectID: "deleted", Quote: "saved quote"},
			}},
			{ID: "sheet", Layer: "main", Text: "visible", Page: 1}, {ID: "private", Layer: "hidden"},
		},
	}
	anchors := deskAnnotations(doc)[0]["anchors"].([]map[string]any)
	if len(anchors) != 3 || anchors[0]["status"] != "linked" || anchors[1]["status"] != "changed" ||
		anchors[2]["object_id"] != "deleted" || anchors[2]["status"] != "unavailable" {
		t.Fatalf("unexpected visible annotation anchors: %v", anchors)
	}
	points := [][3]float64{{10, 10, 1}}
	for _, tc := range []struct {
		name, layer     string
		page            int
		collapsed, want bool
	}{
		{"current page", "main", 1, false, true}, {"hidden layer", "hidden", 1, false, false},
		{"other page", "main", 2, false, false}, {"collapsed card", "main", 1, true, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			doc.Objects[1].Collapsed = tc.collapsed
			doc.Strokes = []board.StudyStroke{{Layer: tc.layer, Anchor: "sheet", Page: tc.page, Points: points}}
			m := (&Server{}).deskCanvasMap(doc, deskGrant{}, 0, "")
			cards := m["cards"].([]map[string]any)
			if cards[1]["anchored_ink"] != tc.want || (len(m["ink_bounds"].([]inkBox)) > 0) != tc.want {
				t.Fatalf("inconsistent ink visibility: %v", m)
			}
		})
	}
}

func TestScopedMaterialImportAndSourcedDraft(t *testing.T) {
	pdftest.RequirePagedRenderer(t)
	f := newAppFixture(t)
	key := f.grant()["key"].(string)
	canvas, scope := f.createBound(key)
	dir, e := filepath.EvalSymlinks(t.TempDir())
	if e != nil {
		t.Fatal(e)
	}
	name := filepath.Join(dir, "notes.md")
	if e = os.WriteFile(name, []byte("# Origin\n\nEvidence"), 0600); e != nil {
		t.Fatal(e)
	}
	pdf := filepath.Join(dir, "paper.pdf")
	pdftest.WriteTwoPagePDF(t, pdf)
	input := map[string]any{"request_id": "batch-1", "canvas_id": canvas, "paths": []string{name, pdf}}
	f.tool(key, "import_materials", input, 403)
	a := f.tool(scope, "import_materials", input, 200).(map[string]any)
	if f.tool(scope, "import_materials", input, 200).(map[string]any)["request_id"] != a["request_id"] {
		t.Fatal("duplicate")
	}
	if a["state"] != "pending" {
		t.Fatal("ask must review file imports", a)
	}
	f.decide(a["request_id"].(string), "accept")
	a = f.tool(scope, "import_materials", input, 200).(map[string]any)
	id := a["request_id"].(string)
	if a["state"] != "accepted" || a["receipt"].(map[string]any)["request_id"] != id {
		t.Fatal(a)
	}
	list := f.tool(scope, "list_folder", map[string]string{"query": "notes"}, 200).(map[string]any)
	if len(list["items"].([]any)) != 1 {
		t.Fatal(list)
	}
	part := f.tool(scope, "read_material_passage", map[string]any{"path": "notes.md", "offset": 10, "limit": 8}, 200).(map[string]any)
	token := part["source_token"].(string)
	op := map[string]any{"op": "add", "id": "handout", "layer": "main", "title": "Handout", "text": "# Lesson\n**Idea**", "x": 0, "y": 0, "sources": []string{"never-read"}}
	boundDraft(f, scope, []map[string]any{op}, 403)
	op["sources"] = []string{token}
	_, other := f.bindAction(f.grant()["key"].(string), "open_canvas", map[string]any{"canvas_id": canvas})
	boundDraft(f, other, []map[string]any{op}, 403)
	proofKey := sha256.Sum256([]byte(token))
	lease := f.server.bridge.proofs.items[proofKey]
	old := lease
	lease.Until = time.Now().Add(-time.Minute)
	f.server.bridge.proofs.items[proofKey] = lease
	boundDraft(f, scope, []map[string]any{op}, 403)
	f.server.bridge.proofs.items[proofKey] = old
	ops := []map[string]any{op, {"op": "add_material_card", "id": "paper", "layer": "main", "path": "paper.pdf", "x": 600, "y": 0}, {"op": "add_lecture_card", "id": "lesson", "layer": "main", "lecture_id": "math-1", "x": 1200, "y": 0}}
	staged := boundDraft(f, scope, ops, 200)
	task := staged["task"].(string)
	base := "/api/desk/notebook/" + strings.TrimPrefix(canvas, "nb:") + "/drafts/" + task
	f.call("POST", base+"/accepted", scope, nil, 401)
	meta := f.call("GET", base+"/material/paper", f.server.Token, nil, 200).(map[string]any)
	if meta["png"] == nil {
		t.Fatal("no native PDF preview")
	}
	f.call("POST", base+"/accepted", f.server.Token, nil, 200)
	doc, e := f.server.documentFor(t.Context(), canvas)
	if e != nil || len(doc.Objects) != 3 || doc.Objects[0].Format != "markdown" || len(doc.Objects[0].Sources) != 1 || doc.Objects[1].Type != "pdfdoc" || doc.Objects[2].Generation != "desk-lecture" {
		t.Fatalf("materialization: %v %v", doc.Objects, e)
	}
	aID := doc.Objects[0].Sources[0].ID
	f.server.bridge.proofs.items = nil
	result := f.call("GET", base+"/sources/"+aID, f.server.Token, nil, 200).(map[string]any)
	if result["text"] != "Evidence" {
		t.Fatal(result)
	}
	f.call("POST", base+"/undone", f.server.Token, nil, 200)
	d, e := f.server.documentFor(t.Context(), canvas)
	if e != nil || len(d.Objects) != 0 {
		t.Fatalf("undo %v: %+v", e, d.Objects)
	}
	f.decide(id, "undo")
	if b, e := os.ReadFile(name); e != nil || !strings.Contains(string(b), "Evidence") {
		t.Fatal("source lost", e)
	}
}
func TestDeskAcceptanceRechecksOriginalAndWholeBatch(t *testing.T) {
	f := newAppFixture(t)
	canvas, scope := f.createBound(f.grant()["key"].(string))
	ctx := t.Context()
	if _, e := f.server.Lib.UploadFolderMaterial(ctx, canvas, "read.md", strings.NewReader("evidence")); e != nil {
		t.Fatal(e)
	}
	part := f.tool(scope, "read_material_passage", map[string]string{"path": "read.md"}, 200).(map[string]any)
	op := map[string]any{"op": "add", "id": "note", "layer": "main", "title": "Note", "text": "body", "x": 0, "y": 0, "sources": []string{part["source_token"].(string)}}
	r := boundDraft(f, scope, []map[string]any{op}, 200)
	file, e := f.server.Lib.OpenFolderMaterial(ctx, canvas, "read.md")
	if e != nil {
		t.Fatal(e)
	}
	name := file.Name()
	file.Close()
	if e = os.WriteFile(name, []byte("changed"), 0600); e != nil {
		t.Fatal(e)
	}
	boundDraft(f, scope, []map[string]any{op}, 412)
	f.call("POST", "/api/desk/notebook/"+strings.TrimPrefix(canvas, "nb:")+"/drafts/"+r["task"].(string)+"/accepted", f.server.Token, nil, 412)
	d, e := f.server.documentFor(ctx, canvas)
	if e != nil || len(d.Objects) != 0 {
		b, _ := json.Marshal(d.Objects)
		t.Fatal(string(b), e)
	}
}

func TestRejectedMaterialAcceptanceLeavesNoAssetBatch(t *testing.T) {
	f := newAppFixture(t)
	ctx := t.Context()
	canvas, scope := f.createBound(f.grant()["key"].(string))
	_, e := f.server.Lib.UploadFolderMaterial(ctx, canvas, "proof.md", strings.NewReader("source"))
	if e != nil {
		t.Fatal(e)
	}
	ops := []map[string]any{{"op": "add_material_card", "id": "material", "layer": "main", "path": "proof.md", "x": 0, "y": 0}}
	task := boundDraft(f, scope, ops, 200)["task"].(string)
	raw := strings.TrimPrefix(canvas, "nb:")
	ctx, e = deskCtx(ctx, "notebook", raw)
	if e != nil {
		t.Fatal(e)
	}
	doc, e := f.server.Lib.StudyCanvas(ctx, raw)
	if e != nil {
		t.Fatal(e)
	}
	doc.Objects = append(doc.Objects, board.StudyObject{ID: "mine", Type: "text", Layer: "main", Text: "edit", W: 200, H: 150})
	if _, e = f.server.Lib.SaveStudyCanvas(ctx, raw, doc); e != nil {
		t.Fatal(e)
	}
	count := func() int {
		n := 0
		err := filepath.WalkDir(f.server.Lib.Root, func(p string, d fs.DirEntry, e error) error {
			if e != nil {
				return e
			}
			if strings.Contains(filepath.ToSlash(p), "/study-assets/") {
				n++
			}
			return nil
		})
		if err != nil {
			t.Fatal(err)
		}
		return n
	}
	before := count()
	f.call("POST", "/api/desk/notebook/"+raw+"/drafts/"+task+"/accepted", f.server.Token, nil, 409)
	if after := count(); after != before {
		t.Fatalf("asset paths before %d, after %d", before, after)
	}
}

func TestFolderRequestRecoveredAfterSessionAndActionReset(t *testing.T) {
	f := newAppFixture(t)
	canvas, scope := f.createBound(f.grant()["key"].(string))
	_, e := f.server.Lib.UploadFolderMaterial(t.Context(), canvas, "old.md", strings.NewReader("original"))
	if e != nil {
		t.Fatal(e)
	}
	args := map[string]any{"request_id": "move-once", "ops": []map[string]string{{"op": "rename", "path": "old.md", "to": "new.md"}}}
	first := f.tool(scope, "organize_folder", args, 200).(map[string]any)
	f.decide(first["request_id"].(string), "accept")
	first = f.tool(scope, "organize_folder", args, 200).(map[string]any)
	clear(f.server.bridge.actions)
	lib, e := library.Open(f.server.Lib.Root, f.server.St)
	if e != nil {
		t.Fatal(e)
	}
	f.server.Lib = lib
	visitor := f.grant()["key"].(string)
	_, newScope := f.bindAction(visitor, "open_canvas", map[string]any{"canvas_id": canvas})
	again := f.tool(newScope, "organize_folder", args, 200).(map[string]any)
	if again["state"] != "accepted" || !reflect.DeepEqual(first["receipt"], again["receipt"]) || first["request_id"] != again["request_id"] {
		t.Fatal("receipt changed on replay")
	}
	rows := f.tool(newScope, "list_folder", map[string]string{"query": "new.md"}, 200).(map[string]any)
	if len(rows["items"].([]any)) != 1 {
		t.Fatal("missing moved material")
	}
	args["ops"] = []map[string]string{{"op": "mkdir", "path": "elsewhere"}}
	f.tool(newScope, "organize_folder", args, 409)
}

func TestProposedCardDimensionsSurviveAcceptance(t *testing.T) {
	f := newAppFixture(t)
	canvas, scope := f.createBound(f.grant()["key"].(string))
	add := map[string]any{"op": "add", "id": "reading", "layer": "main", "title": "Study", "text": "Notes", "x": 0, "y": 0, "width": 900, "height": 1801}
	ops := []map[string]any{add}
	boundDraft(f, scope, ops, 400)
	add["height"] = 1100
	task := boundDraft(f, scope, ops, 200)["task"].(string)
	route := "/api/desk/notebook/" + strings.TrimPrefix(canvas, "nb:") + "/drafts/" + task
	f.call("POST", route+"/accepted", f.server.Token, nil, 200)
	doc, err := f.server.documentFor(t.Context(), canvas)
	if err != nil || len(doc.Objects) != 1 || doc.Objects[0].W != 900 || doc.Objects[0].H != 1100 {
		t.Fatal(doc.Objects, err)
	}
	f.call("POST", route+"/undone", f.server.Token, nil, 200)
	doc, err = f.server.documentFor(t.Context(), canvas)
	if err != nil || len(doc.Objects) != 0 {
		t.Fatal(doc.Objects, err)
	}
}

func TestDraftRequestRejectsHostOwnedMaterialGeometry(t *testing.T) {
	f := newAppFixture(t)
	canvas, scope := f.createBound(f.grant()["key"].(string))
	if _, err := f.server.Lib.UploadFolderMaterial(t.Context(), canvas, "note.md", strings.NewReader("note")); err != nil {
		t.Fatal(err)
	}
	for _, field := range []string{"initial_width", "INITIAL_HEIGHT", "materialized", "verified", "material_sha256"} {
		op := map[string]any{"op": "add_material_card", "id": "material", "layer": "main", "path": "note.md", "x": 0, "y": 0, field: nil}
		if field == "initial_width" {
			op[field] = 9000
		}
		boundDraft(f, scope, []map[string]any{op}, 400)
	}
	rows := f.call("GET", "/api/desk/notebook/"+strings.TrimPrefix(canvas, "nb:")+"/drafts", f.server.Token, nil, 200).([]any)
	if len(rows) != 0 {
		t.Fatal("invalid material operation staged")
	}
}

func TestSplitAnswerPreviewMatchesAcceptedBounds(t *testing.T) {
	f := newAppFixture(t)
	canvas, scope := f.createBound(f.grant()["key"].(string))
	ops := []map[string]any{
		{"op": "add", "title": "long", "id": "long", "layer": "main", "text": strings.Repeat("文", 350), "x": 0, "y": 0, "height": 850},
		{"op": "add", "title": "short", "id": "short", "layer": "main", "text": "Second section", "x": 0, "y": 882, "height": 260},
		{"op": "add", "title": "last", "id": "last", "layer": "main", "text": "Third section", "x": 0, "y": 1174, "height": 260},
	}
	task := boundDraft(f, scope, ops, 200)["task"].(string)
	route := "/api/desk/notebook/" + strings.TrimPrefix(canvas, "nb:") + "/drafts"
	drafts := f.call("GET", route, f.server.Token, nil, 200).([]any)
	preview := drafts[0].(map[string]any)["operations"].([]any)
	f.call("POST", route+"/"+task+"/accepted", f.server.Token, nil, 200)
	doc, err := f.server.documentFor(t.Context(), canvas)
	if err != nil || len(preview) != len(ops) || len(doc.Objects) != len(ops) {
		t.Fatal(preview, doc, err)
	}
	for i, card := range doc.Objects {
		op := preview[i].(map[string]any)
		if card.Y != op["y"] || card.H != op["initial_height"] || card.W != op["initial_width"] || card.Text != ops[i]["text"] || (i > 0 && doc.Objects[i-1].Y+doc.Objects[i-1].H >= card.Y) {
			t.Fatalf("card %d: preview %+v, accepted %+v", i, op, card)
		}
	}
}

func TestDeskPDFAnnotationIsAPassageNote(t *testing.T) {
	doc := board.StudyDocument{
		Layers: []board.StudyLayer{{ID: "main", Visible: true}},
		Objects: []board.StudyObject{
			{ID: "pdf", Layer: "main", Type: "pdfdoc", Page: 2, Text: "Page 2"},
			{ID: "aside", Layer: "main", Type: "text", Text: "My note", Generation: "pdf-annotation", Sources: []board.StudyAnchor{{ObjectID: "pdf", Page: 2, Quote: "Page 2"}}},
			{ID: "other", Layer: "main", Type: "conversation", Generation: "pdf-annotation"},
		},
	}
	notes := deskAnnotations(doc)
	if len(notes) != 1 || notes[0]["kind"] != "passageNote" || notes[0]["highlight"] != true || notes[0]["card_id"] != "aside" {
		t.Fatalf("unexpected PDF notes: %v", notes)
	}
	anchors := notes[0]["anchors"].([]map[string]any)
	if len(anchors) != 1 || anchors[0]["page"] != 2 || anchors[0]["status"] != "linked" {
		t.Fatalf("unexpected anchors: %v", anchors)
	}
}
