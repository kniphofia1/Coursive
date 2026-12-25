package server

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/binary"
	"encoding/json"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/asr"
	"github.com/walkerkiller/coursive/daemon/internal/jobs"
	"github.com/walkerkiller/coursive/daemon/internal/mineru"
	"github.com/walkerkiller/coursive/daemon/internal/pdftest"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

type recordingCloud struct {
	credential atomic.Uint32
	bytes      atomic.Int64
	mode       atomic.Value
}

func (p *recordingCloud) Status() mineru.Status {
	return mineru.Status{CredentialFingerprint: [32]byte{byte(p.credential.Load())}, Mode: p.mode.Load().(string), MaxBytes: 1 << 20}
}
func (p *recordingCloud) Parse(ctx context.Context, file, out string, _ mineru.Progress) (int, string, error) {
	if e := mineru.ConfirmUpload(ctx, "https://storage.example.test/course/one.pdf?sig=private-fixture"); e != nil {
		return 0, "", e
	}
	b, e := os.ReadFile(file)
	if e != nil {
		return 0, "", e
	}
	p.bytes.Add(int64(len(b)))
	if e = os.MkdirAll(out, 0700); e != nil {
		return 0, "", e
	}
	return 1, "flash", os.WriteFile(filepath.Join(out, "full.md"), []byte("verified preparation"), 0600)
}
func (f *appFixture) waitPhase(id, want string) string {
	f.t.Helper()
	until := time.Now().Add(8 * time.Second)
	for time.Now().Before(until) {
		f.server.bridge.mu.Lock()
		a := f.server.bridge.actions[id]
		phase, challenge, state, reason := a.Phase, a.Challenge, a.State, a.Failure
		f.server.bridge.mu.Unlock()
		if phase == want || state == want {
			return challenge
		}
		if state == "expired" && want != "expired" {
			f.t.Fatalf("unexpected expiry: %s", reason)
		}
		time.Sleep(5 * time.Millisecond)
	}
	f.t.Fatalf("action did not reach %s", want)
	return ""
}
func TestPerFileCloudReviewSendsZeroBytesUntilDestinationConsent(t *testing.T) {
	for _, scenario := range []string{"dismiss", "cancel-at-upload", "changed-file", "changed-provider", "changed-credential", "changed-before-reservation", "approved"} {
		t.Run(scenario, func(t *testing.T) {
			f := newAppFixture(t)
			p := new(recordingCloud)
			p.mode.Store("flash")
			f.server.bridge.parser = p
			key := f.grant()["key"].(string)
			canvas, scope := f.bindWithTrust(key, "create_canvas", map[string]any{"title": "Trusted workspace", "course_id": "math"}, true)
			body := "fixture paper"
			if _, e := f.server.Lib.UploadFolderMaterial(t.Context(), canvas, "paper.pdf", strings.NewReader(body)); e != nil {
				t.Fatal(e)
			}
			if scenario == "dismiss" || scenario == "changed-file" {
				f.policy("full")
				discovery := f.grant()["key"].(string)
				binding := f.call("POST", "/desk/app/bind", discovery, map[string]string{"pair": f.currentPair()}, 200).(map[string]any)
				scope = binding["key"].(string)
			}
			input := map[string]any{"canvas_id": canvas, "path": "paper.pdf", "action": "mineru"}
			r := f.tool(scope, "request_material_prepare", input, 200).(map[string]any)
			id := r["request_id"].(string)
			f.decide(id, "accept")
			code := f.waitPhase(id, "provider")
			if code == "" || p.bytes.Load() != 0 {
				t.Fatal("general approval uploaded bytes")
			}
			if scenario == "dismiss" {
				f.decide(id, "dismiss")
				f.waitPhase(id, "dismissed")
				if p.bytes.Load() != 0 {
					t.Fatal("dismissed upload")
				}
				return
			}
			consent := "/api/desk-actions/" + id + "/consent"
			f.call("POST", consent, f.server.ScheduledToken, map[string]string{"challenge": code}, 403)
			f.call("POST", consent, f.server.Token, map[string]string{"challenge": "stale"}, 409)
			if scenario == "changed-before-reservation" {
				p.credential.Add(1)
				f.call("POST", consent, f.server.Token, map[string]string{"challenge": code}, 412)
				if p.bytes.Load() != 0 {
					t.Fatal("file sent after credential change")
				}
				return
			}
			f.call("POST", consent, f.server.Token, map[string]string{"challenge": code}, 200)
			upload := f.waitPhase(id, "upload")
			if upload == code || upload == "" || p.bytes.Load() != 0 {
				t.Fatal("no independent upload authorization")
			}
			foreground := f.call("GET", "/api/desk-actions", f.server.Token, nil, 200).([]any)[0].(map[string]any)
			details := foreground["preparation"].(map[string]any)
			if details["sha256"] != digest([]byte(body)) || details["size"] != float64(len(body)) || foreground["upload_destination"] != "https://storage.example.test/course/one.pdf" {
				t.Fatal("incorrect cloud confirmation details")
			}
			switch scenario {
			case "cancel-at-upload":
				f.decide(id, "dismiss")
				f.waitPhase(id, "dismissed")
			case "changed-file":
				file, e := f.server.Lib.OpenFolderMaterial(t.Context(), canvas, "paper.pdf")
				if e != nil {
					t.Fatal(e)
				}
				name := file.Name()
				file.Close()
				if e = os.WriteFile(name, []byte("replacement"), 0600); e != nil {
					t.Fatal(e)
				}
				f.call("POST", consent, f.server.Token, map[string]string{"challenge": upload}, 412)
				f.waitPhase(id, "expired")
			case "changed-provider", "changed-credential":
				if scenario == "changed-provider" {
					p.mode.Store("precise")
				} else {
					p.credential.Add(1)
				}
				f.call("POST", consent, f.server.Token, map[string]string{"challenge": upload}, 412)
				f.waitPhase(id, "expired")
			case "approved":
				f.call("POST", consent, f.server.Token, map[string]string{"challenge": upload}, 200)
				f.waitPhase(id, "accepted")
				if p.bytes.Load() != int64(len(body)) {
					t.Fatal("did not send exactly approved bytes")
				}
				return
			}
			if p.bytes.Load() != 0 {
				t.Fatal("unapproved file bytes transmitted")
			}
		})
	}
}

