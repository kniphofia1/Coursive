package server

import (
	"bytes"
	"context"
	"encoding/json"
	"image"
	"image/png"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/datasync"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
)

type attachmentPDF struct{}

func (attachmentPDF) Render(_ context.Context, source, dir string, page int) error {
	data, err := os.ReadFile(source)
	if err != nil || !bytes.HasPrefix(data, []byte("%PDF")) {
		return io.ErrUnexpectedEOF
	}
	var b bytes.Buffer
	if err = png.Encode(&b, image.NewRGBA(image.Rect(0, 0, 20, 30))); err != nil {
		return err
	}
	if err = os.WriteFile(filepath.Join(dir, "page.png"), b.Bytes(), 0600); err != nil {
		return err
	}
	raw, _ := json.Marshal(board.StudyPDFPage{Width: 20, Height: 30, File: "page.png", Text: "page", Count: 2})
	return os.WriteFile(filepath.Join(dir, "page.json"), raw, 0600)
}

func TestAttachmentExchangePromotionAndDeletion(t *testing.T) {
	exchange := t.TempDir()
	a, b := folderIntegratedServer(t, exchange), folderIntegratedServer(t, exchange)
	a.Lib.PDF = attachmentPDF{}
	b.Lib.PDF = attachmentPDF{}
	ctx := a.Ctx
	root := a.Data.Roots.Data
	const pdf = "%PDF-simulated-two-pages"
	send := func(name, body, canvas string) board.AttachmentRef {
		ref, e := a.Lib.Attach(ctx, root, canvas, name, strings.NewReader(body))
		if e != nil {
			t.Fatal(e)
		}
		return ref
	}
	ref := send("lesson.pdf", pdf, "")
	if copy := send("copy.pdf", pdf, ""); copy.Hash != ref.Hash {
		t.Fatal(copy)
	}
	var img bytes.Buffer
	png.Encode(&img, image.NewRGBA(image.Rect(0, 0, 3, 3)))
	photo := send("image.png", img.String(), "")
	listing, e := a.Lib.CanvasFolder(ctx, a.Lib.PersonalSpace(), "")
	if e != nil || len(listing.Items) > 0 {
		t.Fatal(listing, e)
	}

	raw, _ := json.Marshal([]board.AttachmentRef{ref, photo})
	log := `{"type":"session","id":"example"}
{"type":"custom","customType":"coursive.run","data":{"runId":"r1","files":` + string(raw) + "}}\n"
	session := putAssistantLog(t, a, "example", log)
	if _, e = b.Lib.OpenAttachment(ctx, b.Data.Roots.Data, ref); !os.IsNotExist(e) {
		t.Fatal(e)
	}
	syncIntegrated(t, a)
	syncIntegrated(t, b)
	for _, file := range []board.AttachmentRef{ref, photo} {
		f, e := b.Lib.OpenAttachment(ctx, b.Data.Roots.Data, file)
		if e != nil {
			t.Fatal(file, e)
		}
		if file == ref {
			for page := 1; page <= 2; page++ {
				v, bits, e := b.Lib.AttachmentPage(ctx, f, page)
				if e != nil || v.Count != 2 || len(bits) == 0 {
					t.Fatal(v, e)
				}
			}
		}
		f.Close()
	}
	canvas, e := a.Lib.CreateCanvas(ctx, "Notes", nil)
	if e != nil {
		t.Fatal(e)
	}
	local := send("lesson.pdf", pdf, canvas.ID)
	if local.Source != "canvas" {
		t.Fatal(local)
	}
	var material board.AttachmentRef
	for range 2 {
		material, e = a.Lib.PromoteMaterial(ctx, root, ref, a.Lib.PersonalSpace())
		if e != nil {
			t.Fatal(e)
		}
		placed, e := a.Lib.PromoteCanvas(ctx, root, ref, canvas.ID, false)
		if e != nil || len(placed.Objects) != 1 {
			t.Fatal(placed, e)
		}
	}
	handler := a.Handler()
	request := func(method, path, body string, auth bool, want int) {
		t.Helper()
		req := httptest.NewRequest(method, "/api/attachments/"+path, strings.NewReader(body))
		if auth {
			req.Header.Set("Authorization", "Bearer "+a.Token)
		}
		out := httptest.NewRecorder()
		handler.ServeHTTP(out, req)
		if out.Code != want {
			t.Fatalf("%s %s: got %d, want %d: %s", method, path, out.Code, want, out.Body)
		}
	}
	request("DELETE", ref.Hash, "", false, 401)
	request("DELETE", "..%2Fsession", "", true, 400)
	request("DELETE", ref.Hash, "", true, 409)
	// This is the append-only marker emitted by the SDK detach route.
	marker, _ := json.Marshal(map[string]any{"type": "custom", "customType": "coursive.detach", "data": map[string]string{"runId": "r1", "hash": ref.Hash}})
	putFolderIntegration(t, a.Lib.Root, session, log+string(marker)+"\n")
	request("POST", "draft", `{"target":"example","files":`+string(raw)+"}", true, 200)
	request("DELETE", ref.Hash, "", true, 409)
	request("POST", "draft", `{"target":"example","files":[]}`, true, 200)
	request("DELETE", ref.Hash, "", true, 200)
	request("DELETE", photo.Hash, "", true, 409)
	syncIntegrated(t, a)
	syncIntegrated(t, b)
	for _, s := range []*Server{a, b} {
		if f, err := s.Lib.OpenAttachment(ctx, s.Data.Roots.Data, ref); !os.IsNotExist(err) {
			if f != nil {
				f.Close()
			}
			t.Fatal("peer retained deleted attachment", err)
		}
	}
	for _, r := range []board.AttachmentRef{material, local} {
		f, e := a.Lib.OpenAttachment(ctx, root, r)
		if e != nil {
			t.Fatal(e)
		}
		content, _ := io.ReadAll(f)
		f.Close()
		if string(content) != pdf {
			t.Fatal(r)
		}
	}
	request("DELETE", local.Hash+"?canvas="+url.QueryEscape(canvas.ID), "", true, 200)
	if f, err := a.Lib.OpenAttachment(ctx, root, local); !os.IsNotExist(err) {
		if f != nil {
			f.Close()
		}
		t.Fatal("private copy retained", err)
	}
	_, id, _ := a.Lib.ResolveCanvas(canvas.ID)
	doc, e := a.Lib.NotebookCanvas(ctx, id, nil)
	if e != nil || len(doc.Objects) != 1 {
		t.Fatal(doc, e)
	}
	src, e := os.ReadFile(filepath.Join(a.Lib.Root, a.Lib.Native.Snapshot().Spaces[canvas.SpaceID].Dir(), doc.Objects[0].Source))
	if e != nil || string(src) != pdf {
		t.Fatal(doc.Objects, e)
	}
	listing, e = a.Lib.CanvasFolder(ctx, a.Lib.PersonalSpace(), "")
	if e != nil || len(listing.Items) != 1 {
		t.Fatal(listing, e)
	}
}

