package pluginbridge

import (
	"encoding/json"
	"reflect"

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
	if result.ViewPatch == nil {
		return nil
	}
	patch := result.ViewPatch.Patch
	if v := patch["speech"]; v != nil {
		var u pluginfabric.Utterance
		raw, err := json.Marshal(v)
		if !plugin.Speech || err != nil || json.Unmarshal(raw, &u) != nil || !u.Valid() {
			return invalid("未声明的发音服务或参数无效")
		}
	}
	if patch["merge"] != nil || patch["study"] != nil {
		write := false
		for _, action := range plugin.Actions {
			if action.ID == req.ActionID && action.Write && action.Permission == "library.write" {
				write = true
			}
		}
		if !write || !granted(plugin.Permissions, "library.write") || !granted(plugin.Permissions, "library.read") {
			return &Error{Code: CodePermissionDenied, Message: "复习与来源修改需要读写授权"}
		}
		if value, ok := patch["merge"]; ok {
			m, ok := value.(map[string]any)
			if !ok || plugin.Slots[req.ViewID] != "selection.actions" || !reflect.DeepEqual(m["selection"], req.Args["selection"]) {
				return invalid("来源与当前选区不一致")
			}
		}
	}
	if patch["canvas"] != nil && plugin.Slots[req.ViewID] != "" && plugin.Slots[req.ViewID] != "canvas.toolbar.tools" && !granted(plugin.Permissions, "library.write") {
		return &Error{Code: CodePermissionDenied, Message: "画布写入需要 library.write"}
	}
	return nil
}
