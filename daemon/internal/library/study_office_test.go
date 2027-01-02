package library

import (
	"archive/zip"
	"bytes"
	"errors"
	"io"
	"os"
	"path"
	"reflect"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
)

func TestPlacedOfficeAndGenericOriginalSurviveCardRemoval(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	n, err := l.CreateNotebook(ctx, "materials", "")
	if err != nil {
		t.Fatal(err)
	}
	board := n.ID
	doc, err := l.NotebookCanvas(ctx, n.ID, nil)
	if err != nil {
		t.Fatal(err)
	}
	office, err := os.ReadFile("testdata/study-office/slides.pptx")
	if err != nil {
		t.Fatal(err)
	}
	files := map[string][]byte{"lecture.pptx": office, "attachment.bin": {0, 1, 255}}
	for name, data := range files {
		if _, err := l.UploadFolderMaterial(ctx, board, name, bytes.NewReader(data)); err != nil {
			t.Fatal(err)
		}
		place, err := l.PlaceFolderMaterial(ctx, board, name)
		if err != nil {
			t.Fatal(err)
		}
		c := place.Objects[0]
		if (name == "lecture.pptx" && (c.Type != "pdfdoc" || c.PageCount < 2 || len(c.TextBoxes) == 0)) || (name == "attachment.bin" && (c.Type != "text" || c.Generation != "file-original")) {
			t.Fatalf("unexpected card %s %s", c.Type, c.Generation)
		}
		doc.Objects = append(doc.Objects, c)
	}
	doc, err = l.NotebookCanvas(ctx, n.ID, &doc)
	if err != nil {
		t.Fatal(err)
	}
	cards := doc.Objects
	doc.Objects = nil
	if _, err := l.NotebookCanvas(ctx, n.ID, &doc); err != nil {
		t.Fatal(err)
	}
	for _, c := range cards {
		raw, err := os.ReadFile(l.Abs(l.Native.Snapshot().Personal().Dir() + "/" + c.Source))
		if err != nil || !bytes.Equal(raw, files[c.Title]) {
			t.Fatalf("original changed for %s: %v", c.Title, err)
		}
	}
}

// Stored XML keeps equal-length edits equal in size on disk.
func officeHandout(t *testing.T, last string) []byte {
	t.Helper()
	var data bytes.Buffer
	z := zip.NewWriter(&data)
	w, err := z.CreateHeader(&zip.FileHeader{Name: "word/document.xml", Method: zip.Store})
	if err != nil {
		t.Fatal(err)
	}
	_, err = io.WriteString(w, `<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:p><w:r><w:t>Introduction</w:t><w:br w:type="page"/><w:t>`+last+`</w:t></w:r></w:p></w:document>`)
	if err != nil {
		t.Fatal(err)
	}
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
	return data.Bytes()
}

func TestLectureOfficeCacheFollowsOriginal(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	t.Setenv("PATH", t.TempDir())
	out, err := l.ImportStudyModule(ctx, "one", "handout.DOCX", bytes.NewReader(officeHandout(t, "Part A")))
	if err != nil {
		t.Fatal(err)
	}
	c := out.Objects[0]
	if c.Type != "pdfdoc" || c.Text != "Introduction" || c.PageCount != 2 || len(c.TextBoxes) == 0 {
		t.Fatalf("invalid first page: %+v", c)
	}
	cache := canvas.StudyPDFCacheDir(boardDir(t, l, lectureBoard(t, l, "one")), c.Source)
	check := func(text string) string {
		t.Helper()
		p, err := l.StudyPDFPage(ctx, "one", c.Source, 2)
		want := cache + "/page-2-" + canvas.StudyHash(string(officeHandout(t, text)))[:12] + ".png"
		if err != nil || p.Text != text || len(p.Boxes) != 1 || p.File != want {
			t.Fatalf("page 2: %+v, %v", p, err)
		}
		png, err := os.ReadFile(l.Abs(p.File))
		if err != nil || !bytes.HasPrefix(png, []byte("\x89PNG\r\n\x1a\n")) {
			t.Fatalf("missing raster: %v", err)
		}
		return p.File
	}
	first := check("Part A")
	s, _ := l.Native.Snapshot().Course("os")
	original := l.Abs(s.Dir() + "/" + c.Source)
	st, err := os.Stat(original)
	if err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(original, officeHandout(t, "Part B"), 0600); err != nil {
		t.Fatal(err)
	}
	if err = os.Chtimes(original, st.ModTime(), st.ModTime()); err != nil {
		t.Fatal(err)
	}
	second := check("Part B")
	if first == second {
		t.Fatal("replacement reused the previous image URL")
	}
	if err = os.Remove(l.Abs(second)); err != nil {
		t.Fatal(err)
	}
	check("Part B")
	if _, err = l.StudyPDFPage(ctx, "one", c.Source, 3); !errors.Is(err, canvas.ErrStudyInvalid) {
		t.Fatal("accepted page beyond document", err)
	}
	if err = os.Remove(original); err != nil {
		t.Fatal(err)
	}
	if _, err = l.StudyPDFPage(ctx, "one", c.Source, 2); !errors.Is(err, os.ErrNotExist) {
		t.Fatal("served a cached page after the original disappeared", err)
	}
}