type fixtureSpeech struct{}

func (fixtureSpeech) Transcribe(_ context.Context, audio string, _ asr.Stage) ([]asr.Utterance, error) {
	b, e := os.ReadFile(audio)
	if e != nil || !bytes.HasPrefix(b, []byte("RIFF")) {
		return nil, errors.New("expected local PCM audio")
	}
	return []asr.Utterance{{StartMs: 0, EndMs: 200, Text: "local speech"}}, nil
}
func TestLocalMaterialASRAndSchedule(t *testing.T) {
	f := newAppFixture(t)
	key := f.grant()["key"].(string)
	canvas, scope := f.createBound(key)
	input := map[string]string{"request_id": "schedule-one", "title": "Review", "due_date": "2026-12-14", "kind": "task", "course_id": "math"}
	req := f.tool(key, "propose_schedule", input, 200).(map[string]any)
	id := req["request_id"].(string)
	f.tool(key, "list_schedule", map[string]string{}, 403)
	if rows := f.tool(scope, "list_schedule", map[string]string{}, 200).([]any); len(rows) != 0 {
		t.Fatal("unconfirmed calendar write")
	}
	f.decide(id, "accept")
	f.decide(id, "accept")
	r := f.tool(scope, "list_schedule", map[string]string{"from": "2026-12-14", "to": "2026-12-14"}, 200).([]any)
	if len(r) != 1 {
		t.Fatal(r)
	}
	if _, e := exec.LookPath("ffmpeg"); e != nil {
		t.Skip("local clip conversion requires ffmpeg")
	}
	f.server.bridge.localSpeech = fixtureSpeech{}
	var pcm bytes.Buffer
	pcm.WriteString("RIFF")
	binary.Write(&pcm, binary.LittleEndian, uint32(32036))
	pcm.WriteString("WAVEfmt ")
	for _, v := range []any{uint32(16), uint16(1), uint16(1), uint32(16000), uint32(32000), uint16(2), uint16(16)} {
		binary.Write(&pcm, binary.LittleEndian, v)
	}
	pcm.WriteString("data")
	binary.Write(&pcm, binary.LittleEndian, uint32(32000))
	pcm.Write(make([]byte, 32000))
	if _, e := f.server.Lib.UploadFolderMaterial(t.Context(), canvas, "class.wav", &pcm); e != nil {
		t.Fatal(e)
	}
	for _, action := range []string{"asr_clip", "asr_full"} {
		q := map[string]any{"canvas_id": canvas, "path": "class.wav", "action": action}
		if action == "asr_clip" {
			q["range_ms"] = []int{100, 500}
		}
		req := f.tool(scope, "request_material_prepare", q, 200).(map[string]any)
		id := req["request_id"].(string)
		f.decide(id, "accept")
		f.waitPhase(id, "accepted")
		st := f.tool(key, "get_action_status", map[string]string{"request_id": id}, 200).(map[string]any)
		out := st["receipt"].(map[string]any)["path"]
		part := f.tool(scope, "read_material_passage", map[string]any{"path": out}, 200).(map[string]any)
		if !strings.Contains(part["text"].(string), "local speech") || action == "asr_clip" && !strings.Contains(part["text"].(string), "00:00:00,100") {
			t.Fatal(part)
		}
		f.decide(req["receipt_id"].(string), "undo")
		if file, e := f.server.Lib.OpenFolderMaterial(t.Context(), canvas, out.(string)); e == nil {
			file.Close()
			t.Fatal("transcript was not archived")
		}
	}
}
func TestExternalStudyWorkflowFromClosedCanvas(t *testing.T) {
	pdftest.RequirePagedRenderer(t)
	f := newAppFixture(t)
	ctx := t.Context()
	key := f.grant()["key"].(string)
	if rows := f.tool(key, "list_courses", map[string]string{"query": "math"}, 200).([]any); len(rows) != 1 {
		t.Fatal(rows)
	}
	canvas, scope := f.createBound(key)
	dir, e := filepath.EvalSymlinks(t.TempDir())
	if e != nil {
		t.Fatal(e)
	}
	md := filepath.Join(dir, "reference.md")
	if e = os.WriteFile(md, []byte("Study\n\nExact source passage."), 0600); e != nil {
		t.Fatal(e)
	}
	pdf := filepath.Join(dir, "reading.pdf")
	pdftest.WriteTwoPagePDF(t, pdf)
	const subdir = "课次/讲义"
	r := f.tool(scope, "import_materials", map[string]any{"target_subdir": subdir, "paths": []string{md, pdf}}, 200).(map[string]any)
	if r["state"] != "pending" {
		t.Fatal("missing ask-mode review", r)
	}
	f.decide(r["request_id"].(string), "accept")
	if inbox := f.call("GET", "/api/desk-actions", f.server.Token, nil, 200).([]any); len(inbox) != 0 {
		t.Fatal("unexpected local approval", inbox)
	}
	found := f.tool(scope, "list_folder", map[string]string{"query": "Exact source"}, 200).(map[string]any)
	if len(found["items"].([]any)) != 1 {
		t.Fatal("picker search", found)
	}
	// Search results contain no proof. Obtain one from the exact original range.
	hits := f.tool(scope, "search_library", map[string]any{"query": "Exact source", "canvas_id": canvas, "kinds": []string{"material"}}, 200).([]any)
	if len(hits) != 1 || hits[0].(map[string]any)["path"] != subdir+"/reference.md" || hits[0].(map[string]any)["source_token"] != nil {
		t.Fatal("unverified discovery", hits)
	}
	read := f.tool(scope, "read_material_passage", map[string]any{"path": subdir + "/reference.md", "offset": 7, "limit": 20}, 200).(map[string]any)
	ops := []map[string]any{{"op": "add", "layer": "main", "id": "lesson-note", "title": "Lesson", "text": "# Study\n\n**Evidence**", "x": 0, "y": 0, "sources": []any{read["source_token"]}}, {"op": "add_material_card", "layer": "main", "id": "pdf", "path": subdir + "/reading.pdf", "x": 600, "y": 0}, {"op": "add_lecture_card", "layer": "main", "id": "recording", "lecture_id": "math-1", "x": 1200, "y": 0}}
	task := boundDraft(f, scope, ops, 200)["task"].(string)
	route := "/api/desk/notebook/" + strings.TrimPrefix(canvas, "nb:") + "/drafts/" + task
	manager := jobs.New(f.server.St, f.server.Lib, nil, nil, nil, f.server.Bus)
	calls := 0
	f.server.bridge.download = func(c context.Context, id string, kinds []string) ([]store.Job, error) {
		calls++
		return manager.EnqueueReviewedDownload(c, id, kinds)
	}
	download := f.tool(key, "request_lecture_download", map[string]any{"lecture_ids": []string{"math-1"}}, 200).(map[string]any)
	if calls != 0 {
		t.Fatal("queued before approval")
	}
	f.call("POST", route+"/accepted", f.server.Token, nil, 200)
	f.decide(download["request_id"].(string), "accept")
	f.decide(download["request_id"].(string), "accept")
	items, e := manager.List(ctx)
	if e != nil || calls != 1 || len(items) != 1 || items[0].Kind != "video" {
		t.Fatal(items, e, calls)
	}
	doc, e := f.server.documentFor(ctx, canvas)
	if e != nil || len(doc.Objects) != 3 {
		t.Fatal(doc.Objects, e)
	}
	origin := f.call("GET", route+"/sources/"+doc.Objects[0].Sources[0].ID, f.server.Token, nil, 200).(map[string]any)
	if origin["text"] != "Exact source passage" || origin["anchor"].(map[string]any)["start"] != float64(7) {
		t.Fatal(origin)
	}
	f.call("POST", route+"/undone", f.server.Token, nil, 200)
	after, e := f.server.documentFor(ctx, canvas)
	if e != nil || len(after.Objects) != 0 {
		t.Fatal("batch undo", after.Objects, e)
	}
	cloud := new(recordingCloud)
	cloud.mode.Store("flash")
	f.server.bridge.parser = cloud
	prepare := f.tool(scope, "request_material_prepare", map[string]any{"canvas_id": canvas, "path": subdir + "/reading.pdf", "action": "mineru"}, 200).(map[string]any)
	if prepare["state"] != "pending" || cloud.bytes.Load() != 0 {
		t.Fatal("implicit cloud permission", prepare)
	}
	prep := prepare["request_id"].(string)
	f.decide(prep, "accept")
	if f.waitPhase(prep, "provider") == "" {
		t.Fatal("missing per-file challenge")
	}
	f.decide(prep, "dismiss")
	if cloud.bytes.Load() != 0 {
		t.Fatal("sent bytes after dismissal")
	}
	f.decide(r["request_id"].(string), "undo")
	if rows := f.tool(scope, "list_folder", map[string]string{"query": "Exact source"}, 200).(map[string]any)["items"].([]any); len(rows) != 0 {
		t.Fatal(rows)
	}
	if dst := os.Getenv("COURSIVE_CAPTURE_DESK_E2E"); dst != "" {
		captured, err := json.MarshalIndent(map[string]any{"document": doc, "source": origin, "folder": found}, "", "  ")
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(dst, append(captured, '\n'), 0600); err != nil {
			t.Fatal(err)
		}
	}

}

