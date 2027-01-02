package office

import (
	"archive/zip"
	"bytes"
	"errors"
	"image"
	"io"
	"os"
	"path"
	"slices"
	"strings"
	"testing"
	"unicode/utf16"

	"golang.org/x/image/font"
	"golang.org/x/image/font/basicfont"
	"golang.org/x/image/math/fixed"
)

func TestPagesKeepTextAndOrder(t *testing.T) {
	for _, name := range []string{"slides.pptx", "slides.ppt", "sample.docx", "sample.doc"} {
		t.Run(name, func(t *testing.T) {
			f, err := os.Open("../library/testdata/study-office/" + name)
			if err != nil {
				t.Fatal(err)
			}
			defer f.Close()
			count := 1
			for n := 1; n <= count; n++ {
				p, err := RenderPage(t.Context(), f, path.Ext(name), n)
				if err != nil {
					t.Fatal(n, err)
				}
				count = p.Count
				if len(p.Lines) == 0 || n == 1 && !strings.Contains(p.Text, "PCB") || n == 2 && !strings.Contains(p.Text, "TLB") {
					t.Fatalf("page %d: %q", n, p.Text)
				}
				units := utf16.Encode([]rune(p.Text))
				for _, line := range p.Lines {
					if line.Start < 0 || line.End > len(units) || line.Start >= line.End || line.Area.Empty() || !line.Area.In(p.Image.Bounds()) {
						t.Fatalf("invalid text line %+v", line)
					}
				}
			}
			if strings.HasPrefix(name, "slides") && count < 2 {
				t.Fatal("expected multiple slides")
			}
			for _, n := range []int{0, count + 1} {
				if _, err := RenderPage(t.Context(), f, path.Ext(name), n); !errors.Is(err, ErrInvalid) {
					t.Fatalf("page %d of %d: %v", n, count, err)
				}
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
	pages := wordPages(text)
	if len(pages) != 3 {
		t.Fatalf("page count %d", len(pages))
	}
	for n, lines := range pages {
		want := drawWordPage(lines, len(pages), nil)
		if n == 0 && (len(want.Lines) != 34 || want.Lines[0].End != 51 || want.Lines[1].Start != 52) {
			t.Fatal("unexpected UTF-16 offsets")
		}
		p := drawWordPage(lines, len(pages), narrowFallback{basicfont.Face7x13})
		if p.Count != want.Count || p.Text != want.Text || !slices.Equal(p.Lines, want.Lines) {
			t.Fatalf("fallback changed layout on page %d", n+1)
		}
		if bytes.Equal(p.Image.Pix, want.Image.Pix) {
			t.Fatalf("fallback was not drawn on page %d", n+1)
		}
	}
}

func TestSlideUTF16AcrossShapes(t *testing.T) {
	s := SlidePage{Width: 4, Height: 3, Count: 1, Shapes: []SlideShape{{Text: "A🌱\nB"}, {Text: "末尾"}}}
	p, err := renderSlide(t.Context(), s)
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

func TestOversizedInputIsRefused(t *testing.T) {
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
	for range streamLimit / len(block) {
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
	if _, err := RenderPage(t.Context(), f, ".docx", 1); !errors.Is(err, ErrInvalid) {
		t.Fatalf("oversized XML part: %v", err)
	}
	if err := f.Truncate(maxSourceBytes + 1); err != nil {
		t.Fatal(err)
	}
	if _, err := RenderPage(t.Context(), f, ".pptx", 1); !errors.Is(err, ErrInvalid) {
		t.Fatalf("oversized source: %v", err)
	}
}

// A page break must not reach the text that search and the assistant read.
func TestReadKeepsPageBreaksPrivate(t *testing.T) {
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
	if _, err = io.WriteString(w, `<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:p><w:r><w:t>One</w:t><w:br w:type="page"/><w:t>Two</w:t></w:r></w:p></w:document>`); err != nil {
		t.Fatal(err)
	}
	if err = z.Close(); err != nil {
		t.Fatal(err)
	}
	if text, err := Read(t.Context(), f, ".docx"); err != nil || text != "One\nTwo" {
		t.Fatalf("%q, %v", text, err)
	}
	if p, err := RenderPage(t.Context(), f, ".docx", 2); err != nil || p.Text != "Two" || p.Count != 2 {
		t.Fatalf("%q, %v", p.Text, err)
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
