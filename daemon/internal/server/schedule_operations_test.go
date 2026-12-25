package server

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/library"
	"github.com/walkerkiller/coursive/daemon/internal/sources"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

type scheduleOperationResponse struct {
	Item      store.ScheduleItem
	Duplicate bool
}

func readScheduleOperationResponse(t *testing.T, w *httptest.ResponseRecorder) scheduleOperationResponse {
	t.Helper()
	var out scheduleOperationResponse
	if err := json.Unmarshal(w.Body.Bytes(), &out); w.Code != http.StatusOK || err != nil || out.Item.ID == "" {
		t.Fatalf("schedule response: %d %s", w.Code, w.Body.String())
	}
	return out
}

func TestScheduleOperationReplaysCreatedAndMatchedRowsByID(t *testing.T) {
	for _, matching := range []bool{false, true} {
		name := "created"
		if matching {
			name = "existing"
		}
		t.Run(name, func(t *testing.T) {
			s, call := scheduleFixture(t)
			const route = "/api/creation-operations/schedule/card001"
			const body = `{"source":"agent","kind":"exam","title":"复习计划","due_date":"2026-12-05"}`
			var matchedID string
			path := s.Lib.Abs(s.Lib.Native.Snapshot().Personal().Dir() + "/space.json")
			var before []byte
			if matching {
				existing := readScheduleOperationResponse(t, call(http.MethodPost, "/api/schedule", `{"kind":"exam","title":"复习，计划","due_date":"2026-12-05"}`))
				matchedID = existing.Item.ID
				var err error
				before, err = os.ReadFile(path)
				if err != nil {
					t.Fatal(err)
				}
			}
			initial := readScheduleOperationResponse(t, call(http.MethodPost, route, body))
			if initial.Duplicate != matching || (matching && initial.Item.ID != matchedID) {
				t.Fatalf("wrong initial result: %+v", initial)
			}
			if matching {
				after, err := os.ReadFile(path)
				if err != nil || string(after) != string(before) {
					t.Fatalf("matching a user's schedule changed its snapshot: %v", err)
				}
			}
			itemRoute := "/api/schedule/" + initial.Item.ID
			w := call(http.MethodPatch, itemRoute, `{"title":"用户改了标题和时间","due_time":"19:00"}`)
			if w.Code != http.StatusOK {
				t.Fatalf("manual edit: %d %s", w.Code, w.Body.String())
			}
			replayed := readScheduleOperationResponse(t, call(http.MethodPost, route, body))
			if replayed.Item.ID != initial.Item.ID || replayed.Item.Title != "用户改了标题和时间" ||
				replayed.Item.DueTime != "19:00" || replayed.Duplicate != matching {
				t.Fatalf("replay did not preserve the later edit: %+v", replayed)
			}
			if w := call(http.MethodPost, route, strings.Replace(body, "复习计划", "同一张卡改内容", 1)); w.Code != http.StatusConflict {
				t.Fatalf("changed request: %d %s", w.Code, w.Body.String())
			}
			if w := call(http.MethodDelete, itemRoute, ""); w.Code != http.StatusOK {
				t.Fatalf("manual removal: %d %s", w.Code, w.Body.String())
			}
			if w := call(http.MethodPost, route, body); w.Code != http.StatusGone {
				t.Fatalf("removed row replay: %d %s", w.Code, w.Body.String())
			}
			if w := call(http.MethodGet, route, ""); w.Code != http.StatusGone {
				t.Fatalf("settled status: %d %s", w.Code, w.Body.String())
			}
			rows, err := s.St.Schedule(t.Context(), store.ScheduleQuery{})
			if err != nil || len(rows) != 0 {
				t.Fatalf("retry recreated a deleted row: %+v, %v", rows, err)
			}
		})
	}
}