func TestSaveExpandedOfficePages(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	d, err := l.StudyCanvas(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	out, err := l.ImportStudyModule(ctx, "one", "notes.docx", bytes.NewReader(officeHandout(t, "Last")))
	if err != nil {
		t.Fatal(err)
	}
	doc := out.Objects[0]
	doc.PDFColumn, doc.Collapsed = doc.ID, true
	d.Objects = append(d.Objects, doc)
	for n := 1; n <= doc.PageCount; n++ {
		p, err := l.StudyPDFPage(ctx, "one", doc.Source, n)
		if err != nil {
			t.Fatal(err)
		}
		page := doc
		page.ID, page.Type, page.Collapsed = canvas.StudyID(), "pdf", false
		page.Page, page.Path, page.Text, page.TextBoxes = n, p.File, p.Text, p.Boxes
		d.Objects = append(d.Objects, page)
	}
	saved, err := l.SaveStudyCanvas(ctx, "one", d)
	if err != nil {
		t.Fatal(err)
	}
	got, err := l.StudyCanvas(ctx, "one")
	if err != nil || !reflect.DeepEqual(got.Objects, saved.Objects) {
		t.Fatalf("expanded pages did not survive save: %+v, %v", got, err)
	}
	last := &got.Objects[len(got.Objects)-1]
	cache := path.Dir(last.Path)
	for _, invalid := range []string{cache + "/../" + path.Base(last.Path), cache + "/page-2.json", cache + "/preview.pdf", cache + "-other/" + path.Base(last.Path)} {
		last.Path = invalid
		if _, err := l.SaveStudyCanvas(ctx, "one", got); !errors.Is(err, canvas.ErrStudyInvalid) {
			t.Fatalf("accepted invalid cache reference %q: %v", invalid, err)
		}
	}
}

func TestLegacyOfficeReadDuringPartialTransfer(t *testing.T) {
	l, _ := reviewFixture(t)
	n, err := l.CreateNotebook(t.Context(), "legacy", "")
	if err != nil {
		t.Fatal(err)
	}
	for _, id := range []string{"one", n.ID} {
		ctx := t.Context()
		board := id
		if id == n.ID {
			ctx = canvas.StandaloneContext(ctx, id)
		} else {
			board = lectureBoard(t, l, id)
		}
		save := func(d canvas.StudyDocument) (canvas.StudyDocument, error) {
			if id == n.ID {
				return l.NotebookCanvas(ctx, id, &d)
			}
			return l.SaveStudyCanvas(ctx, id, d)
		}
		dir := boardDir(t, l, board)
		d, err := l.StudyCanvas(ctx, id)
		if err != nil {
			t.Fatal(err)
		}
		out, err := l.ImportStudyModule(ctx, id, "notes.docx", bytes.NewReader(officeHandout(t, "Last")))
		if err != nil {
			t.Fatal(err)
		}
		source := out.Objects[0].Source
		cache := l.Abs(canvas.StudyPDFCacheDir(dir, source))
		if err := os.Rename(cache, cache+"-old"); err != nil {
			t.Fatal(err)
		}
		old := canvas.StudyObject{ID: "old", Type: "text", Generation: "office-original", Layer: "main", W: 380, H: 116, Path: source, Text: "Legacy text"}
		d.Objects = append(d.Objects, old)
		d, err = save(d)
		if err != nil {
			t.Fatal(err)
		}
		check := func() {
			t.Helper()
			got, err := l.StudyCanvas(ctx, id)
			if err != nil || got.Revision != d.Revision || got.BaseHash != d.BaseHash || !reflect.DeepEqual(got.Objects, d.Objects) {
				t.Fatalf("read changed the verified revision: %+v, %v", got, err)
			}
			if _, err := os.Stat(cache); !errors.Is(err, os.ErrNotExist) {
				t.Fatalf("read recreated the preview cache: %v", err)
			}
		}
		check()
		next := d
		next.Objects = append([]canvas.StudyObject(nil), d.Objects...)
		const incoming = "Text still in transit"
		next.Objects[len(next.Objects)-1].Text = incoming
		if _, err := save(next); err != nil {
			t.Fatal(err)
		}
		body := path.Join(dir, canvasfiles.Directory, "bodies", canvas.StudyHash(old.ID), canvas.StudyHash(incoming)+".md")
		if err := os.Remove(l.Abs(body)); err != nil {
			t.Fatal(err)
		}
		check()
		if _, err := save(d); !errors.Is(err, canvasfiles.ErrIncomplete) {
			t.Fatalf("expected writes to be blocked during partial transfer: %v", err)
		}
	}
}
