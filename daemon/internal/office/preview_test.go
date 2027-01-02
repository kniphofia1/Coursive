package office

import (
	"archive/zip"
	"bytes"
	"errors"
	"fmt"
	"image"
	"io"
	"os"
	"path"
	"slices"
	"strconv"
	"strings"
	"testing"
	"unicode/utf16"

	"golang.org/x/image/font"
	"golang.org/x/image/font/basicfont"
	"golang.org/x/image/math/fixed"
)

func TestPreviewTextLayerAndPageOrder(t *testing.T) {
	for _, name := range []string{"slides.pptx", "slides.ppt", "sample.docx", "sample.doc"} {
		t.Run(name, func(t *testing.T) {
			f, err := os.Open("../library/testdata/study-office/" + name)
			if err != nil {
				t.Fatal(err)
			}
			defer f.Close()
			var output bytes.Buffer
			pdf := NewPDF(&output)
			count := 0
			err = Preview(t.Context(), f, path.Ext(name), func(n int, p Page) error {
				count++
				if n != count || n > p.Count || len(p.Lines) == 0 || n == 1 && !strings.Contains(p.Text, "PCB") || n == 2 && !strings.Contains(p.Text, "TLB") {
					t.Fatalf("page %d: %q", n, p.Text)
				}
				units := utf16.Encode([]rune(p.Text))
				for _, line := range p.Lines {
					if line.Start < 0 || line.End > len(units) || line.Start >= line.End || line.Area.Empty() || !line.Area.In(p.Image.Bounds()) {
						t.Fatalf("invalid text line %+v", line)
					}
				}
				return pdf.Add(p)
			})
			if err != nil {
				t.Fatal(err)
			}
			if err := pdf.Finish(); err != nil {
				t.Fatal(err)
			}
			if strings.HasPrefix(name, "slides") && count < 2 {
				t.Fatal("expected multiple slides")
			}
			data := output.Bytes()
			checkPDFOffsets(t, data)
			if bytes.Count(data, []byte("/Type /Page ")) != count || !bytes.HasPrefix(data, []byte("%PDF-1.4")) || !bytes.Contains(data, []byte("005000430042")) || !bytes.Contains(data, []byte("/ToUnicode")) || !bytes.HasSuffix(data, []byte("%%EOF\n")) {
				t.Fatal("incomplete preview")
			}
		})
	}
}

func TestWordPagination(t *testing.T) {
	pages := wordPages(strings.Repeat("页表与虚拟内存\n", 70) + "\fappendix")
	if len(pages) != 4 || len(pages[3]) != 1 || pages[3][0] != "appendix" {
		t.Fatalf("page count %d", len(pages))
	}
}

// Simulate a system font with a much narrower CJK glyph, even on hosts
// without an installed CJK font.
type narrowFallback struct{ font.Face }

func (f narrowFallback) Glyph(dot fixed.Point26_6, r rune) (image.Rectangle, image.Image, image.Point, fixed.Int26_6, bool) {
	return f.Face.Glyph(dot, 'X')
}

