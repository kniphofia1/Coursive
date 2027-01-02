package library

import (
	"bytes"
	"errors"
	"image"
	"image/png"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
)

func TestWholeRecordingRetryKeepsOneOriginal(t *testing.T) {
	l, _ := reviewFixture(t)
	body := bytes.Repeat([]byte("class recording"), 2048)
	entries := make([]canvas.StudyImport, 2)
	errs := make([]error, 2)
	var wg sync.WaitGroup
	for i := range entries {
		wg.Add(1)
		go func(i int) {
			defer wg.Done()
			entries[i], errs[i] = l.ImportStudyModule(t.Context(), "one", "课.mp4", bytes.NewReader(body))
		}(i)
	}
	wg.Wait()
	for _, err := range errs {
		if err != nil {
			t.Fatal(err)
		}
	}
	a, b := entries[0].Objects[0], entries[1].Objects[0]
	if a.ID == b.ID || a.Source != b.Source || a.DocumentID != b.DocumentID || a.Type != "video" {
		t.Fatal(a, b)
	}
	s, _ := l.Native.Snapshot().Course("os")
	p := l.Abs(s.Dir() + "/" + a.Source)
	whole, err := os.ReadFile(p)
	if err != nil || !bytes.Equal(whole, body) {
		t.Fatal("recording changed", err)
	}
	body[0] ^= 1
	if err = os.WriteFile(p, body, 0600); err != nil {
		t.Fatal(err)
	}
	body[0] ^= 1
	if _, err = l.ImportStudyModule(t.Context(), "one", "课.mp4", bytes.NewReader(body)); !errors.Is(err, canvas.ErrStudyConflict) {
		t.Fatal("modified original reused", err)
	}
}

func TestNotebookOfficeAndTranscriptKeepOriginal(t *testing.T) {
	l, _ := reviewFixture(t)
	n, err := l.CreateNotebook(t.Context(), "review", "")
	if err != nil {
		t.Fatal(err)
	}
	d, err := l.NotebookCanvas(t.Context(), n.ID, nil)
	if err != nil {
		t.Fatal(err)
	}
	expected := map[string]string{
		"sample.doc":   "PCB 保存进程上下文",
		"sample.docx":  "PCB 保存进程上下文",
		"captions.srt": "原转写",
		"captions.vtt": "原转写",
	}
	var ids []string
	for name, want := range expected {
		input := []byte(want)
		isOffice := strings.HasPrefix(name, "sample")
		if isOffice {
			input, err = os.ReadFile(filepath.Join("testdata", "study-office", name))
			if err != nil {
				t.Fatal(name, err)
			}
		}
		out, err := l.ImportStudyModule(canvas.StandaloneContext(t.Context(), n.ID), n.ID, name, bytes.NewReader(input))
		if err != nil {
			t.Fatal(name, err)
		}
		o := out.Objects[0]
		if isOffice {
			data, err := os.ReadFile(l.Abs(l.Native.Snapshot().Personal().Dir() + "/" + o.Source))
			if err != nil || !bytes.Equal(data, input) {
				t.Fatal(name, "original was not preserved", err)
			}
			if o.Type != "pdfdoc" || o.Generation != "" || o.Page != 1 || o.PageCount < 1 || o.PageAspect <= 0 || len(o.TextBoxes) == 0 {
				t.Fatalf("%s: expected a selectable Word page, got %+v", name, o)
			}
		}
		if !strings.Contains(o.Text, want) {
			t.Fatalf("%s missing %q in %q", name, want, o.Text)
		}
		if name == "sample.doc" {
			// A previously imported card can still resolve its original.
			o.Text = ""
		}
		d.Objects = append(d.Objects, o)
		ids = append(ids, o.ID)
	}
	d, err = l.NotebookCanvas(t.Context(), n.ID, &d)
	if err != nil {
		t.Fatal(err)
	}
	ctx := canvas.StandaloneContext(t.Context(), n.ID)
	view, err := l.StudyContext(ctx, n.ID, canvas.StudyContextRequest{Objects: ids, Revision: d.Revision})
	if err != nil || len(view.Sources) != len(expected) {
		t.Fatal(view, err)
	}
	for _, source := range view.Sources {
		if want := expected[source.Label]; want == "" || !strings.Contains(source.Text, want) || source.Availability != "text" {
			t.Fatalf("missing context from %s: %q (%s)", source.Label, source.Text, source.Availability)
		}
	}
	if _, err := l.ImportStudyModule(canvas.StandaloneContext(t.Context(), n.ID), n.ID, "broken.docx", strings.NewReader("invalid document")); !errors.Is(err, canvas.ErrStudyInvalid) {
		t.Fatal("invalid upload was accepted", err)
	}
}

