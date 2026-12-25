package server

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/datasync"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
)

func TestNodeAndFolderSyncPreserveBothSessionEdits(t *testing.T) {
	exchange := t.TempDir()
	sender, receiver := folderIntegratedServer(t, exchange), folderIntegratedServer(t, exchange)
	putFolderIntegration(t, sender.Lib.Root, "courses/pilot/course.json", `{"id":"pilot","title":"Pilot"}`)
	putFolderIntegration(t, sender.Data.Roots.Data, "agent/sessions-meta.json", `{"imported":{"kind":"course","course_id":"pilot"}}`)
	putAssistantLog(t, sender, "imported", "{\"type\":\"session\",\"id\":\"imported\"}\n")
	syncIntegrated(t, sender)
	node := startAgentProcessTest(t, receiver, `
import assert from "node:assert/strict";
import { createInterface } from "node:readline";
import { Bot } from "./src/bot.mjs";

const bot = new Bot(process.argv[1]);
const input = createInterface({input: process.stdin});
const replies = input[Symbol.asyncIterator]();
async function waitForGo(stage) {
  process.stdout.write(stage + "\n");
  assert.equal((await replies.next()).value, "continue");
}

await bot.load();
const refresh = bot.refresh.bind(bot);
function pauseAfterRefresh() {
  bot.refresh = async () => {
    await refresh();
    bot.refresh = refresh;
    await waitForGo("snapshot");
  };
}
pauseAfterRefresh();
await bot.setKind("local", {kind: "course", course_id: "local-course"});
assert.equal(bot.kindOf("imported").course_id, "pilot");

pauseAfterRefresh();
const kind = {kind: "task"};
await assert.rejects(bot.setKind("retry", kind), {status: 500});
await waitForGo("rejected");
await bot.setKind("retry", kind);
assert.deepEqual(bot.kindOf("retry"), kind);
assert.equal(bot.kindOf("imported-later").course_id, "pilot");
input.close();
process.stdin.pause();
`)
	node.expect("snapshot")
	syncIntegrated(t, receiver)
	node.resume()

	node.expect("snapshot")
	p := filepath.Join(receiver.Data.Roots.Data, "agent", "sessions-meta.json")
	_, err := os.ReadFile(p)
	if err != nil {
		t.Fatal(err)
	}
	putFolderIntegration(t, sender.Data.Roots.Data, "agent/sessions-meta.json", `{"imported":{"kind":"course","course_id":"pilot"},"imported-later":{"kind":"course","course_id":"pilot"}}`)
	const secondLog = "{\"type\":\"session\",\"id\":\"imported-later\"}\n"
	putAssistantLog(t, sender, "imported-later", secondLog)
	syncIntegrated(t, sender)
	syncIntegrated(t, receiver)
	// The canonical full index has been installed before Node resumes its edit.
	healthy, err := os.ReadFile(p)
	if err != nil {
		t.Fatal(err)
	}
	putFolderIntegration(t, receiver.Data.Roots.Data, "agent/sessions-meta.json", "null")
	node.resume()
	node.expect("rejected")
	assertIntegrationBytes(t, receiver.Data.Roots.Data, "agent/sessions-meta.json", "null")
	putFolderIntegration(t, receiver.Data.Roots.Data, "agent/sessions-meta.json", string(healthy))
	node.resume()
	node.wait()
	meta, err := datasync.ReadFolderSessionMetadata(p)
	if err != nil || meta["imported"]["course_id"] != "pilot" || meta["local"]["course_id"] != "local-course" || meta["retry"]["kind"] != "task" {
		t.Fatalf("both edits and the retried update must survive: %v, %v", meta, err)
	}
}