func TestDeskScheduleReceiptProtectsEditsAndDuplicates(t *testing.T) {
	f := newAppFixture(t)
	key := f.grant()["key"].(string)
	_, scope := f.createBound(key)
	ctx := t.Context()
	add := func(title, nonce, course string) map[string]any {
		req := f.tool(key, "propose_schedule", map[string]string{"request_id": nonce, "title": title, "course_id": course, "due_date": "2026-12-14", "kind": "task"}, 200).(map[string]any)
		return f.decide(req["request_id"].(string), "accept")
	}
	a := add("Review", "original", "math")
	id := a["request_id"].(string)
	receipt := a["receipt"].(map[string]any)
	if a["undo_available"] != true || f.tool(key, "get_action_status", map[string]string{"request_id": id}, 200).(map[string]any)["undo_available"] != true {
		t.Fatal("missing schedule undo")
	}
	dup := add("Review", "same-title", "math")
	if dup["undo_available"] != false {
		t.Fatal("duplicate can be undone")
	}
	f.call("POST", "/api/desk-actions/"+dup["request_id"].(string)+"/undo", f.server.Token, nil, 409)
	add("Private", "other-course", "science")
	rows := f.tool(scope, "list_schedule", map[string]string{}, 200).([]any)
	if len(rows) != 1 || rows[0].(map[string]any)["title"] != "Review" {
		t.Fatal("course isolation")
	}
	row, err := f.server.St.ScheduleItem(ctx, receipt["item_id"].(string))
	if err != nil {
		t.Fatal(err)
	}
	row.Title = "Edited by learner"
	if err = f.server.Lib.SaveScheduleItem(ctx, row, nil); err != nil {
		t.Fatal(err)
	}
	f.call("POST", "/api/desk-actions/"+id+"/undo", f.server.Token, nil, 409)
	if kept, e := f.server.St.ScheduleItem(ctx, row.ID); e != nil || kept.Title != row.Title {
		t.Fatal("edited schedule lost", e)
	}
	b := add("Remove me", "untouched", "math")
	r := b["receipt"].(map[string]any)
	delete(f.server.bridge.actions, b["request_id"].(string))
	for range 2 {
		if f.decide(r["undo_id"].(string), "undo")["undone"] != true {
			t.Fatal("durable undo")
		}
	}
	if _, err = f.server.St.ScheduleItem(ctx, r["item_id"].(string)); !errors.Is(err, sql.ErrNoRows) {
		t.Fatal(err)
	}
}

