package server

import (
	"encoding/json"
	"maps"
	"slices"
	"strings"
	"testing"
)

// Effects an external assistant may reach by calling a capability. The rest
// needs a card or the learner's own hand.
func TestTrustLimitsWhatExternalAssistantsCall(t *testing.T) {
	callable := map[string][]string{"ask": nil, "canvas": nil, "full": {"read", "navigate", "reversible"}}
	seen := map[string]bool{}
	for i := range capabilities {
		c := &capabilities[i]
		executable := c.Op != "" || c.Daemon
		if seen[c.ID] || c.Title == "" || executable != (c.Input != nil) || c.Op != "" && c.Daemon {
			t.Errorf("%s: repeated or incomplete", c.ID)
		}
		seen[c.ID] = true
		for trust, effects := range callable {
			allowed := c.refusal(trust) == ""
			if want := executable && slices.Contains(effects, c.Effect); allowed != want {
				t.Errorf("%s (%s) under %s: allowed=%v", c.ID, c.Effect, trust, allowed)
			}
		}
		if c.Effect == "human" && (c.Where == "" || executable) {
			t.Errorf("%s belongs to the learner", c.ID)
		}
	}
}

func TestExternalAssistantOperatesTheWindowUnderFullTrust(t *testing.T) {
	f := newCommandFixture(t)
	call := func(key string, body map[string]any, status int) map[string]any {
		t.Helper()
		out, _ := f.tool(key, "call_capability", body, status).(map[string]any)
		return out
	}
	open := func(id string, args map[string]any) map[string]any {
		return map[string]any{"id": "app.open", "request_id": id, "args": args}
	}
	schedule := open("r1", map[string]any{"target": "schedule", "day": "2026-12-30"})

	key := f.grant()["key"].(string)
	f.show(true, "a")
	if got := call(key, schedule, 200); got["state"] != "refused" || got["reason"] == nil {
		t.Fatal("a session without full trust operated the app", got)
	}
	f.policy("full")
	key = f.grant()["key"].(string)
	commands := f.answer("done")
	got := call(key, schedule, 200)
	if got["state"] != "done" || got["request_id"] != "r1" || <-commands != testView {
		t.Fatal(got)
	}
	// The same request reads its outcome. Nothing is answering any more.
	if got = call(key, schedule, 200); got["state"] != "done" {
		t.Fatal("a repeated request ran again", got)
	}
	call(key, open("r1", map[string]any{"target": "home"}), 409)
	// Another session does not share request IDs.
	other := f.grant()["key"].(string)
	commands = f.answer("unchanged")
	if got = call(other, schedule, 200); got["state"] != "unchanged" || <-commands != testView {
		t.Fatal(got)
	}
	for name, body := range map[string]map[string]any{
		"unknown property": open("x", map[string]any{"target": "home", "op": "canvas"}),
		"unknown target":   open("x", map[string]any{"target": "shell"}),
		"bad day":          open("x", map[string]any{"target": "schedule", "day": "tomorrow"}),
		"no target":        open("x", nil),
		"range":            {"id": "player.control", "args": map[string]any{"action": "speed", "rate": 9}},
	} {
		if got := call(key, body, 400); got["error"] == nil {
			t.Errorf("%s: %v", name, got)
		}
	}
	for name, body := range map[string]map[string]any{
		"missing lecture": open("x", map[string]any{"target": "lecture", "lecture_id": "absent"}),
		"no lecture":      open("x", map[string]any{"target": "lecture"}),
		"no position":     {"id": "player.control", "args": map[string]any{"action": "seek"}},
		"tool":            {"id": "canvas.create", "args": map[string]any{}},
		"not opened yet":  {"id": "canvas.save", "args": map[string]any{}},
		"learner only":    {"id": "assistant.authority", "args": map[string]any{"mode": "full"}},
	} {
		if got := call(key, body, 200); got["state"] != "refused" || got["reason"] == nil {
			t.Errorf("%s: %v", name, got)
		}
	}
	call(key, map[string]any{"id": "no.such", "args": map[string]any{}}, 404)
	// The learner's own commands cannot take an external request's outcome.
	if got := f.command(externalCommand+"0", "", 400); got["error"] == nil {
		t.Fatal(got)
	}
}