func TestWordFallbackChangesOnlyPixels(t *testing.T) {
	text := strings.Repeat("中🌱", 34*17+1) + "\nLatin\f末尾"
	var pages []Page
	if err := previewWord(t.Context(), text, nil, func(_ int, p Page) error {
		pages = append(pages, p)
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	if len(pages) != 3 || len(pages[0].Lines) != 34 || pages[0].Lines[0].End != 51 || pages[0].Lines[1].Start != 52 {
		t.Fatal("unexpected pagination or UTF-16 offsets")
	}
	err := previewWord(t.Context(), text, narrowFallback{basicfont.Face7x13}, func(n int, p Page) error {
		want := pages[n-1]
		if p.Count != want.Count || p.Text != want.Text || !slices.Equal(p.Lines, want.Lines) {
			t.Fatalf("fallback changed layout on page %d", n)
		}
		if bytes.Equal(p.Image.Pix, want.Image.Pix) {
			t.Fatalf("fallback was not drawn on page %d", n)
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
}

func checkPDFOffsets(t *testing.T, data []byte) {
	t.Helper()
	_, tail, ok := bytes.Cut(data, []byte("\nstartxref\n"))
	if !ok {
		t.Fatal("missing PDF cross-reference")
	}
	offset, err := strconv.Atoi(strings.SplitN(string(tail), "\n", 2)[0])
	if err != nil || offset < 0 || offset >= len(data) || !bytes.HasPrefix(data[offset:], []byte("xref\n")) {
		t.Fatal("bad PDF cross-reference offset")
	}
	lines := strings.Split(string(data[offset:]), "\n")
	var count int
	if _, err := fmt.Sscanf(lines[1], "0 %d", &count); err != nil || count > len(lines)-2 {
		t.Fatal("bad cross-reference count")
	}
	for i := 1; i < count; i++ {
		at, err := strconv.Atoi(strings.Fields(lines[i+2])[0])
		if err != nil || at < 0 || at >= offset || !bytes.HasPrefix(data[at:], []byte(fmt.Sprintf("%d 0 obj\n", i))) {
			t.Fatalf("bad offset for PDF object %d", i)
		}
	}
}

func TestPreviewUTF16AcrossShapes(t *testing.T) {
	s := SlidePage{Width: 4, Height: 3, Count: 1, Shapes: []SlideShape{{Text: "A🌱\nB"}, {Text: "末尾"}}}
	p, err := renderPreviewPage(t.Context(), s)
	if err != nil || p.Text != "A🌱\nB\n末尾" || len(p.Lines) != 3 {
		t.Fatalf("unexpected page %q: %v", p.Text, err)
	}
	for i, want := range [][2]int{{0, 3}, {4, 5}, {6, 8}} {
		line := p.Lines[i]
		if line.Start != want[0] || line.End != want[1] {
			t.Errorf("line %d covers %d..%d, want %v", i, line.Start, line.End, want)
		}
	}
}

func TestPreviewRejectsOversizedInputBeforeRendering(t *testing.T) {
	if pages := wordPages(strings.Repeat("x\f", maxPages) + "x"); pages != nil {
		t.Fatal("too many explicit page breaks")
	}
	f, err := os.CreateTemp(t.TempDir(), "*.docx")
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	z := zip.NewWriter(f)
	w, err := z.Create("word/document.xml")
	if err != nil {
		t.Fatal(err)
	}
	// Valid, highly compressible XML. Checking the compressed size alone is insufficient.
	if _, err := io.WriteString(w, "<document>"); err != nil {
		t.Fatal(err)
	}
	block := strings.Repeat(" ", 32<<10)
	for range 512 {
		if _, err := io.WriteString(w, block); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := io.WriteString(w, "</document>"); err != nil {
		t.Fatal(err)
	}
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
	emit := func(int, Page) error { t.Fatal("rendered an oversized document"); return nil }
	if err := Preview(t.Context(), f, ".docx", emit); !errors.Is(err, ErrInvalid) {
		t.Fatalf("oversized XML part: %v", err)
	}
	if err := f.Truncate(maxSourceBytes + 1); err != nil {
		t.Fatal(err)
	}
	if err := Preview(t.Context(), f, ".pptx", emit); !errors.Is(err, ErrInvalid) {
		t.Fatalf("oversized source: %v", err)
	}
}

func testPackage(t *testing.T, parts map[string]string) *officePackage {
	t.Helper()
	var buf bytes.Buffer
	z := zip.NewWriter(&buf)
	for name, content := range parts {
		w, err := z.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err := io.WriteString(w, content); err != nil {
			t.Fatal(err)
		}
	}
	if err := z.Close(); err != nil {
		t.Fatal(err)
	}
	pkg, err := openPackage(bytes.NewReader(buf.Bytes()), int64(buf.Len()))
	if err != nil {
		t.Fatal(err)
	}
	return pkg
}

func TestDecompressionBudgetCountsRepeatedAndPartialReads(t *testing.T) {
	pkg := testPackage(t, map[string]string{"a": "abcd", "b": "xy"})
	pkg.remaining = 7
	read := func(name string, n int64) error {
		r, err := pkg.openEntry(name)
		if err != nil {
			return err
		}
		defer r.Close()
		_, err = io.CopyN(io.Discard, r, n)
		return err
	}
	if err := read("a", 1); err != nil {
		t.Fatal(err)
	}
	if err := read("b", 2); err != nil {
		t.Fatal(err)
	}
	if err := read("a", 4); err != nil {
		t.Fatalf("rejected exact budget: %v", err)
	}
	if err := read("a", 1); !errors.Is(err, ErrInvalid) {
		t.Fatalf("reopening a part bypassed the budget: %v", err)
	}
}

func TestDeckReusesSharedXMLAndChargesEachImageRead(t *testing.T) {
	const placeholder = `<nvSpPr><nvPr><ph idx="1"/></nvPr></nvSpPr>`
	const slide = `<sld xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sp>` + placeholder + `</sp><pic><blipFill><blip r:embed="pic"/></blipFill></pic></sld>`
	const image = "image bytes"
	const target = "ppt/slides/slide1.xml"
	parts := map[string]string{
		target:                                   slide,
		"ppt/slides/_rels/slide1.xml.rels":       `<Relationships><Relationship Id="layout" Type="r/slideLayout" Target="../slideLayouts/layout.xml"/><Relationship Id="pic" Type="r/image" Target="../media/picture"/></Relationships>`,
		"ppt/slideLayouts/layout.xml":            `<sp>` + placeholder + `</sp>`,
		"ppt/slideLayouts/_rels/layout.xml.rels": `<Relationships><Relationship Id="master" Type="r/slideMaster" Target="../slideMasters/master.xml"/></Relationships>`,
		"ppt/slideMasters/master.xml":            `<sp>` + placeholder + `<spPr><xfrm><ext cx="50" cy="25"/></xfrm></spPr></sp>`,
		"ppt/media/picture":                      image,
	}
	pkg := testPackage(t, parts)
	// Allow one pass over every part and two more over the slide and image,
	// stopping one byte short of the final image.
	pkg.remaining = 2*(len(slide)+len(image)) - 1
	for _, part := range parts {
		pkg.remaining += len(part)
	}
	deck := newSlideDeck(pkg)
	page := SlidePage{Width: 100, Height: 100}
	for range 2 {
		p, err := deck.readSlide(t.Context(), target, page)
		if err != nil || len(p.Shapes) != 2 || p.Shapes[0].W != .5 || string(p.Shapes[1].Image) != image {
			t.Fatalf("shared layout or image lost: %+v, %v", p, err)
		}
	}
	if _, err := deck.readSlide(t.Context(), target, page); !errors.Is(err, ErrInvalid) {
		t.Fatalf("expected repeated image reads to exceed the budget: %v", err)
	}
}
