package server

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"image/png"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"

	"github.com/walkerkiller/coursive/daemon/internal/agent"
	"github.com/walkerkiller/coursive/daemon/internal/events"
	"github.com/walkerkiller/coursive/daemon/internal/library"
	"github.com/walkerkiller/coursive/daemon/internal/mineru"
	"github.com/walkerkiller/coursive/daemon/internal/pdftest"
	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestCloudPageNeverUploadsOnDeclineOrChangedSettings(t *testing.T) {
	for _, change := range []bool{false, true} {
		p := &recordingCloud{}
		p.mode.Store("flash")
		job := &studyMediaTask{}
		ctx, cancel := context.WithTimeout(t.Context(), 3*time.Second)
		done := make(chan error, 1)
		go func() {
			_, e := parseCloudPage(ctx, job, p, p.Status(), 1, []byte("page"), func(string, float64) {})
			done <- e
		}()
		for ctx.Err() == nil {
			studyMediaTasks.Lock()
			review := job.review
			studyMediaTasks.Unlock()
			if review != nil {
				if review.Bytes != 4 || strings.Contains(review.Destination, "?") || p.bytes.Load() != 0 {
					t.Fatal("unapproved upload or leaked query")
				}
				if change {
					p.credential.Add(1)
					close(job.permit)
				} else {
					cancel()
				}
				break
			}
			time.Sleep(time.Millisecond)
		}
		if e := <-done; e == nil || p.bytes.Load() != 0 {
			t.Fatal("upload after decline or change", e)
		}
		cancel()
	}
}

func TestParseNotebookPagesAndReviewFallback(t *testing.T) {
	pdftest.RequirePagedRenderer(t)
	root := t.TempDir()
	st, e := store.Open(filepath.Join(root, "library.db"))
	if e != nil {
		t.Fatal(e)
	}
	defer st.Close()
	lib, e := library.Open(root, st)
	if e != nil {
		t.Fatal(e)
	}
	ctx, cancel := context.WithCancel(t.Context())
	book, e := lib.CreateNotebook(ctx, "Example", "")
	if e != nil {
		t.Fatal(e)
	}
	file := filepath.Join(root, "fixture.pdf")
	pdftest.WriteTwoPagePDF(t, file)
	b, e := os.ReadFile(file)
	if e != nil {
		t.Fatal(e)
	}
	imported, e := lib.ImportNotebookAsset(ctx, book.ID, "fixture.pdf", bytes.NewReader(b), true)
	if e != nil {
		t.Fatal(e)
	}
	d, e := lib.NotebookCanvas(ctx, book.ID, nil)
	if e != nil {
		t.Fatal(e)
	}
	d.Objects = imported.Objects
	if _, e = lib.NotebookCanvas(ctx, book.ID, &d); e != nil {
		t.Fatal(e)
	}
	s := &Server{Ctx: ctx, Token: "fixture", Lib: lib, St: st, Bus: events.New(), Agent: &agent.Supervisor{}}
	defer s.WaitStudyMedia()
	defer cancel()
	cloud := &recordingCloud{}
	cloud.mode.Store("flash")
	s.bridge.parser = cloud
	var count atomic.Int32
	s.DocumentParsers = func(context.Context) []pluginfabric.LocalDocumentParser {
		p := pluginfabric.MinerUProvider(pluginfabric.Availability{State: pluginfabric.StateReady})
		p.ID, p.Service.Owner, p.Service.Boundary, p.Service.Permissions = "local/ocr", "local", pluginfabric.BoundaryLocal, []string{"library.read"}
		return []pluginfabric.LocalDocumentParser{{Provider: p, Parse: func(_ context.Context, page int, data []byte) (string, error) {
			if _, err := png.DecodeConfig(bytes.NewReader(data)); err != nil {
				return "", err
			}
			count.Add(1)
			if page == 2 {
				return "", errors.New("local model unavailable")
			}
			return "first page", nil
		}}}
	}
	handler := s.Handler()
	base := "/api/canvases/" + url.PathEscape(book.ID)
	call := func(method, path string, body any, code int) map[string]any {
		t.Helper()
		buf, _ := json.Marshal(body)
		r := httptest.NewRequest(method, path, bytes.NewReader(buf))
		r.Host = "127.0.0.1:1234"
		r.RemoteAddr = "127.0.0.1:2345"
		r.Header.Set("Authorization", "Bearer fixture")
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		if w.Code != code {
			t.Fatal(path, w.Code, w.Body.String())
		}
		var out map[string]any
		if e := json.Unmarshal(w.Body.Bytes(), &out); e != nil {
			t.Fatal(e)
		}
		return out
	}
	card := d.Objects[0]
	origin := canvas.PDFOrigin{ObjectID: card.ID, Source: card.Source, First: 1, Last: 2}
	start := call("POST", base+"/document-parse", origin, 200)
	id := start["id"].(string)
	route := base + "/document-parse/" + id
	reviews := 0
	deadline := time.Now().Add(30 * time.Second)
	for time.Now().Before(deadline) {
		status := call("GET", base+"/media/"+id, nil, 200)
		if v, ok := status["review"].(map[string]any); ok {
			if strings.Contains(fmt.Sprint(v), "?") || v["page"] != float64(2) || cloud.bytes.Load() != 0 {
				t.Fatal(v)
			}
			body := map[string]any{"challenge": v["challenge"]}
			call("POST", route+"-wrong", body, 409)
			call("POST", route, body, 200)
			call("POST", route, body, 409)
			reviews++
		}
		if status["state"] == "done" {
			pages := status["result"].(map[string]any)["pages"].([]any)
			if len(pages) != 2 || pages[0].(map[string]any)["markdown"] != "first page" || pages[1].(map[string]any)["markdown"] != "verified preparation" || count.Load() != 2 || reviews != 2 || cloud.bytes.Load() == 0 {
				t.Fatal(status)
			}
			f, e := lib.StudySource(canvas.StandaloneContext(ctx, book.ID), book.ID, card.Source)
			if e != nil {
				t.Fatal(e)
			}
			defer f.Close()
			var original bytes.Buffer
			if _, e = original.ReadFrom(f); e != nil || !bytes.Equal(b, original.Bytes()) {
				t.Fatal("changed original")
			}
			return
		}
		if status["state"] != "running" {
			t.Fatal(status)
		}
		time.Sleep(10 * time.Millisecond)
	}
	t.Fatal("task timed out")
}

