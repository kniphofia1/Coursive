package library

import (
	"archive/zip"
	"bytes"
	"errors"
	"fmt"
	"image"
	"image/color"
	"image/png"
	"io"
	"os"
	"path"
	"reflect"
	"strings"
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
	if err = os.RemoveAll(l.Abs(path.Dir(last.Path))); err != nil {
		t.Fatal(err)
	}
	if got, err = l.SaveStudyCanvas(ctx, "one", got); err != nil {
		t.Fatalf("a device without the page pictures could not save: %v", err)
	}
	last = &got.Objects[len(got.Objects)-1]
	cache := path.Dir(last.Path)
	for _, invalid := range []string{cache + "/../" + path.Base(last.Path), cache + "/page-2.json", cache + "/notes.png", cache + "-other/" + path.Base(last.Path)} {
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

// testDeck makes one slide with a title and a picture for every entry.
func testDeck(t *testing.T, pictures ...[]byte) []byte {
	t.Helper()
	const office = "http://schemas.openxmlformats.org/officeDocument/2006/relationships"
	var data bytes.Buffer
	z := zip.NewWriter(&data)
	put := func(name string, body []byte) {
		w, err := z.CreateHeader(&zip.FileHeader{Name: name, Method: zip.Store})
		if err == nil {
			_, err = w.Write(body)
		}
		if err != nil {
			t.Fatal(err)
		}
	}
	var ids, rels strings.Builder
	for i, picture := range pictures {
		n := i + 1
		fmt.Fprintf(&ids, `<p:sldId id="%d" r:id="r%d"/>`, 255+n, n)
		fmt.Fprintf(&rels, `<Relationship Id="r%d" Type="%s/slide" Target="slides/slide%d.xml"/>`, n, office, n)
		put(fmt.Sprintf("ppt/slides/slide%d.xml", n), fmt.Appendf(nil, `<p:sld xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:a="http://schemas.openxmlformats.org/drawingml/2006/main" xmlns:r="%s"><p:sp><p:spPr><a:xfrm><a:off x="0" y="0"/><a:ext cx="400" cy="100"/></a:xfrm></p:spPr><p:txBody><a:p><a:r><a:t>Slide %d</a:t></a:r></a:p></p:txBody></p:sp><p:pic><p:blipFill><a:blip r:embed="i"/></p:blipFill><p:spPr><a:xfrm><a:off x="0" y="150"/><a:ext cx="400" cy="150"/></a:xfrm></p:spPr></p:pic></p:sld>`, office, n))
		put(fmt.Sprintf("ppt/slides/_rels/slide%d.xml.rels", n), fmt.Appendf(nil, `<Relationships><Relationship Id="i" Type="%s/image" Target="../media/%d"/></Relationships>`, office, n))
		put(fmt.Sprintf("ppt/media/%d", n), picture)
	}
	put("ppt/presentation.xml", fmt.Appendf(nil, `<p:presentation xmlns:p="http://schemas.openxmlformats.org/presentationml/2006/main" xmlns:r="%s"><p:sldIdLst>%s</p:sldIdLst><p:sldSz cx="400" cy="300"/></p:presentation>`, office, ids.String()))
	put("ppt/_rels/presentation.xml.rels", []byte("<Relationships>"+rels.String()+"</Relationships>"))
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
	return data.Bytes()
}

// One slide must not decide whether the others can be read.
func TestDeckOpensAroundPicturesItCannotDraw(t *testing.T) {
	l, _ := reviewFixture(t)
	picture := func(w, h int) []byte {
		m := image.NewPaletted(image.Rect(0, 0, w, h), color.Palette{color.RGBA{200, 0, 0, 255}})
		var b bytes.Buffer
		if err := png.Encode(&b, m); err != nil {
			t.Fatal(err)
		}
		return b.Bytes()
	}
	photo := picture(6000, 4000)
	huge := picture(9000, 9000)
	heavy := append(picture(40, 30), make([]byte, 20<<20)...)
	out, err := l.ImportStudyModule(t.Context(), "one", "photos.pptx", bytes.NewReader(testDeck(t, huge, photo, heavy)))
	if err != nil {
		t.Fatal(err)
	}
	c := out.Objects[0]
	if c.Type != "pdfdoc" || c.PageCount != 3 || c.Text != "Slide 1" {
		t.Fatalf("unexpected card %+v", c)
	}
	for n, drawn := range []bool{false, true, false} {
		p, err := l.StudyPDFPage(t.Context(), "one", c.Source, n+1)
		if err != nil || p.Text != fmt.Sprintf("Slide %d", n+1) {
			t.Fatalf("page %d: %+v, %v", n+1, p, err)
		}
		f, err := os.Open(l.Abs(p.File))
		if err != nil {
			t.Fatal(err)
		}
		m, err := png.Decode(f)
		f.Close()
		if err != nil {
			t.Fatal(err)
		}
		r, g, _, _ := m.At(p.Width/2, p.Height*3/4).RGBA()
		if (r > g) != drawn {
			t.Errorf("page %d: picture drawn %v, want %v", n+1, r > g, drawn)
		}
	}
}

func TestOfficeCacheStaysBounded(t *testing.T) {
	l, _ := reviewFixture(t)
	out, err := l.ImportStudyModule(t.Context(), "one", "long.pptx", bytes.NewReader(testDeck(t, make([][]byte, 40)...)))
	if err != nil {
		t.Fatal(err)
	}
	c := out.Objects[0]
	cache := l.Abs(canvas.StudyPDFCacheDir(boardDir(t, l, lectureBoard(t, l, "one")), c.Source))
	if _, err := os.Stat(cache); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("importing drew pages nobody opened: %v", err)
	}
	for n := 1; n <= c.PageCount; n++ {
		if _, err := l.StudyPDFPage(t.Context(), "one", c.Source, n); err != nil {
			t.Fatal(n, err)
		}
	}
	files, err := os.ReadDir(cache)
	if err != nil || len(files) != 2*33 {
		t.Fatalf("%d files in the page cache, %v", len(files), err)
	}
	if err = os.Rename(cache, cache+"-saved"); err != nil {
		t.Fatal(err)
	}
	if err = os.Symlink(path.Base(cache)+"-saved", cache); err != nil {
		t.Skipf("symlinks unavailable: %v", err)
	}
	if _, err = l.StudyPDFPage(t.Context(), "one", c.Source, 1); !errors.Is(err, canvas.ErrStudyInvalid) {
		t.Fatalf("followed a redirected cache: %v", err)
	}
}

// A Word file that holds only pictures has no text page to show.
func TestOfficeWithoutAPageKeepsTheTextCard(t *testing.T) {
	l, _ := reviewFixture(t)
	out, err := l.ImportStudyModule(t.Context(), "one", "scan.docx", bytes.NewReader(bytes.Replace(officeHandout(t, ""), []byte("Introduction"), []byte("            "), 1)))
	if err == nil {
		t.Fatal("expected the broken checksum to be refused", out)
	}
	var data bytes.Buffer
	z := zip.NewWriter(&data)
	w, err := z.Create("word/document.xml")
	if err == nil {
		_, err = io.WriteString(w, `<document><p/></document>`)
	}
	if err = errors.Join(err, z.Close()); err != nil {
		t.Fatal(err)
	}
	if out, err = l.ImportStudyModule(t.Context(), "one", "scan.docx", &data); err != nil {
		t.Fatal(err)
	}
	if c := out.Objects[0]; c.Type != "text" || c.Generation != "office-original" || c.Text != "" || c.Source == "" {
		t.Fatalf("unexpected card %+v", c)
	}
}