func TestScheduleOperationKeepsItsExactLearningPlatformMatch(t *testing.T) {
	due := time.Now().Add(time.Hour)
	s, platform := lmsScheduleTestServer(t, []sources.Assignment{{ID: "work", Course: "c1", Title: "课堂练习", DueAt: &due}})
	lib, err := library.Open(t.TempDir(), s.St)
	if err != nil {
		t.Fatal(err)
	}
	s.Lib = lib
	if err := s.LMS.SetLink("demo/main", "c1", "library", false); err != nil {
		t.Fatal(err)
	}
	h := s.Handler()
	const route = "/api/creation-operations/schedule/card002"
	body := `{"source":"agent","kind":"homework","title":"课堂，练习","course_id":"library","due_date":"` +
		due.In(time.Local).Format("2006-01-02") + `"}`
	send := func() *httptest.ResponseRecorder {
		req := httptest.NewRequest(http.MethodPost, route, strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer test")
		w := httptest.NewRecorder()
		h.ServeHTTP(w, req)
		return w
	}
	initial := readScheduleOperationResponse(t, send())
	if !initial.Duplicate || initial.Item.ID != "lms:demo/main:work" {
		t.Fatalf("did not match the provider: %+v", initial)
	}
	platform.assignments[0].Title = "教师后来改了名称"
	if err := s.LMS.Sync(context.Background()); err != nil {
		t.Fatal(err)
	}
	current := readScheduleOperationResponse(t, send())
	if !current.Duplicate || current.Item.ID != initial.Item.ID || current.Item.Title != "教师后来改了名称" {
		t.Fatalf("replay lost the original match: %+v", current)
	}
	if err := s.LMS.Hide(initial.Item.ID); err != nil {
		t.Fatal(err)
	}
	if w := send(); w.Code != http.StatusGone {
		t.Fatalf("hidden assignment replay: %d %s", w.Code, w.Body.String())
	}
	if _, err := os.Stat(lib.Abs("schedule.json")); !os.IsNotExist(err) {
		t.Fatalf("matching a provider created a local schedule snapshot: %v", err)
	}
}

func TestConcurrentScheduleOperationRetriesReturnOneRow(t *testing.T) {
	s, call := scheduleFixture(t)
	const route = "/api/creation-operations/schedule/card003"
	const body = `{"source":"agent","kind":"exam","title":"复习计划","due_date":"2026-12-05"}`
	start := make(chan struct{})
	responses := make(chan *httptest.ResponseRecorder, 8)
	for range cap(responses) {
		go func() {
			<-start
			responses <- call(http.MethodPost, route, body)
		}()
	}
	close(start)
	result := readScheduleOperationResponse(t, <-responses)
	for range cap(responses) - 1 {
		replayed := readScheduleOperationResponse(t, <-responses)
		if replayed.Duplicate || replayed.Item.ID != result.Item.ID {
			t.Fatalf("retry changed the original result: %+v", replayed)
		}
	}
	rows, err := s.St.Schedule(t.Context(), store.ScheduleQuery{})
	if err != nil || len(rows) != 1 || rows[0].ID != result.Item.ID {
		t.Fatalf("concurrent operation rows: %+v, %v", rows, err)
	}
}

func TestNodeScheduleCardRecoversItsCommittedRowAfterResultWriteFails(t *testing.T) {
	if _, err := os.Stat(filepath.Join("..", "..", "..", "agent", "node_modules", "typebox", "package.json")); err != nil {
		if os.IsNotExist(err) {
			t.Skip("cross-runtime operation test requires npm ci in agent")
		}
		t.Fatal(err)
	}
	s := folderIntegratedServer(t, t.TempDir())
	node := startAgentProcessTest(t, s, `
import assert from "node:assert/strict";
import { mkdir, rename, rmdir } from "node:fs/promises";
import { Bot } from "./src/bot.mjs";
import { api, scheduleItemPath } from "./src/daemon.mjs";
import { applyOperationProposal, dismissOperationProposal } from "./src/operate.mjs";

const dir = process.argv[1];
const bot = new Bot(dir);
await bot.load();
const { id } = await bot.propose({
  kind: "schedule", title: "添加复习计划",
  op: { type: "new_schedule", receipt: true, item: { source: "agent", title: "复习计划", due_date: "2026-12-05" } },
});
const backup = bot.proposalsFile + ".fixture";
let itemId;
const blockedResult = async (method, path, body) => {
  const response = await api(method, path, body);
  itemId = response.item.id;
  await rename(bot.proposalsFile, backup);
  await mkdir(bot.proposalsFile);
  return response;
};
await assert.rejects(applyOperationProposal(id, { bot, api: blockedResult }));
assert.ok(itemId);
await rmdir(bot.proposalsFile);
await rename(backup, bot.proposalsFile);
await api("PATCH", scheduleItemPath(itemId), { title: "用户改过的复习计划" });

const reopened = new Bot(dir);
await reopened.load();
assert.equal(reopened.proposal(id).state, "pending");
await assert.rejects(dismissOperationProposal(id, { bot: reopened, api }), { status: 409 });
const replay = await applyOperationProposal(id, { bot: reopened, api });
assert.equal(replay.result.item.id, itemId);
assert.equal(replay.result.item.title, "用户改过的复习计划");
const rows = await api("GET", "/api/schedule");
assert.equal(rows.length, 1);
`)
	node.wait()
}