func TestFindAndDescribeCapabilities(t *testing.T) {
	f := newAppFixture(t)
	key := f.grant()["key"].(string)
	find := func(query string) map[string]map[string]any {
		out := map[string]map[string]any{}
		for _, row := range f.tool(key, "find_capabilities", map[string]any{"query": query}, 200).(map[string]any)["capabilities"].([]any) {
			c := row.(map[string]any)
			out[c["id"].(string)] = c
		}
		return out
	}
	all := find("")
	if all["app.open"]["use"] != "call_capability" || all["canvas.create"]["use"] != "tool" ||
		all["assistant.authority"]["use"] != "learner_only" || all["assistant.authority"]["where"] == nil {
		t.Fatal(all)
	}
	if all["canvas.save"] != nil {
		t.Fatal("a capability nobody can call was offered")
	}
	if got := find("Seek PLAY"); len(got) != 1 || got["player.control"] == nil {
		t.Fatal(got)
	}
	d := f.tool(key, "describe_capability", map[string]any{"id": "player.control"}, 200).(map[string]any)
	if d["input"].(map[string]any)["required"].([]any)[0] != "action" {
		t.Fatal(d)
	}
	f.tool(key, "describe_capability", map[string]any{"id": "nothing"}, 404)
}

// settingsApp plays a window that holds settings, like bot_ops.dart.
func settingsApp(f *commandFixture, values map[string]any) {
	go func() {
		for raw := range f.stream.Events {
			var e struct {
				Type string
				Data struct {
					ID, View string
					Op       struct {
						Op            string
						Read          []string
						Set, Expected map[string]any
					}
				}
			}
			if json.Unmarshal(raw, &e) != nil || e.Type != "ui_command" || e.Data.Op.Op != "settings" {
				continue
			}
			state, report := "unchanged", map[string]any{}
			for _, key := range e.Data.Op.Read {
				state, report[key] = "done", values[key]
			}
			for key, value := range e.Data.Op.Set {
				switch {
				case values[key] == value:
				case e.Data.Op.Expected != nil && values[key] != e.Data.Op.Expected[key]:
					report[key] = values[key]
				default:
					if state = "done"; e.Data.Op.Expected == nil {
						report[key] = values[key]
					}
					values[key] = value
				}
			}
			f.call("POST", "/api/ui/commands/"+e.Data.ID+"/ack", f.server.Token, map[string]any{"view": e.Data.View, "state": state, "values": report}, 200)
		}
	}()
}

