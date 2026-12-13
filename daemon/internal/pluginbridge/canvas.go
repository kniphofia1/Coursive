package pluginbridge

import (
	"encoding/json"

	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
)

// Slots carry an allowlisted host context. A selection invocation must
// forward the closed wire object verbatim, including its UTF-16 range.
func validateSlot(plugin Plugin, req Request) *Error {
	switch plugin.Slots[req.ViewID] {
	case "selection.actions":
		if !granted(plugin.Permissions, "library.read") {
			return &Error{Code: CodePermissionDenied, Message: "选区需要 library.read"}
		}
		raw, err := json.Marshal(req.Args["selection"])
		if err != nil || len(req.Args) != 1 {
			return invalid("只允许当前选区")
		}
		if _, e := pluginfabric.ParseSelection(raw); e != nil {
			return invalid("选区无效")
		}
	case "canvas.card.renderer", "canvas.card.actions":
		if !granted(plugin.Permissions, "library.read") {
			return &Error{Code: CodePermissionDenied, Message: "读取卡片需要 library.read"}
		}
	case "canvas.overlay":
		return invalid("被动叠加层不能调用动作")
	}
	return nil
}

func validateCanvasPatch(plugin Plugin, req Request, result Result) *Error {
	if result.ViewPatch != nil && result.ViewPatch.Patch["canvas"] != nil && plugin.Slots[req.ViewID] != "" && plugin.Slots[req.ViewID] != "canvas.toolbar.tools" && !granted(plugin.Permissions, "library.write") {
		return &Error{Code: CodePermissionDenied, Message: "画布写入需要 library.write"}
	}
	return nil
}
