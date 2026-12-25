package library

import (
	"context"
	"encoding/json"
	"errors"
	"math"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/pdftest"
)

func TestStudyPopplerRealPDF(t *testing.T) {
	pdftest.RequirePoppler(t)
	dir := t.TempDir()
	source := filepath.Join(dir, "source.pdf")
	pdftest.WriteTwoPagePDF(t, source)
	ctx, cancel := context.WithTimeout(t.Context(), 30*time.Second)
	defer cancel()
	if err := canvas.RenderStudyPoppler(ctx, source, dir); err != nil {
		t.Fatal(err)
	}
	b, err := os.ReadFile(filepath.Join(dir, "pages.json"))
	if err != nil {
		t.Fatal(err)
	}
	var pages []canvas.RasterPage
	if err = json.Unmarshal(b, &pages); err != nil || len(pages) != 2 {
		t.Fatalf("invalid real pages: %v", err)
	}
	for i, text := range []string{"Canvas PDF first page", "Second page learning material"} {
		p := pages[i]
		if !strings.Contains(p.Text, text) || p.Width > 1400 || p.Height > 1400 || p.Width*p.Height < 1 {
			t.Fatalf("page %d content or bounds", i+1)
		}
		if st, err := os.Stat(filepath.Join(dir, p.File)); err != nil || st.Size() < 500 {
			t.Fatalf("page %d missing raster", i+1)
		}
	}
	if _, err = canvas.StudyPDFCommand(ctx, "pdfinfo", filepath.Join(dir, "missing.pdf")); err == nil || strings.Contains(err.Error(), dir) {
		t.Fatal("PDF failures must redact filesystem paths")
	}
}

func TestStageStudyPDFKeepsValidatedBytesAndLimit(t *testing.T) {
	const bytes = "%PDF-1.7"
	dir := filepath.Join(t.TempDir(), "中文 目录")
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	if _, err := canvas.StageStudyPDF(strings.NewReader(bytes), dir, int64(len(bytes))-1); !errors.Is(err, canvas.ErrStudyLimit) {
		t.Fatalf("oversize copy must fail: %v", err)
	}
	file, err := canvas.StageStudyPDF(strings.NewReader(bytes), dir, int64(len(bytes)))
	if err != nil {
		t.Fatal(err)
	}
	if _, err = canvas.StageStudyPDF(strings.NewReader("different"), dir, 20); !errors.Is(err, os.ErrExist) {
		t.Fatalf("second copy replaced a staged PDF: %v", err)
	}
	got, err := os.ReadFile(file)
	if err != nil || string(got) != bytes {
		t.Fatalf("wrong staged input: %q, %v", got, err)
	}
}

func TestStudyPDFMissingToolsAndOutputBound(t *testing.T) {
	t.Setenv("PATH", t.TempDir())
	err := canvas.RenderStudyPoppler(t.Context(), "source.pdf", t.TempDir())
	if err == nil || !strings.Contains(err.Error(), "设置 → 诊断") {
		t.Fatal("missing dependency must provide a setup action")
	}
	var output canvas.LimitedPDFOutput
	if _, err := output.Write(make([]byte, 1<<20)); err != nil {
		t.Fatal(err)
	}
	if _, err := output.Write([]byte("x")); err != canvas.ErrStudyLimit || output.Len() != 1<<20 {
		t.Fatal("oversized subprocess output was retained")
	}
}

func TestStudyPDFPageLimitBeforeRasterization(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("the Poppler fixture uses POSIX shell executables")
	}
	dir := t.TempDir()
	marker := filepath.Join(dir, "rendered")
	for _, name := range []string{"pdfinfo", "pdftoppm", "pdftotext"} {
		body := "#!/bin/sh\nprintf 'Pages: 101\\n'\n"
		if name != "pdfinfo" {
			body = "#!/bin/sh\nprintf x > '" + marker + "'\n"
		}
		if err := os.WriteFile(filepath.Join(dir, name), []byte(body), 0700); err != nil {
			t.Fatal(err)
		}
	}
	t.Setenv("PATH", dir)
	if err := canvas.RenderStudyPoppler(t.Context(), "source.pdf", dir); err == nil || !strings.Contains(err.Error(), "1–100") {
		t.Fatal("oversized PDF was not rejected")
	}
	if _, err := os.Stat(marker); !os.IsNotExist(err) {
		t.Fatal("oversized PDF was rasterized before checking the page count")
	}
}

