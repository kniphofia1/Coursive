package library

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestCanvasBundleRoundTripsALectureCanvasAsANotebook(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	lec, err := l.Store.Lecture(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	assets := boardDir(t, l, lectureBoard(t, l, lec.ID)) + "/study-assets/b1/"
	if err = os.MkdirAll(filepath.Join(l.Root, assets), 0o700); err != nil {
		t.Fatal(err)
	}
	for name, body := range map[string]string{"figure.png": "picture", "clip.mp4": "recording"} {
		if err = os.WriteFile(filepath.Join(l.Root, assets, name), []byte(body), 0o600); err != nil {
			t.Fatal(err)
		}
	}
	if err = l.Store.PutNote(ctx, store.Note{ID: "n1", CourseID: "os", LectureID: "one", Title: "笔记", Body: "页表笔记正文"}); err != nil {
		t.Fatal(err)
	}
	d, err := l.StudyCanvas(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	card := func(id, typ string) canvas.StudyObject {
		return canvas.StudyObject{ID: id, Type: typ, Layer: "main", Title: id, X: 1, Y: 1, W: 200, H: 100}
	}
	image, video, note, linked, chat := card("figure", "image"), card("clip", "video"), card("summary", "note"), card("linked", "text"), card("chat", "conversation")
	image.Path, video.Path, note.Text = assets+"figure.png", assets+"clip.mp4", "要点"
	linked.Generation, linked.DocumentID = "linked-note", "n1"
	chat.ConversationID = "c1"
	widget := card("demo", "widget")
	widget.Text, widget.Format, widget.Responses = "<button>offline</button>", "html", map[string]string{"widget_state": `{"n":2}`}
	d.Objects = append(d.Objects, image, video, note, linked, chat, widget)
	d.Strokes = []canvas.StudyStroke{{ID: "ink", Layer: "main", Anchor: "figure", Tool: "pen", Color: 0xff333333, Width: 2, Points: [][3]float64{{3, 4, .5}}}}
	if _, err = l.SaveStudyCanvas(ctx, "one", d); err != nil {
		t.Fatal(err)
	}
	if _, err = l.StudyConversation(ctx, "one", "c1", &canvas.StudyConversation{ID: "c1", Version: 2, ContextScope: "course", Turns: []canvas.StudyTurn{}}); err != nil {
		t.Fatal(err)
	}
	if _, err = l.PatchCanvas(ctx, lectureBoard(t, l, "one"), canvas.CanvasPatch{Title: ptr("期中复习")}); err != nil {
		t.Fatal(err)
	}

	var stale bytes.Buffer
	if _, err := l.ExportCanvasBundleAt(ctx, lectureBoard(t, l, "one"), false, &stale, 99999, ""); !errors.Is(err, canvas.ErrStudyConflict) || stale.Len() != 0 {
		t.Fatalf("stale export emitted %d bytes, err %v", stale.Len(), err)
	}
	for _, media := range []bool{false, true} {
		var buf bytes.Buffer
		title, err := l.ExportCanvasBundle(ctx, lectureBoard(t, l, "one"), media, &buf)
		if err != nil || title != "期中复习" {
			t.Fatal(title, err)
		}
		archive, err := zip.NewReader(bytes.NewReader(buf.Bytes()), int64(buf.Len()))
		if err != nil {
			t.Fatal(err)
		}
		for _, f := range archive.File {
			if strings.Contains(f.Name, "courses/") || !media && strings.HasSuffix(f.Name, ".mp4") {
				t.Fatal("library path or skipped media in package:", f.Name)
			}
		}
		other, _ := reviewFixture(t)
		got, err := other.ImportCanvasBundle(ctx, bytes.NewReader(buf.Bytes()), int64(buf.Len()))
		if err != nil || got.Kind != "notebook" || got.Title != "期中复习" {
			t.Fatal(got, err)
		}
		raw := got.ID
		doc, err := other.NotebookCanvas(ctx, raw, nil)
		if err != nil {
			t.Fatal(err)
		}
		byID := map[string]canvas.StudyObject{}
		for _, o := range doc.Objects {
			byID[o.ID] = o
		}
		if b, err := os.ReadFile(other.Abs(other.Native.Snapshot().Personal().Dir() + "/" + byID["figure"].Path)); err != nil || string(b) != "picture" || !strings.HasPrefix(byID["figure"].Path, "materials/") {
			t.Fatal(byID["figure"], err)
		}
		if media {
			if b, err := os.ReadFile(other.Abs(other.Native.Snapshot().Personal().Dir() + "/" + byID["clip"].Path)); err != nil || string(b) != "recording" || byID["clip"].Type != "video" {
				t.Fatal(byID["clip"], err)
			}
		} else if c := byID["clip"]; c.Type != "video" || c.MediaRef == nil || c.MediaRef.Kind != "local" || !c.MediaRef.Valid() || c.Path != "" {
			t.Fatal(c)
		}
		if c := byID["lecture"]; c.Type != "video" || c.MediaRef == nil || !c.MediaRef.Valid() {
			t.Fatal("lecture without a recording file", c)
		}
		if c := byID["demo"]; c.Type != "widget" || c.Text != widget.Text || c.Format != "html" || c.Responses["widget_state"] != widget.Responses["widget_state"] {
			t.Fatal("private demo was altered", c)
		}
		if c := byID["summary"]; c.Type != "text" || c.Text != "要点" {
			t.Fatal(c)
		}
		if c := byID["linked"]; c.Type != "text" || c.Text != "页表笔记正文" || c.DocumentID != "" || c.Generation != "" {
			t.Fatal(c)
		}
		if len(doc.Strokes) != 1 || doc.Strokes[0].Anchor != "figure" {
			t.Fatal(doc.Strokes)
		}
		conv, err := other.StudyConversation(canvas.StandaloneContext(ctx, raw), raw, "c1", nil)
		if err != nil || conv.ID != "c1" || conv.ContextScope != "selected" {
			t.Fatal(conv, err)
		}
	}
}

func TestCanvasBundleRejectsTamperedPackagesWithoutTrace(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	nb, err := l.CreateCanvas(ctx, "Pack", nil)
	if err != nil {
		t.Fatal(err)
	}
	var buf bytes.Buffer
	if _, err = l.ExportCanvasBundle(ctx, nb.ID, false, &buf); err != nil {
		t.Fatal(err)
	}
	// Edit a ZIP member after decompression so the archive stays readable
	// and the package checks, rather than the ZIP CRC, detect the change.
	repack := func(mode string, tamper bool) []byte {
		t.Helper()
		archive, err := zip.NewReader(bytes.NewReader(buf.Bytes()), int64(buf.Len()))
		if err != nil {
			t.Fatal(err)
		}
		var rewritten bytes.Buffer
		zw := zip.NewWriter(&rewritten)
		for _, member := range archive.File {
			r, err := member.Open()
			if err != nil {
				t.Fatal(err)
			}
			body, err := io.ReadAll(r)
			r.Close()
			if err != nil {
				t.Fatal(err)
			}
			switch member.Name {
			case "manifest.json":
				var m map[string]any
				if err := json.Unmarshal(body, &m); err != nil {
					t.Fatal(err)
				}
				if mode == "" {
					delete(m, "mode")
				} else {
					m["mode"] = mode
				}
				body, err = json.Marshal(m)
				if err != nil {
					t.Fatal(err)
				}
			case "document.json":
				if tamper {
					body = append(body, ' ')
				}
			}
			w, err := zw.Create(member.Name)
			if err != nil {
				t.Fatal(err)
			}
			if _, err = w.Write(body); err != nil {
				t.Fatal(err)
			}
		}
		if err := zw.Close(); err != nil {
			t.Fatal(err)
		}
		return rewritten.Bytes()
	}
	for _, pkg := range [][]byte{repack("private", true), repack("unknown", false), []byte("not a zip")} {
		if _, err = l.ImportCanvasBundle(ctx, bytes.NewReader(pkg), int64(len(pkg))); !errors.Is(err, canvas.ErrStudyInvalid) {
			t.Fatal(err)
		}
	}
	entries, err := os.ReadDir(l.Abs(l.Native.Snapshot().Personal().Dir() + "/canvases"))
	if err != nil || len(entries) != 1 {
		t.Fatal("staging or partial notebook left behind", entries, err)
	}
	legacy := repack("", false)
	summary, err := l.ImportCanvasBundle(ctx, bytes.NewReader(legacy), int64(len(legacy)))
	if err != nil || summary.BundleMode != "" || summary.Title != "Pack" {
		t.Fatal("legacy package scope must remain unspecified", summary, err)
	}
}

func ptr[T any](v T) *T { return &v }

func TestCanvasBundleOmitsPrivateChatFiles(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	const secret = "private-only-file-content"
	ref, err := l.Attach(ctx, t.TempDir(), lectureBoard(t, l, "one"), "sensitive.pdf", strings.NewReader(secret))
	if err != nil {
		t.Fatal(err)
	}
	c := canvas.StudyConversation{Version: 2, ID: "chat", Turns: []canvas.StudyTurn{{ID: "q", State: "done", RefFiles: []canvas.AttachmentRef{ref}}}}
	if _, err = l.StudyConversation(ctx, "one", "chat", &c); err != nil {
		t.Fatal(err)
	}
	if err = l.DeleteCanvasAttachment(ctx, lectureBoard(t, l, "one"), ref.Hash); !errors.Is(err, canvas.ErrStudyConflict) {
		t.Fatal("active reference", err)
	}
	for _, withMedia := range []bool{false, true} {
		var buf bytes.Buffer
		if _, err = l.ExportCanvasBundle(ctx, lectureBoard(t, l, "one"), withMedia, &buf); err != nil {
			t.Fatal(err)
		}
		z, err := zip.NewReader(bytes.NewReader(buf.Bytes()), int64(buf.Len()))
		if err != nil {
			t.Fatal(err)
		}
		for _, entry := range z.File {
			f, e := entry.Open()
			if e != nil {
				t.Fatal(e)
			}
			data, e := io.ReadAll(f)
			f.Close()
			if e != nil {
				t.Fatal(e)
			}
			for _, match := range []string{"chat-attachments", secret, ref.Name, ref.Hash} {
				if strings.Contains(entry.Name, match) || bytes.Contains(data, []byte(match)) {
					t.Fatal("private attachment in", entry.Name)
				}
			}
		}
	}
	c.Inactive = c.Turns
	c.Turns = []canvas.StudyTurn{}
	if _, err = l.StudyConversation(ctx, "one", "chat", &c); err != nil {
		t.Fatal(err)
	}
	if err = l.DeleteCanvasAttachment(ctx, lectureBoard(t, l, "one"), ref.Hash); !errors.Is(err, canvas.ErrStudyConflict) {
		t.Fatal("inactive reference", err)
	}
	c.Inactive = nil
	if _, err = l.StudyConversation(ctx, "one", "chat", &c); err != nil {
		t.Fatal(err)
	}
	if err = l.DeleteCanvasAttachment(ctx, lectureBoard(t, l, "one"), ref.Hash); err != nil {
		t.Fatal(err)
	}
}