func TestExternalAssistantChangesASettingAndUndoesIt(t *testing.T) {
	f := newCommandFixture(t)
	f.show(true, "a")
	values := map[string]any{"textScale": 1.0, "chatBubbles": true, "seekStepSec": 10.0, "themeMode": "system"}
	settingsApp(f, values)
	call := func(key, id, request string, args map[string]any, status int) map[string]any {
		t.Helper()
		out, _ := f.tool(key, "call_capability", map[string]any{"id": id, "request_id": request, "args": args}, status).(map[string]any)
		return out
	}
	larger := map[string]any{"textScale": 1.2, "chatBubbles": true}
	key := f.grant()["key"].(string)
	for _, id := range []string{"settings.read", "settings.change"} {
		if got := call(key, id, "early", map[string]any{}, 200); got["state"] != "refused" {
			t.Fatal("settings without full trust", got)
		}
	}
	f.policy("full")
	key = f.grant()["key"].(string)
	read := call(key, "settings.read", "read", nil, 200)
	if got := read["values"].(map[string]any); read["state"] != "done" || got["textScale"] != 1.0 || len(got) != 13 {
		t.Fatal(read)
	}
	for name, args := range map[string]map[string]any{
		"range": {"textScale": 9}, "type": {"chatBubbles": "yes"}, "fraction": {"seekStepSec": 7.5},
		"choice": {"themeMode": "blue"}, "another setting": {"homeTiles": "x"}, "operation": {"expected": "x"},
	} {
		if got := call(key, "settings.change", "bad", args, 400); got["error"] == nil {
			t.Errorf("%s: %v", name, got)
		}
	}

	made := call(key, "settings.change", "r1", larger, 200)
	receipt, _ := made["receipt_id"].(string)
	previous, _ := made["previous"].(map[string]any)
	if made["state"] != "done" || !receiptPattern.MatchString(receipt) || !maps.Equal(previous, map[string]any{"textScale": 1.0}) || values["textScale"] != 1.2 {
		t.Fatal(made, values)
	}
	// The request reads its outcome, also after a restart. It never runs again.
	values["textScale"] = 1.4
	f.server.commands = uiCommands{}
	if again := call(key, "settings.change", "r1", larger, 200); again["state"] != "done" || again["receipt_id"] != receipt || values["textScale"] != 1.4 {
		t.Fatal(again, values)
	}
	call(key, "settings.change", "r1", map[string]any{"textScale": 1.3}, 409)
	// The learner changed it since, so an undo leaves it alone and says so.
	undone := f.tool(key, "undo_action", map[string]any{"receipt_id": receipt}, 200).(map[string]any)
	if kept := undone["retained"].([]any); len(kept) != 1 || kept[0] != "界面字号" || values["textScale"] != 1.4 {
		t.Fatal(undone, values)
	}

	second := call(key, "settings.change", "r2", map[string]any{"textScale": 0.9, "themeMode": "dark"}, 200)
	receipt = second["receipt_id"].(string)
	history, _ := json.Marshal(f.call("GET", "/api/desk-bridge/receipts", f.server.Token, nil, 200))
	if !strings.Contains(string(history), receipt) {
		t.Fatal("the learner cannot find the change", string(history))
	}
	f.call("POST", "/api/desk-actions/"+receipt+"/undo", f.server.Token, nil, 200)
	if values["textScale"] != 1.4 || values["themeMode"] != "system" {
		t.Fatal(values)
	}
	if again := call(key, "settings.change", "r2", map[string]any{"textScale": 0.9, "themeMode": "dark"}, 200); again["state"] != "done" || again["reason"] == nil || values["themeMode"] != "system" {
		t.Fatal("an undone change came back", again, values)
	}

	// Nothing changed, so there is nothing to undo and no receipt.
	if got := call(key, "settings.change", "r3", map[string]any{"textScale": 1.4}, 200); got["state"] != "unchanged" || got["receipt_id"] != nil {
		t.Fatal(got)
	}
	// No window: nothing happened, and the same request may run later.
	f.show(false, "a")
	if got := call(key, "settings.change", "r4", larger, 200); got["state"] != "refused" || values["textScale"] != 1.4 {
		t.Fatal(got)
	}
	f.show(true, "a")
	if got := call(key, "settings.change", "r4", larger, 200); got["state"] != "done" || values["textScale"] != 1.2 {
		t.Fatal(got)
	}
}

// The daemon stopped after it sent a change and before it knew the outcome.
func TestAnInterruptedChangeIsUnknown(t *testing.T) {
	f := newCommandFixture(t)
	f.show(true, "a")
	f.policy("full")
	key := f.grant()["key"].(string)
	c, _ := findCapability("settings.change")
	args := map[string]any{"textScale": 1.2}
	op, _ := json.Marshal(c.operation(args))
	var session string
	for _, g := range f.server.bridge.grants {
		session = g.Session
	}
	id := "receipt-" + digest([]byte(c.ID + "|" + digest([]byte(session+"|lost"))))[:48]
	if err := f.server.openReceipt(t.Context(), &deskReceipt{ID: id, Name: c.ID, InputHash: digest(op)}); err != nil {
		t.Fatal(err)
	}
	got := f.tool(key, "call_capability", map[string]any{"id": c.ID, "request_id": "lost", "args": args}, 200).(map[string]any)
	if got["state"] != "unknown" || got["receipt_id"] != nil {
		t.Fatal(got)
	}
}