func TestNotebookSlidesBecomePages(t *testing.T) {
	l, _ := reviewFixture(t)
	n, err := l.CreateNotebook(t.Context(), "课件", "")
	if err != nil {
		t.Fatal(err)
	}
	ctx := canvas.StandaloneContext(t.Context(), n.ID)
	for _, name := range []string{"slides.pptx", "slides.ppt"} {
		input, err := os.ReadFile(filepath.Join("testdata", "study-office", name))
		if err != nil {
			t.Fatal(err)
		}
		out, err := l.ImportStudyModule(ctx, n.ID, name, bytes.NewReader(input))
		if err != nil {
			t.Fatal(name, err)
		}
		o := out.Objects[0]
		if o.Type != "pdfdoc" || o.Page != 1 || o.PageCount < 2 || o.PageAspect <= 1 || len(o.TextBoxes) == 0 || !strings.Contains(o.Text, "进程调度：PCB") {
			t.Fatalf("%s: %+v", name, o)
		}
		if kept, err := os.ReadFile(l.Abs(l.Native.Snapshot().Personal().Dir() + "/" + o.Source)); err != nil || !bytes.Equal(kept, input) {
			t.Fatal(name, "original was not preserved", err)
		}
		cache := canvas.StudyPDFCacheDir(boardDir(t, l, n.ID), o.Source)
		before := make(map[string]os.FileInfo)
		suffix := "-" + canvas.StudyHash(string(input))[:12] + ".png"
		for _, file := range []string{"preview.pdf", "page-1" + suffix, "page-2.json", "page-2" + suffix} {
			st, err := os.Stat(l.Abs(cache + "/" + file))
			if err != nil || !st.Mode().IsRegular() || st.Size() == 0 {
				t.Fatalf("%s missing before page turn: %v", file, err)
			}
			before[file] = st
		}
		page, err := l.NotebookPDFPage(t.Context(), n.ID, o.Source, 2)
		if err != nil || !strings.Contains(page.Text, "内存管理：TLB") || page.Width < 1 || len(page.Boxes) == 0 || page.File != cache+"/page-2"+suffix {
			t.Fatal(name, page, err)
		}
		for file, old := range before {
			st, err := os.Stat(l.Abs(cache + "/" + file))
			if err != nil || !os.SameFile(old, st) || !old.ModTime().Equal(st.ModTime()) {
				t.Fatalf("page turn replaced %s: %v", file, err)
			}
		}
		d, err := l.NotebookCanvas(t.Context(), n.ID, nil)
		if err != nil {
			t.Fatal(err)
		}
		d.Objects = append(d.Objects, o)
		if d, err = l.NotebookCanvas(t.Context(), n.ID, &d); err != nil {
			t.Fatal(name, err)
		}
		view, err := l.StudyContext(ctx, n.ID, canvas.StudyContextRequest{Objects: []string{o.ID}, ObjectPages: map[string]int{o.ID: 2}, Revision: d.Revision})
		if err != nil || len(view.Sources) != 1 {
			t.Fatal(name, view, err)
		}
		if s := view.Sources[0]; s.Anchor.Page != 2 || s.Anchor.DocumentID == "" || !strings.Contains(s.Text, "内存管理：TLB") {
			t.Fatalf("%s: a question about slide 2 reads %+v", name, s)
		}
	}
	for _, name := range []string{"broken.pptx", "broken.ppt"} {
		if _, err := l.ImportStudyModule(ctx, n.ID, name, strings.NewReader("invalid document")); !errors.Is(err, canvas.ErrStudyInvalid) {
			t.Fatal(name, "was accepted", err)
		}
	}
}

