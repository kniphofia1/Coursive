package pluginbridge

import (
	"context"
	"testing"
)

func TestSelectionSlotClosedContextAndPermission(t *testing.T) {
	plugin := Plugin{ID: "words", State: StateEnabled, Actions: []Action{{ID: "lookup"}}, Slots: map[string]string{"word": "selection.actions"}}
	exec := &fakeExecutor{}
	reg := fakeRegistry{"words": plugin}
	bridge := Bridge{Registry: reg, Executor: exec}
	req := call("words", "lookup")
	req.ViewID = "word"
	req.Args = map[string]any{"selection": map[string]any{"card_id": "c", "kind": "markdown", "utf16_range": []int{0, 4}, "quote": "word"}}
	if r := bridge.Handle(t.Context(), req); r.Error == nil || r.Error.Code != CodePermissionDenied {
		t.Fatal(r)
	}
	plugin.Permissions = []string{"library.read"}
	reg["words"] = plugin
	req.RequestID = "extra"
	req.Args["file"] = "somewhere"
	if r := bridge.Handle(t.Context(), req); r.Error == nil {
		t.Fatal("accepted ambient context")
	}
	delete(req.Args, "file")
	req.RequestID = "ok"
	if r := bridge.Handle(t.Context(), req); r.Error != nil || exec.count() != 1 {
		t.Fatal(r, exec.count())
	}
	exec.run = func(context.Context) (Result, error) {
		return Result{ViewPatch: &ViewPatch{ViewID: "word", Patch: map[string]any{"canvas": map[string]any{}}}}, nil
	}
	req.RequestID = "write"
	if r := bridge.Handle(t.Context(), req); r.Error == nil || r.Error.Code != CodePermissionDenied {
		t.Fatal("ungranted canvas patch")
	}
}

func TestCanvasPatchRequiresToolOrWriteGrant(t *testing.T) {
	p := Plugin{Slots: map[string]string{"tool": "canvas.toolbar.tools", "item": "canvas.card.actions"}}
	patch := Result{ViewPatch: &ViewPatch{Patch: map[string]any{"canvas": map[string]any{}}}}
	for _, view := range []string{"", "unknown", "item", "tool"} {
		p.Permissions = nil
		err := validateCanvasPatch(p, Request{ViewID: view}, patch)
		if view == "tool" && err != nil || view != "tool" && (err == nil || err.Code != CodePermissionDenied) {
			t.Fatalf("view %q: %v", view, err)
		}
		p.Permissions = []string{"library.write"}
		if err := validateCanvasPatch(p, Request{ViewID: view}, patch); err != nil {
			t.Fatal(view, err)
		}
	}
}

func TestStudyPatchRequiresWriteAndExactSelection(t *testing.T) {
	p := Plugin{Permissions: []string{"library.read", "library.write"}, Slots: map[string]string{"save": "selection.actions"}, Actions: []Action{{ID: "add", Write: true, Permission: "library.write"}}}
	s := map[string]any{"quote": "page"}
	req := Request{ViewID: "save", ActionID: "add", Args: map[string]any{"selection": s}}
	merge := map[string]any{"selection": s}
	r := Result{ViewPatch: &ViewPatch{Patch: map[string]any{"merge": merge}}}
	if err := validateCanvasPatch(p, req, r); err != nil {
		t.Fatal(err)
	}
	p.Actions[0].Write = false
	if validateCanvasPatch(p, req, r) == nil {
		t.Fatal("read wrote study data")
	}
	p.Actions[0].Write = true
	merge["selection"] = map[string]any{"quote": "other"}
	if validateCanvasPatch(p, req, r) == nil {
		t.Fatal("wrong context")
	}
	r.ViewPatch.Patch = map[string]any{"speech": map[string]any{"text": "hello"}}
	if validateCanvasPatch(p, req, r) == nil {
		t.Fatal("no speech dependency")
	}
	p.Speech = true
	if err := validateCanvasPatch(p, req, r); err != nil {
		t.Fatal(err)
	}
}
