package office

import (
	"bytes"
	"context"
	"image"
	"image/draw"
	_ "image/jpeg"
	_ "image/png"
	"math"
	"os"
	"strings"
	"sync"
	"unicode/utf16"

	xdraw "golang.org/x/image/draw"
	"golang.org/x/image/font"
	"golang.org/x/image/font/gofont/goregular"
	"golang.org/x/image/font/opentype"
	"golang.org/x/image/math/fixed"
)

func Supported(ext string) bool {
	switch strings.ToLower(ext) {
	case ".ppt", ".pptx", ".doc", ".docx":
		return true
	}
	return false
}

type Line struct {
	Start, End int
	Area       image.Rectangle
}
type Page struct {
	Image *image.RGBA
	Text  string
	Lines []Line
	Count int
}

var regularFont = sync.OnceValue(func() *opentype.Font {
	f, _ := opentype.Parse(goregular.TTF)
	return f
})

var previewFont = sync.OnceValue(func() *opentype.Font {
	for _, name := range []string{
		"/System/Library/Fonts/STHeiti Light.ttc",
		"/System/Library/Fonts/PingFang.ttc",
		"/System/Library/Fonts/Supplemental/Songti.ttc",
		"/system/fonts/NotoSansCJK-Regular.ttc",
		"/system/fonts/HarmonyOS_Sans_SC.ttf",
		"/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",
		"/usr/share/fonts/truetype/wqy/wqy-zenhei.ttc",
		"/usr/share/fonts/google-noto-cjk/NotoSansCJK-Regular.ttc",
		"/usr/share/fonts/noto-cjk/NotoSansCJK-Regular.ttc",
		"/system/fonts/DroidSansFallback.ttf",
		"C:/Windows/Fonts/msyh.ttc",
	} {
		if info, err := os.Stat(name); err != nil || info.Size() > streamLimit {
			continue
		}
		raw, e := os.ReadFile(name)
		if e != nil {
			continue
		}
		collection, e := opentype.ParseCollection(raw)
		if e != nil {
			if f, err := opentype.Parse(raw); err == nil {
				return f
			}
			continue
		}
		for i := 0; i < collection.NumFonts(); i++ {
			f, e := collection.Font(i)
			if e == nil {
				if idx, _ := f.GlyphIndex(nil, '中'); idx != 0 {
					return f
				}
			}
		}
	}
	return regularFont()
})

// TextFace returns a fresh face for a single renderer. The font data is shared.
func TextFace(size float64) font.Face {
	face, _ := opentype.NewFace(previewFont(), &opentype.FaceOptions{Size: size, DPI: 72})
	return face
}

func wrap(advance func(rune) (fixed.Int26_6, bool), text string, width, limit int) []string {
	var lines []string
	start := 0
	var used fixed.Int26_6
	for i, r := range text {
		adv, _ := advance(r)
		if r == '\n' || i > start && (used+adv).Ceil() > width {
			if len(lines) >= limit-1 {
				return nil
			}
			lines = append(lines, text[start:i])
			used = 0
			start = i
			if r == '\n' {
				start++
				continue
			}
		}
		used += adv
	}
	return append(lines, text[start:])
}

const wordSize = 32

// Anchors and ink travel between devices. Reserve one em for every glyph
// missing from the bundled font, regardless of which fonts are installed.
func wordAdvance(r rune) (fixed.Int26_6, bool) {
	f := regularFont()
	if idx, _ := f.GlyphIndex(nil, r); idx != 0 {
		advance, _ := f.GlyphAdvance(nil, idx, fixed.I(wordSize), font.HintingNone)
		return advance, true
	}
	return fixed.I(wordSize), false
}

func wordPages(text string) [][]string {
	const linesPerPage = 34
	var pages [][]string
	for section := range strings.SplitSeq(text, "\f") {
		if len(pages) == maxPages {
			return nil
		}
		lines := wrap(wordAdvance, section, 1090, (maxPages-len(pages))*linesPerPage)
		if lines == nil {
			return nil
		}
		for len(lines) > 0 {
			n := min(linesPerPage, len(lines))
			pages = append(pages, lines[:n])
			lines = lines[n:]
		}
	}
	return pages
}

func previewWord(ctx context.Context, text string, fallback font.Face, emit func(int, Page) error) error {
	pages := wordPages(text)
	if len(pages) == 0 {
		return ErrInvalid
	}
	regular, _ := opentype.NewFace(regularFont(), &opentype.FaceOptions{Size: wordSize, DPI: 72})
	defer regular.Close()
	const left, top, step = 105, 102, 48
	for n, lines := range pages {
		if err := ctx.Err(); err != nil {
			return err
		}
		p := Page{Image: image.NewRGBA(image.Rect(0, 0, 1320, 1866)), Count: len(pages), Text: strings.Join(lines, "\n")}
		draw.Draw(p.Image, p.Image.Bounds(), image.White, image.Point{}, draw.Src)
		units := 0
		for i, line := range lines {
			y := top + i*step
			dot := fixed.P(left, y+wordSize)
			start := units
			for _, r := range line {
				advance, bundled := wordAdvance(r)
				next := dot.X + advance
				face := regular
				if !bundled && fallback != nil {
					face = fallback
				}
				rect, mask, origin, _, ok := face.Glyph(dot, r)
				if !ok {
					rect, mask, origin, _, _ = regular.Glyph(dot, '�')
				}
				slot := image.Rect(dot.X.Ceil(), y, next.Ceil(), y+step)
				visible := rect.Intersect(slot)
				if !visible.Empty() {
					draw.DrawMask(p.Image, visible, image.Black, image.Point{}, mask, origin.Add(visible.Min.Sub(rect.Min)), draw.Over)
				}
				dot.X = next
				units += utf16.RuneLen(r)
			}
			if start < units {
				p.Lines = append(p.Lines, Line{start, units, image.Rect(left, y, dot.X.Ceil(), y+step)})
			}
			units++ // Newline between lines in Page.Text.
		}
		if err := emit(n+1, p); err != nil {
			return err
		}
	}
	return nil
}

