package office

import (
	"bytes"
	"compress/zlib"
	"encoding/binary"
	"fmt"
	"io"
	"unicode/utf16"

	"golang.org/x/image/font/gofont/goregular"
	"golang.org/x/image/font/opentype"
)

// PDF pages share an identity Unicode map. Their image carries the exact
// local glyphs, and invisible text at the same positions supports extraction.
type PDF struct {
	dst     io.Writer
	written int
	data    bytes.Buffer
	offsets []int
	pages   []int
}

func NewPDF(dst io.Writer) *PDF { return &PDF{dst: dst} }

// Retain only this page and the offsets needed by the final cross-reference.
func (b *PDF) flush() error {
	if b.data.Len() > 300<<20-b.written {
		return ErrInvalid
	}
	n, err := b.data.WriteTo(b.dst)
	b.written += int(n)
	return err
}

func (b *PDF) beginObject(id int) {
	for len(b.offsets) <= id {
		b.offsets = append(b.offsets, 0)
	}
	b.offsets[id] = b.written + b.data.Len()
	fmt.Fprintf(&b.data, "%d 0 obj\n", id)
}

func (b *PDF) object(id int, body string) {
	b.beginObject(id)
	b.data.WriteString(body)
	b.data.WriteString("\nendobj\n")
}

func (b *PDF) stream(id int, attrs string, raw []byte) {
	b.beginObject(id)
	fmt.Fprintf(&b.data, "<< %s /Length %d >>\nstream\n", attrs, len(raw))
	b.data.Write(raw)
	b.data.WriteString("\nendstream\nendobj\n")
}

func (b *PDF) Add(p Page) error {
	if len(b.pages) == 0 {
		b.data.WriteString("%PDF-1.4\n%\xe2\xe3\xcf\xd3\n")
	}
	id := 9 + len(b.pages)*3
	b.pages = append(b.pages, id)
	w, h := p.Image.Bounds().Dx(), p.Image.Bounds().Dy()
	var rgb bytes.Buffer
	z := zlib.NewWriter(&rgb)
	row := make([]byte, w*3)
	for y := 0; y < h; y++ {
		for x := 0; x < w; x++ {
			copy(row[x*3:x*3+3], p.Image.Pix[y*p.Image.Stride+x*4:])
		}
		if _, e := z.Write(row); e != nil {
			return e
		}
	}
	if e := z.Close(); e != nil {
		return e
	}
	b.stream(id+1, fmt.Sprintf("/Type /XObject /Subtype /Image /Width %d /Height %d /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode", w, h), rgb.Bytes())
	var content bytes.Buffer
	fmt.Fprintf(&content, "q %d 0 0 %d 0 0 cm /Im Do Q\n", w, h)
	units := utf16.Encode([]rune(p.Text))
	for _, line := range p.Lines {
		r := line.Area
		content.WriteString("/Span << /ActualText <FEFF")
		for _, u := range units[line.Start:line.End] {
			fmt.Fprintf(&content, "%04X", u)
		}
		fmt.Fprintf(&content, "> >> BDC BT /F %d Tf 3 Tr %.3f Tz %d %d Td <", r.Dy(), 100*float64(r.Dx())/float64(r.Dy()*(line.End-line.Start)), r.Min.X, h-r.Max.Y)
		for _, u := range units[line.Start:line.End] {
			fmt.Fprintf(&content, "%04X", u)
		}
		content.WriteString("> Tj ET EMC\n")
	}
	b.stream(id+2, "", content.Bytes())
	b.object(id, fmt.Sprintf("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 %d %d] /Resources << /XObject << /Im %d 0 R >> /Font << /F 3 0 R >> >> /Contents %d 0 R >>", w, h, id+1, id+2))
	return b.flush()
}

func (b *PDF) Finish() error {
	b.object(1, "<< /Type /Catalog /Pages 2 0 R >>")
	var kids bytes.Buffer
	for _, id := range b.pages {
		fmt.Fprintf(&kids, "%d 0 R ", id)
	}
	b.object(2, fmt.Sprintf("<< /Type /Pages /Count %d /Kids [%s] >>", len(b.pages), kids.String()))
	b.object(3, "<< /Type /Font /Subtype /Type0 /BaseFont /GoRegular /Encoding /Identity-H /DescendantFonts [4 0 R] /ToUnicode 5 0 R >>")
	b.object(4, "<< /Type /Font /Subtype /CIDFontType2 /BaseFont /GoRegular /CIDSystemInfo << /Registry (Adobe) /Ordering (Identity) /Supplement 0 >> /FontDescriptor 6 0 R /DW 1000 /CIDToGIDMap 8 0 R >>")
	var cmap bytes.Buffer
	cmap.WriteString("/CIDInit /ProcSet findresource begin 12 dict begin begincmap /CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def /CMapName /Preview-UCS def /CMapType 2 def 1 begincodespacerange <0000> <FFFF> endcodespacerange\n")
	for i := 0; i < 256; i++ {
		fmt.Fprintf(&cmap, "1 beginbfrange <%02X00> <%02XFF> <%02X00> endbfrange\n", i, i, i)
	}
	cmap.WriteString("endcmap CMapName currentdict /CMap defineresource pop end end")
	b.stream(5, "", cmap.Bytes())
	b.object(6, "<< /Type /FontDescriptor /FontName /GoRegular /FontFile2 7 0 R /Flags 4 /FontBBox [0 -200 1000 800] /ItalicAngle 0 /Ascent 800 /Descent -200 /CapHeight 700 /StemV 80 >>")
	// Embed only the bundled Go face. System fonts never leave the device.
	b.stream(7, fmt.Sprintf("/Length1 %d", len(goregular.TTF)), goregular.TTF)
	face, _ := opentype.Parse(goregular.TTF)
	mapping := make([]byte, 65536*2)
	for i := range 65536 {
		glyph, _ := face.GlyphIndex(nil, rune(i))
		binary.BigEndian.PutUint16(mapping[i*2:], uint16(glyph))
	}
	b.stream(8, "", mapping)
	xref := b.written + b.data.Len()
	fmt.Fprintf(&b.data, "xref\n0 %d\n0000000000 65535 f \n", len(b.offsets))
	for _, at := range b.offsets[1:] {
		fmt.Fprintf(&b.data, "%010d 00000 n \n", at)
	}
	fmt.Fprintf(&b.data, "trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n", len(b.offsets), xref)
	return b.flush()
}