func TestReviewedDownloadKeepsPausedJob(t *testing.T) {
	f := newAppFixture(t)
	m := jobs.New(f.server.St, f.server.Lib, nil, nil, nil, f.server.Bus)
	f.server.Jobs = m
	ctx := t.Context()
	original := store.Job{ID: "math-1-video", CourseID: "math", LectureID: "math-1", Kind: "video", State: "paused", Title: "Existing"}
	if err := f.server.St.PutJob(ctx, original); err != nil {
		t.Fatal(err)
	}
	key := f.grant()["key"].(string)
	r := f.tool(key, "request_lecture_download", map[string]any{"lecture_ids": []string{"math-1"}, "kinds": []string{"video", "slides"}}, 200).(map[string]any)
	accepted := f.decide(r["request_id"].(string), "accept")
	if len(accepted["receipt"].(map[string]any)["job_ids"].([]any)) != 2 {
		t.Fatal(accepted)
	}
	for kind, want := range map[string]string{"video": "paused", "slides": "queued"} {
		job, err := f.server.St.Job(ctx, "math-1-"+kind)
		if err != nil || job.State != want {
			t.Fatal(job, err)
		}
	}
}

type failingCloud struct {
	err error
}

func (p failingCloud) Status() mineru.Status {
	return mineru.Status{Mode: "precise", MaxBytes: 1 << 20}
}