func TestNotebookPassageConversationUsesOnlyThisBoard(t *testing.T) {
	l, _ := reviewFixture(t)
	n, err := l.CreateNotebook(t.Context(), "自己的画布", "")
	if err != nil {
		t.Fatal(err)
	}
	ctx := canvas.StandaloneContext(t.Context(), n.ID)
	d, err := l.StudyCanvas(ctx, n.ID)
	if err != nil {
		t.Fatal(err)
	}
	b := canvas.StudyObject{ID: "book", Type: "text", Layer: "main", W: 400, H: 200, Text: "abcdef"}
	a := canvas.StudyAnchor{ID: "passage", ObjectID: b.ID, WorkspaceID: n.ID, Kind: "text", Start: 1, End: 3, Quote: "bc"}
	thread := canvas.StudyObject{ID: "thread", Type: "conversation", Layer: "main", W: 320, H: 180, ConversationID: "chat", Sources: []canvas.StudyAnchor{a}}
	d.Objects = append(d.Objects, b, thread)
	d.Version = 8
	d, err = l.NotebookCanvas(ctx, n.ID, &d)
	if err != nil {
		t.Fatal(err)
	}
	req := canvas.StudyContextRequest{Revision: d.Revision, Objects: []string{b.ID}, Selection: canvas.StudySelection{ObjectID: b.ID, Start: 1, End: 3}}
	out, err := l.StudyContext(ctx, n.ID, req)
	if err != nil || len(out.Sources) != 1 || out.Sources[0].Text != "bc" {
		t.Fatal(out, err)
	}
	req.IncludeVideo = true
	if _, err = l.StudyContext(ctx, n.ID, req); !errors.Is(err, canvas.ErrStudyInvalid) {
		t.Fatal("accessed a lecture timeline", err)
	}
	thread.Sources[0].WorkspaceID = "other"
	d.Objects[1] = thread
	if _, err = l.NotebookCanvas(ctx, n.ID, &d); !errors.Is(err, canvas.ErrStudyInvalid) {
		t.Fatal("accepted a foreign source", err)
	}
	chat, err := l.StudyConversation(ctx, n.ID, "chat", nil)
	if err != nil {
		t.Fatal(err)
	}
	chat.Draft = "详细解释"
	if _, err = l.StudyConversation(ctx, n.ID, "chat", &chat); err != nil {
		t.Fatal(err)
	}
	again, err := l.StudyConversation(ctx, n.ID, "chat", nil)
	if err != nil || again.Draft != chat.Draft {
		t.Fatal(again, err)
	}
}

func TestImportReadingFrames(t *testing.T) {
	l, _ := reviewFixture(t)
	for _, test := range []struct {
		name          string
		width, height int
		want          float64
	}{
		{"portrait.png", 10, 20, 936}, {"landscape.png", 20, 10, 336}, {"wide.png", 30, 3, 276}, {"fallback.png", 0, 0, 400},
		{"short.md", 0, 0, 850}, {"long.txt", 0, 0, 850},
	} {
		t.Run(test.name, func(t *testing.T) {
			var data bytes.Buffer
			if test.width > 0 {
				if err := png.Encode(&data, image.NewRGBA(image.Rect(0, 0, test.width, test.height))); err != nil {
					t.Fatal(err)
				}
			} else {
				data.WriteString("fixture")
				if test.name == "long.txt" {
					data.WriteString(strings.Repeat("文", 301))
				}
			}
			result, err := l.ImportStudyModule(t.Context(), "one", test.name, &data)
			if err != nil {
				t.Fatal(err)
			}
			card := result.Objects[0]
			if card.W != 600 || card.H != test.want {
				t.Fatalf("size %v × %v", card.W, card.H)
			}
		})
	}
}