func TestStudyPagedPDFRealSelectionAndRestore(t *testing.T) {
	pdftest.RequirePagedRenderer(t)
	l, _ := reviewFixture(t)
	ctx := t.Context()
	source := filepath.Join(t.TempDir(), "two.pdf")
	pdftest.WriteTwoPagePDF(t, source)
	f, e := os.Open(source)
	if e != nil {
		t.Fatal(e)
	}
	defer f.Close()
	out, e := l.ImportStudyModule(ctx, "one", "two.pdf", f)
	if e != nil {
		t.Fatal(e)
	}
	if len(out.Objects) != 1 || out.Objects[0].Type != "pdfdoc" || out.Objects[0].PageCount != 2 || len(out.Objects[0].TextBoxes) == 0 {
		t.Fatal("not a paged document with real text geometry", out)
	}
	first := out.Objects[0]
	if _, e = os.Stat(filepath.Join(l.Root, filepath.Dir(first.Path), "page-2.png")); !os.IsNotExist(e) {
		t.Fatal("second page rendered eagerly", e)
	}
	d, _ := l.StudyCanvas(ctx, "one")
	d.Objects = append(d.Objects, first)
	d.Version = 3
	d, e = l.SaveStudyCanvas(ctx, "one", d)
	if e != nil {
		t.Fatal(e)
	}
	second, e := l.StudyPDFPage(ctx, "one", first.Source, 2)
	if e != nil || !strings.Contains(second.Text, "Second") || len(second.Boxes) == 0 {
		t.Fatal(e, second)
	}
	context, e := l.StudyContext(ctx, "one", canvas.StudyContextRequest{Revision: d.Revision, Objects: []string{first.ID}, ObjectPages: map[string]int{first.ID: 2}, Selection: canvas.StudySelection{ObjectID: first.ID, Start: 0, End: 6}})
	if e != nil || len(context.Sources) != 1 || context.Sources[0].Text != "Second" || context.Sources[0].Anchor.Page != 2 {
		t.Fatal(e, context)
	}
	if context.Sources[0].Anchor.Kind != "pdf" {
		t.Fatal("paged PDF anchor cannot be persisted", context.Sources[0].Anchor.Kind)
	}
	// Box a region around "page learning" on the second page from its real text geometry.
	var words []canvas.StudyTextBox
	for _, b := range second.Boxes {
		if w, _ := canvas.StudySlice(second.Text, b.Start, b.End); w == "page" || w == "learning" {
			words = append(words, b)
		}
	}
	if len(words) != 2 {
		t.Fatal("fixture words not found", second.Boxes)
	}
	x0, y0 := math.Min(words[0].X, words[1].X), math.Min(words[0].Y, words[1].Y)
	x1, y1 := math.Max(words[0].X+words[0].W, words[1].X+words[1].W), math.Max(words[0].Y+words[0].H, words[1].Y+words[1].H)
	region := []float64{x0 - .002, y0 - .002, x1 - x0 + .004, y1 - y0 + .004}
	boxed, e := l.StudyContext(ctx, "one", canvas.StudyContextRequest{Revision: d.Revision, Objects: []string{first.ID}, ObjectPages: map[string]int{first.ID: 2}, Selection: canvas.StudySelection{ObjectID: first.ID, Region: region}})
	if e != nil || len(boxed.Sources) != 1 || boxed.Sources[0].Text != "page learning" || boxed.Sources[0].Availability != "text" || boxed.Sources[0].Anchor.Start != words[0].Start || boxed.Sources[0].Anchor.End != words[1].End {
		t.Fatal("region did not read the words under it", e, boxed)
	}
	blank, e := l.StudyContext(ctx, "one", canvas.StudyContextRequest{Revision: d.Revision, Objects: []string{first.ID}, ObjectPages: map[string]int{first.ID: 2}, Selection: canvas.StudySelection{ObjectID: first.ID, Region: []float64{.05, .9, .1, .05}}})
	if e != nil || len(blank.Sources) != 1 || blank.Sources[0].Text != "" || blank.Sources[0].Availability != "vision_required" {
		t.Fatal("blank region invented text", e, blank)
	}
	note := canvas.StudyObject{ID: "excerpt", Type: "text", Layer: first.Layer, W: 300, H: 200, Text: "Selected page", Sources: []canvas.StudyAnchor{context.Sources[0].Anchor}}
	d.Objects = append(d.Objects, note)
	if _, e = l.SaveStudyCanvas(ctx, "one", d); e != nil {
		t.Fatal("PDF source reference rejected on save", e)
	}
	if _, e = l.StudyPDFPage(ctx, "one", first.Source, 3); e == nil {
		t.Fatal("accepted out-of-range page")
	}
}