func TestAgentSessionDeletionValidatesAndWaitsBeforeChangingDisk(t *testing.T) {
	s := folderIntegratedServer(t, t.TempDir())
	root := s.Data.Roots.Data
	const metaPath = "agent/sessions-meta.json"
	const logPath = "agent/sessions/target.jsonl"
	const meta = `{"target":{"kind":"course","course_id":"pilot"},"other":{"kind":"chat","extension":{"value":9007199254740993}}}`
	const wrongLog = "{\"type\":\"session\",\"id\":\"other\"}\n"
	const rightLog = "{\"type\":\"session\",\"id\":\"target\"}\n"
	putFolderIntegration(t, root, metaPath, meta)
	putFolderIntegration(t, root, logPath, wrongLog)
	s.HostKey = "host-fixture"
	handler := s.Handler()
	remove := func(log, token string) int {
		endpoint := "/api/agent/session-metadata/target"
		if log != "" {
			endpoint += "?log=" + url.QueryEscape(log)
		}
		r := httptest.NewRequest(http.MethodDelete, endpoint, nil)
		if token != "" {
			r.Header.Set("Authorization", "Bearer "+token)
		}
		r.Header.Set(HostKeyHeader, s.HostKey)
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		return w.Code
	}
	if code := remove("target.jsonl", ""); code != http.StatusUnauthorized {
		t.Fatalf("unauthenticated removal: %d", code)
	}
	for _, name := range []string{"../target.jsonl", `C:\target.jsonl`, "target.jsonl"} {
		if code := remove(name, s.Token); code != http.StatusConflict {
			t.Fatalf("unsafe or mismatched log %q: %d", name, code)
		}
	}
	assertIntegrationBytes(t, root, metaPath, meta)
	assertIntegrationBytes(t, root, logPath, wrongLog)

	putFolderIntegration(t, root, logPath, rightLog)
	putFolderIntegration(t, root, metaPath, "null")
	if code := remove("", s.Token); code != http.StatusInternalServerError {
		t.Fatalf("deletion with an unreadable index: %d", code)
	}
	assertIntegrationBytes(t, root, logPath, rightLog)
	putFolderIntegration(t, root, metaPath, meta)
	if code := remove("", s.Token); code != http.StatusOK {
		t.Fatalf("retry after repairing the index: %d", code)
	}
	// The metadata route must never delete a log by its path.
	assertIntegrationBytes(t, root, logPath, rightLog)
	raw, err := os.ReadFile(filepath.Join(root, metaPath))
	if err != nil || strings.Contains(string(raw), "target") || !strings.Contains(string(raw), "9007199254740993") {
		t.Fatalf("unrelated metadata was changed: %s, %v", raw, err)
	}

	// Represent a crash after removing the log but before publishing the index.
	putFolderIntegration(t, root, metaPath, meta)
	if code := remove("", s.Token); code != http.StatusOK {
		t.Fatalf("retry after removing the log: %d", code)
	}
	assertIntegrationBytes(t, root, metaPath, string(raw))

	reclassify := func(hostKey string) *httptest.ResponseRecorder {
		r := httptest.NewRequest(http.MethodPut, "/api/agent/session-metadata/other", strings.NewReader(`{"kind":"task"}`))
		r.Header.Set("Authorization", "Bearer "+s.Token)
		r.Header.Set(HostKeyHeader, hostKey)
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		return w
	}
	// The API token alone, which a tool's process can hold, cannot rescope a session.
	if w := reclassify(""); w.Code != http.StatusForbidden {
		t.Fatalf("reclassification without the host key: %d", w.Code)
	}
	if w := reclassify(s.HostKey); w.Code != http.StatusOK {
		t.Fatalf("reclassification: %d %s", w.Code, w.Body)
	}
	assertIntegrationBytes(t, root, metaPath, `{"other":{"extension":{"value":9007199254740993},"kind":"task"}}`)
}

func TestFolderSessionCacheCannotUndoLocalReassignment(t *testing.T) {
	root, data := t.TempDir(), t.TempDir()
	library, err := os.OpenRoot(root)
	if err != nil {
		t.Fatal(err)
	}
	_, err = spaces.Initialize(library)
	library.Close()
	if err != nil {
		t.Fatal(err)
	}
	sync := &datasync.Service{Roots: datasync.Roots{Library: root, Data: data}}
	if _, err := sync.Configure(context.Background(), datasync.Settings{Kind: "folder", LocalFolder: t.TempDir()}); err != nil {
		t.Fatal(err)
	}
	dir := filepath.Join(data, "agent", "course-sessions")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	global := filepath.Join(data, "agent", "sessions-meta.json")
	if err := os.WriteFile(global, []byte(`{"moved":{"course_id":"new","kind":"course"},"ordinary":{"kind":"chat"}}`), 0600); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(dir, "old.json"), []byte(`{"moved":{"course_id":"old"},"ordinary":{"course_id":"old"},"received":{"course_id":"old","kind":"course"}}`), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := sync.Sync(t.Context()); err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(global)
	if err != nil {
		t.Fatal(err)
	}
	var meta map[string]map[string]string
	if err := json.Unmarshal(b, &meta); err != nil {
		t.Fatal(err)
	}
	if meta["moved"]["course_id"] != "new" || meta["ordinary"]["kind"] != "chat" || meta["ordinary"]["course_id"] != "" || meta["received"] != nil {
		t.Fatalf("wrong merged metadata: %s", b)
	}
	before, err := os.Stat(global)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := sync.Sync(t.Context()); err != nil {
		t.Fatal(err)
	}
	after, err := os.Stat(global)
	if err != nil {
		t.Fatal(err)
	}
	if !os.SameFile(before, after) {
		t.Fatal("an unchanged course cache replaced the assistant's metadata file")
	}
}
