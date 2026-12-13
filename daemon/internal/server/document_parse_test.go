package server

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"image/png"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/agent"
	"github.com/walkerkiller/coursive/daemon/internal/events"
	"github.com/walkerkiller/coursive/daemon/internal/library"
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
	s.DocumentParsers = func(context.Context) ([]pluginfabric.LocalDocumentParser, string) {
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
		}}}, ""
	}
	handler := s.Handler()
	base := "/api/canvases/nb%3A" + book.ID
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
	origin := library.PDFOrigin{ObjectID: card.ID, Source: card.Source, First: 1, Last: 2}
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
			f, e := lib.StudySource(library.WithNotebook(ctx, book.ID), book.ID, card.Source)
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