func TestNotebookPagedPDFImportSaveAndReopen(t *testing.T) {
	pdftest.RequirePagedRenderer(t)
	l, _ := reviewFixture(t)
	ctx := t.Context()
	book, e := l.CreateNotebook(ctx, "Notes", "")
	if e != nil {
		t.Fatal(e)
	}
	other, e := l.CreateNotebook(ctx, "Other", "")
	if e != nil {
		t.Fatal(e)
	}
	source := filepath.Join(t.TempDir(), "sample.pdf")
	pdftest.WriteTwoPagePDF(t, source)
	f, e := os.Open(source)
	if e != nil {
		t.Fatal(e)
	}
	defer f.Close()
	imported, e := l.ImportNotebookAsset(ctx, book.ID, "sample.pdf", f, true)
	if e != nil {
		t.Fatal(e)
	}
	if len(imported.Objects) != 1 {
		t.Fatal(imported)
	}
	card := imported.Objects[0]
	if card.Type != "pdfdoc" || card.PageCount != 2 {
		t.Fatal(card)
	}
	doc, e := l.NotebookCanvas(ctx, book.ID, nil)
	if e != nil {
		t.Fatal(e)
	}
	doc.Objects = append(doc.Objects, card)
	saved, e := l.NotebookCanvas(ctx, book.ID, &doc)
	if e != nil {
		t.Fatal(e)
	}
	reopened, e := l.NotebookCanvas(ctx, book.ID, nil)
	if e != nil || reopened.Revision != saved.Revision || len(reopened.Objects) != 1 || reopened.Objects[0].Source != card.Source {
		t.Fatal(e, reopened)
	}
	second, e := l.NotebookPDFPage(ctx, book.ID, card.Source, 2)
	if e != nil || !strings.Contains(second.Text, "Second") {
		t.Fatal(e, second)
	}
	if _, e = l.NotebookPDFPage(ctx, other.ID, card.Source, 2); !errors.Is(e, canvas.ErrStudyInvalid) {
		t.Fatal("cross-notebook read", e)
	}
	foreign, e := l.NotebookCanvas(ctx, other.ID, nil)
	if e != nil {
		t.Fatal(e)
	}
	foreign.Objects = append(foreign.Objects, card)
	if _, e = l.NotebookCanvas(ctx, other.ID, &foreign); !errors.Is(e, canvas.ErrStudyInvalid) {
		t.Fatal("cross-notebook save", e)
	}
}

func TestPagedCanvasRetainsTextAndAnchorsWithoutOriginal(t *testing.T) {
	pdftest.RequirePagedRenderer(t)
	l, _ := reviewFixture(t)
	ctx := t.Context()
	source := filepath.Join(t.TempDir(), "fixture.pdf")
	pdftest.WriteTwoPagePDF(t, source)
	f, err := os.Open(source)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	doc, err := l.StudyCanvas(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	out, err := l.ImportStudyModule(ctx, "one", "fixture.pdf", f)
	if err != nil {
		t.Fatal(err)
	}
	card := out.Objects[0]
	if card.Text == "" || !strings.Contains(card.Path, "/.study-cache/") {
		t.Fatalf("missing extraction or local preview: %+v", card)
	}
	doc.Objects = append(doc.Objects, card)
	doc, err = l.SaveStudyCanvas(ctx, "one", doc)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(l.Abs(card.Source)); err != nil {
		t.Fatal(err)
	}
	reopened, err := l.StudyCanvas(ctx, "one")
	if err != nil || reopened.Objects[1].Path != "" || reopened.Objects[1].Source != card.Source {
		t.Fatal("media descriptor lost during reopen", err)
	}
	context, err := l.StudyContext(ctx, "one", canvas.StudyContextRequest{Revision: doc.Revision, Objects: []string{card.ID}})
	if err != nil || len(context.Sources) != 1 {
		t.Fatal("could not read the lightweight context", err)
	}
	s := context.Sources[0]
	if s.Availability != "media_missing" || s.Text != card.Text || s.Anchor.Page != card.Page || s.Anchor.DocumentID != card.DocumentID {
		t.Fatalf("missing portable context: %+v", s)
	}
	reopened.Objects[1].Title = "Edited without the original"
	if _, err := l.SaveStudyCanvas(ctx, "one", reopened); err != nil {
		t.Fatal("canvas cannot save with omitted media", err)
	}
}

func TestPDFSelectionBoxesPreserveQuoteAndClipToPaper(t *testing.T) {
	p := canvas.StudyPDFPage{Text: "A🌱B", Boxes: []canvas.StudyTextBox{
		{Start: 1, End: 3, X: -.1, Y: .5, W: .35, H: .6}, {Start: 1, End: 2, X: .2, Y: 0, W: .3, H: .2}, {Start: 2, End: 3, X: .2, Y: 0, W: .3, H: .2},
		{Start: -1, End: 2, X: 0, Y: 0, W: .1, H: .1}, {Start: 3, End: 5, X: 0, Y: 0, W: .2, H: .2}, {Start: 3, End: 4, X: 1.1, Y: 0, W: .1, H: .2}, {Start: 3, End: 4, X: 0, Y: 0, W: math.NaN(), H: .2},
	}}
	p.NormalizeBoxes()
	if len(p.Boxes) != 1 {
		t.Fatal(p.Boxes)
	}
	box := p.Boxes[0]
	quote, err := canvas.StudySlice(p.Text, box.Start, box.End)
	if err != nil || quote != "🌱" || box.X != 0 || math.Abs(box.W-.25) > 1e-9 || box.Y != .5 || box.H != .5 {
		t.Fatal(quote, box, err)
	}
}