func TestDocumentRangeBeforeUpload(t *testing.T) {
	for _, mode := range []string{"precise", "flash"} {
		limit := mineru.MaxPages
		if mode == "flash" {
			limit = mineru.FlashMaxPages
		}
		for _, tc := range []struct {
			first, last int
			want        error
		}{
			{501, 500 + limit, nil}, {501, 501 + limit, canvas.ErrStudyLimit}, {0, 1, canvas.ErrStudyInvalid}, {4, 3, canvas.ErrStudyInvalid}, {5001, 5001, canvas.ErrStudyInvalid},
		} {
			a := canvas.PDFOrigin{ObjectID: "pdf", Source: "book/source.pdf", First: tc.first, Last: tc.last}
			if err := a.CheckParseRange(mode); !errors.Is(err, tc.want) {
				t.Fatalf("%s %v: %v", mode, a, err)
			}
			if tc.want == nil {
				continue
			}
			cloud := &recordingCloud{}
			cloud.mode.Store(mode)
			s := &Server{}
			s.bridge.parser = cloud
			data, _ := json.Marshal(a)
			if _, err := s.startDocumentParse(httptest.NewRecorder(), httptest.NewRequest("POST", "/", bytes.NewReader(data))); err == nil {
				t.Fatal("invalid range started a job")
			}
			job := &studyMediaTask{}
			if _, err := s.parseDocument(t.Context(), job, a); !errors.Is(err, tc.want) || job.review != nil || cloud.bytes.Load() != 0 {
				t.Fatal("invalid range reached upload", err)
			}
		}
	}
}

type cleanupParser struct {
	recordingCloud
	dir     string
	outcome string
	cancel  context.CancelFunc
}

func (p *cleanupParser) Parse(ctx context.Context, file, out string, progress mineru.Progress) (int, string, error) {
	p.dir = filepath.Dir(file)
	switch p.outcome {
	case "failure":
		return 0, "", errors.New("provider failed")
	case "cancel":
		p.cancel()
	}
	return p.recordingCloud.Parse(ctx, file, out, progress)
}