func TestAttachmentUploadRejectsDeclaredOversizeBeforeReading(t *testing.T) {
	s := folderIntegratedServer(t, t.TempDir())
	body := strings.NewReader("unread")
	req := httptest.NewRequest(http.MethodPost, "/api/attachments?name=file.pdf", body)
	req.ContentLength = board.StudyAssetLimit + 1
	req.Header.Set("Authorization", "Bearer "+s.Token)
	res := httptest.NewRecorder()
	s.Handler().ServeHTTP(res, req)
	if res.Code != 413 || body.Len() != 6 || !strings.Contains(res.Body.String(), "300 MiB") {
		t.Fatal(res.Code, res.Body, body.Len())
	}
}

func TestAttachmentDraftReleaseAndPeerCollection(t *testing.T) {
	exchange := t.TempDir()
	a, b := folderIntegratedServer(t, exchange), folderIntegratedServer(t, exchange)
	handler := a.Handler()
	post := func(path, body string) []byte {
		t.Helper()
		r := httptest.NewRequest(http.MethodPost, "/api/attachments"+path, strings.NewReader(body))
		r.Header.Set("Authorization", "Bearer "+a.Token)
		w := httptest.NewRecorder()
		handler.ServeHTTP(w, r)
		if w.Code != 200 {
			t.Fatal(w.Code, w.Body)
		}
		return w.Body.Bytes()
	}
	raw := post("?name=draft.txt", "temporary")
	var ref board.AttachmentRef
	if err := json.Unmarshal(raw, &ref); err != nil {
		t.Fatal(err)
	}
	post("/draft", `{"target":"course","files":[`+string(raw)+`]}`)
	syncIntegrated(t, a)
	syncIntegrated(t, b)
	post("/draft", `{"target":"course","files":[]}`)
	// Replay a restart after a week. Backdate both the last write and the
	// first unreferenced observation. Only a clean sync may run the collector.
	path := filepath.Join(a.Data.Roots.Data, "agent/attachments/blobs", ref.Hash[:2], ref.Hash)
	old := time.Now().Add(-8 * 24 * time.Hour)
	if err := os.Chtimes(path, old, old); err != nil {
		t.Fatal(err)
	}
	times, _ := json.Marshal(map[string]int64{ref.Hash: old.Unix()})
	putFolderIntegration(t, a.Data.Roots.Data, "agent/attachments/.orphans.json", string(times))
	a.Data = &datasync.Service{Roots: a.Data.Roots, ApplyFiles: a.Lib.ApplySyncFiles, LearningState: a.LearningState, MergeLearningState: a.MergeLearningState, Changed: a.DataArrived}
	syncIntegrated(t, a)
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("not collected after grace", err)
	}
	syncIntegrated(t, a)
	syncIntegrated(t, b)
	if f, err := b.Lib.OpenAttachment(b.Ctx, b.Data.Roots.Data, ref); !os.IsNotExist(err) {
		if f != nil {
			f.Close()
		}
		t.Fatal("peer kept collected attachment", err)
	}
}
