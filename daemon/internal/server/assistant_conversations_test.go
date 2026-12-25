package server

import (
	"errors"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
)

func TestAssistantConversationGuards(t *testing.T) {
	s := folderIntegratedServer(t, t.TempDir())
	s.HostKey = "only-the-host"
	h := s.Handler()
	request := func(method, url, body string, host bool, want int) {
		t.Helper()
		req := httptest.NewRequest(method, url, strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer fixture")
		if host {
			req.Header.Set(HostKeyHeader, s.HostKey)
		}
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		if w.Code != want {
			t.Fatalf("%s %s returned %d %s", method, url, w.Code, w.Body.String())
		}
	}
	const base = "/api/agent/conversations"
	const escaped = "/device%3AA%2Fturn%3F%23"
	const grant = "/api/agent/session-metadata" + escaped
	const metadata = `{"kind":"chat"}`
	request("PUT", grant, metadata, true, 400)
	const opaque = `{"log":"{\"type\":\"session\",\"id\":\"device:A/turn?#\",\"version\":3}\n"}`
	request("PUT", base+escaped, opaque, true, 200)
	request("PUT", grant, metadata, true, 200)
	request("GET", base+escaped, "", true, 200)
	opaqueRoot, e := os.OpenRoot(s.Lib.Root)
	if e != nil {
		t.Fatal(e)
	}
	imported, e := s.Lib.Native.Snapshot().Assistant(opaqueRoot, "device:A/turn?#")
	opaqueRoot.Close()
	if e != nil {
		t.Fatal(e)
	}
	request("DELETE", base+escaped+"?revision="+imported.Revision, "", true, 200)
	request("DELETE", grant, "", true, 200)

	const url = base + "/device%3Aone"
	const body = `{"log":"{\"type\":\"session\",\"id\":\"device:one\",\"version\":3}\n"}`
	request("GET", base, "", false, 403)
	request("PUT", url, body, false, 403)
	request("PUT", url, strings.Replace(body, "device:one", "mismatch", 1), true, 400)
	request("PUT", url, body, true, 200)
	request("GET", url, "", true, 200)
	request("PUT", url, strings.Replace(body, "3", "4", 1), true, 409)
	request("DELETE", url+"?revision=missing", "", true, 409)
	request("DELETE", url, "", false, 403)
	root, err := os.OpenRoot(s.Lib.Root)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	index, err := spaces.Open(root)
	if err != nil {
		t.Fatal(err)
	}
	info, err := index.Assistant(root, "device:one")
	if err != nil {
		t.Fatal(err)
	}
	if info.SpaceID != index.Personal().ID || strings.Contains(info.Dir(index.Format, index.Personal()), ":") {
		t.Fatal("wrong owner or unsafe path")
	}
	request("DELETE", url+"?revision="+info.Revision, "", true, 200)
	request("GET", url, "", true, 404)
	index, err = spaces.Open(root)
	if err != nil || len(index.Conversations) != 0 {
		t.Fatal("orphan", err)
	}
}

func TestAssistantThroughNodeAndReplica(t *testing.T) {
	if _, err := os.Stat(filepath.Join("..", "..", "..", "agent", "node_modules", "@earendil-works", "pi-coding-agent")); errors.Is(err, os.ErrNotExist) {
		t.Skip("install the agent dependencies to run the cross-runtime test")
	}
	exchange := t.TempDir()
	a, b := folderIntegratedServer(t, exchange), folderIntegratedServer(t, exchange)
	seedCourse(t, a, "opaque-course", "Test")
	node := startAgentProcessTest(t, a, `
import {Sessions} from "./src/sessions.mjs";
import assert from "node:assert/strict";
const sessions=new Sessions(process.cwd());
const mgr=sessions.create("opaque-course");
mgr.appendMessage({role:"user",content:"kept 🚀",timestamp:1});
await sessions.save(mgr);
const id=mgr.getSessionId();
const old=sessions.open(await sessions.find(id));
mgr.appendMessage({role:"user",content:"next",timestamp:2});
await sessions.save(mgr);
old.appendMessage({role:"user",content:"conflict",timestamp:3});
await assert.rejects(sessions.save(old),{status:409});
const list=await sessions.list();
assert.equal(list.length,1);
assert.equal(list[0].courseId,"opaque-course");
assert.equal(list[0].messageCount,2);
assert.equal(list[0].firstMessage,"kept 🚀");
`)
	node.wait()
	syncIntegrated(t, a)
	syncIntegrated(t, b)
	root, err := os.OpenRoot(b.Lib.Root)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	g := b.Lib.Native.Snapshot()
	list, err := g.AssistantList(root)
	if err != nil || len(list) != 1 || list[0].Messages != 2 || list[0].CourseID != "opaque-course" {
		t.Fatal("missing replicated chat", list, err)
	}
	record, err := g.Assistant(root, list[0].ID)
	if err != nil || !strings.Contains(record.Log, "next") || strings.Contains(record.Log, "conflict") {
		t.Fatal("lost edit", err)
	}
}

func putAssistantLog(t *testing.T, s *Server, id, body string) string {
	t.Helper()
	root, err := os.OpenRoot(s.Lib.Root)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	if _, err = s.Lib.Native.ChangeAssistant(root, id, "", "", []byte(body)); err != nil {
		t.Fatal(err)
	}
	g := s.Lib.Native.Snapshot()
	log, err := g.Assistant(root, id)
	if err != nil {
		t.Fatal(err)
	}
	return log.Dir(g.Format, g.Spaces[log.SpaceID]) + "/turns.jsonl"
}