// Render each page once. The caller can publish it immediately without
// retaining an entire deck of uncompressed images in memory.
func Preview(ctx context.Context, file *os.File, ext string, emit func(int, Page) error) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	info, err := file.Stat()
	if err != nil {
		return err
	}
	if info.Size() <= 0 || info.Size() > maxSourceBytes {
		return ErrInvalid
	}
	ext = strings.ToLower(ext)
	var read slideReader
	switch ext {
	case ".ppt", ".pptx":
		open := openSlides
		if ext == ".ppt" {
			open = openBinarySlides
		}
		read, err = open(ctx, file, info.Size())
		if err != nil {
			return err
		}
	case ".doc", ".docx":
		text, err := Read(ctx, file, ext)
		if err != nil {
			return err
		}
		fallback := TextFace(wordSize)
		defer fallback.Close()
		return previewWord(ctx, text, fallback, emit)
	default:
		return ErrInvalid
	}
	for n := 1; ; n++ {
		if e := ctx.Err(); e != nil {
			return e
		}
		s, e := read(n)
		if e != nil {
			return e
		}
		if s.Count < n || s.Count > maxPages || !(s.Width > 0 && s.Height > 0) || math.IsInf(max(s.Width, s.Height), 1) {
			return ErrInvalid
		}
		p, err := renderPreviewPage(ctx, s)
		if err != nil {
			return err
		}
		if err := emit(n, p); err != nil {
			return err
		}
		if n == s.Count {
			return nil
		}
	}
}

func renderPreviewPage(ctx context.Context, s SlidePage) (Page, error) {
	long := max(s.Width, s.Height)
	w := max(100, int(math.Round(s.Width/long*1866)))
	h := max(100, int(math.Round(s.Height/long*1866)))
	p := Page{Image: image.NewRGBA(image.Rect(0, 0, w, h)), Count: s.Count}
	draw.Draw(p.Image, p.Image.Bounds(), image.White, image.Point{}, draw.Src)
	var body strings.Builder
	units, imagePixels := 0, 0
	for i, shape := range s.Shapes {
		if err := ctx.Err(); err != nil {
			return Page{}, err
		}
		xCoord := func(v float64) int { return int(min(1, max(0, v)) * float64(w)) }
		yCoord := func(v float64) int { return int(min(1, max(0, v)) * float64(h)) }
		area := image.Rect(xCoord(shape.X), yCoord(shape.Y), xCoord(shape.X+shape.W), yCoord(shape.Y+shape.H)).Intersect(p.Image.Bounds())
		if area.Empty() {
			// Some legacy text placeholders have no usable layout rectangle.
			top := i * h / len(s.Shapes)
			area = image.Rect(w/16, top, w-w/16, max(top+1, (i+1)*h/len(s.Shapes)))
		}
		if len(shape.Image) > 0 {
			cfg, _, e := image.DecodeConfig(bytes.NewReader(shape.Image))
			if e == nil {
				if cfg.Width <= 0 || cfg.Height <= 0 || cfg.Width > 16384 || cfg.Height > 16384 || cfg.Width > (16<<20)/cfg.Height {
					return Page{}, ErrInvalid
				}
				imagePixels += cfg.Width * cfg.Height
				if imagePixels > 64<<20 {
					return Page{}, ErrInvalid
				}
				if img, _, e := image.Decode(bytes.NewReader(shape.Image)); e == nil {
					xdraw.ApproxBiLinear.Scale(p.Image, area, img, img.Bounds(), draw.Over, nil)
				}
			}
		}
		if shape.Text == "" {
			continue
		}
		if body.Len() > 0 {
			body.WriteByte('\n')
			units++
		}
		if body.Len()+len(shape.Text) > MaxText {
			return Page{}, ErrInvalid
		}
		size := min(48, max(10, area.Dy()*2/3))
		face := TextFace(float64(size))
		lines := wrap(face.GlyphAdvance, shape.Text, area.Dx(), 20000)
		for size > 8 && (lines == nil || len(lines)*(face.Metrics().Height.Ceil()+4) > area.Dy()) {
			face.Close()
			size = max(8, size*9/10)
			face = TextFace(float64(size))
			lines = wrap(face.GlyphAdvance, shape.Text, area.Dx(), 20000)
		}
		if lines == nil || len(p.Lines)+len(lines) > 20000 {
			face.Close()
			return Page{}, ErrInvalid
		}
		step := face.Metrics().Height.Ceil() + 4
		y := area.Min.Y
		d := font.Drawer{Dst: p.Image.SubImage(area).(*image.RGBA), Src: image.Black, Face: face}
		body.WriteString(shape.Text)
		for k, line := range lines {
			if k > 0 && len(shape.Text) > 0 && shape.Text[0] == '\n' {
				units++
				shape.Text = shape.Text[1:]
			}
			shape.Text = shape.Text[len(line):]
			start := units
			units += len(utf16.Encode([]rune(line)))
			if y >= area.Max.Y {
				continue
			}
			d.Dot = fixed.P(area.Min.X, y+face.Metrics().Ascent.Ceil())
			d.DrawString(line)
			box := image.Rect(area.Min.X, y, d.Dot.X.Ceil(), y+step).Intersect(area)
			if start < units && !box.Empty() {
				p.Lines = append(p.Lines, Line{start, units, box})
			}
			y += step
		}
		face.Close()
	}
	p.Text = body.String()
	return p, nil
}