func TestCloudSnapshotCleanup(t *testing.T) {
	for _, outcome := range []string{"success", "failure", "cancel"} {
		t.Run(outcome, func(t *testing.T) {
			ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
			defer cancel()
			p := &cleanupParser{outcome: outcome, cancel: cancel}
			p.mode.Store("flash")
			job := &studyMediaTask{}
			if outcome == "success" {
				go func() {
					for ctx.Err() == nil {
						studyMediaTasks.Lock()
						permit := job.permit
						studyMediaTasks.Unlock()
						if permit != nil {
							close(permit)
							return
						}
						time.Sleep(time.Millisecond)
					}
				}()
			}
			md, err := parseCloudPage(ctx, job, p, p.Status(), 1, []byte("page"), func(string, float64) {})
			if (err == nil) != (outcome == "success") || (err == nil && md != "verified preparation") {
				t.Fatal(md, err)
			}
			if outcome == "cancel" && !errors.Is(ctx.Err(), context.Canceled) {
				t.Fatal("did not cancel")
			}
			if p.dir == "" {
				t.Fatal("no snapshot")
			}
			if _, err := os.Stat(p.dir); !errors.Is(err, os.ErrNotExist) {
				t.Fatal("snapshot leaked", err)
			}
		})
	}
}

func TestApproveAllPagesReusesPinnedHostAndPausesOnHostChange(t *testing.T) {
	ctx, cancel := context.WithTimeout(t.Context(), 5*time.Second)
	defer cancel()
	s := &Server{Ctx: ctx, Token: "fixture"}
	job := &studyMediaTask{owner: s, lecture: "c1", id: "m1", state: "running", document: true}
	studyMediaTasks.Lock()
	studyMediaTasks.jobs["m1"] = job
	studyMediaTasks.Unlock()
	defer func() {
		studyMediaTasks.Lock()
		delete(studyMediaTasks.jobs, "m1")
		studyMediaTasks.Unlock()
	}()

	// Step 1: initial ticket request pauses, and approving with all_pages=true sets job.approveAll.
	firstDone := make(chan error, 1)
	go func() {
		firstDone <- job.approve(ctx, "precise", mineru.UploadRequestEndpoint("precise"), 1, 0)
	}()
	var challenge string
	for ctx.Err() == nil {
		studyMediaTasks.Lock()
		if job.review != nil {
			challenge = job.review.Challenge
		}
		studyMediaTasks.Unlock()
		if challenge != "" {
			break
		}
		time.Sleep(time.Millisecond)
	}
	req := httptest.NewRequest("POST", "/api/canvases/c1/document-parse/m1", strings.NewReader(fmt.Sprintf(`{"challenge":%q,"all_pages":true}`, challenge)))
	req.SetPathValue("id", "c1")
	req.SetPathValue("media", "m1")
	if _, err := s.approveDocumentParse(httptest.NewRecorder(), req); err != nil {
		t.Fatalf("approveDocumentParse: %v", err)
	}
	if err := <-firstDone; err != nil {
		t.Fatalf("initial approve: %v", err)
	}

	// Step 2: first upload pins the HTTPS storage host and proceeds without pausing;
	// subsequent pages on the same host also proceed immediately.
	if err := job.approve(ctx, "precise", "https://oss-a.example.test/p1?sig=1", 1, 1024); err != nil {
		t.Fatalf("first pinned upload paused or failed: %v", err)
	}
	if err := job.approve(ctx, "precise", "https://oss-a.example.test/p2?sig=2", 2, 2048); err != nil {
		t.Fatalf("second upload on same host paused or failed: %v", err)
	}

	// Step 3: a different storage host mid-job MUST pause for explicit confirmation again.
	hostChangeDone := make(chan error, 1)
	go func() {
		hostChangeDone <- job.approve(ctx, "precise", "https://oss-b.example.test/p3?sig=3", 3, 512)
	}()
	var secondChallenge string
	for ctx.Err() == nil {
		studyMediaTasks.Lock()
		if job.review != nil {
			secondChallenge = job.review.Challenge
		}
		studyMediaTasks.Unlock()
		if secondChallenge != "" {
			break
		}
		time.Sleep(time.Millisecond)
	}
	if secondChallenge == "" {
		t.Fatal("different storage host did not pause for review")
	}
	cancel()
	if err := <-hostChangeDone; !errors.Is(err, context.Canceled) {
		t.Fatalf("expected cancellation after host change pause, got %v", err)
	}
}
