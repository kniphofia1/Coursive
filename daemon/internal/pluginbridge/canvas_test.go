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