func (p failingCloud) Parse(ctx context.Context, _, _ string, _ mineru.Progress) (int, string, error) {
	if err := mineru.CheckUploadReview(ctx); err != nil {
		return 0, "precise", err
	}
	return 0, "precise", p.err
}

func TestDirectFolderPDFParseAuthorizesUploadAndSurfacesMinerUErrors(t *testing.T) {
	f := newAppFixture(t)
	p := new(recordingCloud)
	p.mode.Store("flash")
	f.server.bridge.parser = p
	key := f.grant()["key"].(string)
	canvas, _ := f.bindWithTrust(key, "create_canvas", map[string]any{"title": "Direct folder parse", "course_id": "math"}, true)
	if _, e := f.server.Lib.UploadFolderMaterial(t.Context(), canvas, "paper.pdf", strings.NewReader("%PDF-1.7 body")); e != nil {
		t.Fatal(e)
	}
	res := f.call("POST", "/api/canvases/"+canvas+"/folder/parse", f.server.Token, map[string]string{"path": "paper.pdf"}, 200).(map[string]any)
	if res["state"] != "done" || p.bytes.Load() == 0 {
		t.Fatalf("direct folder parse did not succeed: res=%v bytes=%d", res, p.bytes.Load())
	}

	if _, e := f.server.Lib.UploadFolderMaterial(t.Context(), canvas, "quota.pdf", strings.NewReader("%PDF-1.7 quota")); e != nil {
		t.Fatal(e)
	}
	f.server.bridge.parser = failingCloud{err: mineru.Error{Code: "-60018"}}
	errRes := f.call("POST", "/api/canvases/"+canvas+"/folder/parse", f.server.Token, map[string]string{"path": "quota.pdf"}, 429).(map[string]any)
	if !strings.Contains(errRes["error"].(string), "额度") {
		t.Fatalf("expected MinerU quota error, got %v", errRes)
	}
}
