package canvas

import (
	"bytes"
	"context"
	"image"
	"image/color"
	"image/draw"
	"image/png"
	"io"
	"math"
	"path"
	"strings"
	"unicode/utf16"

	"github.com/walkerkiller/coursive/daemon/internal/office"
	xdraw "golang.org/x/image/draw"
	"golang.org/x/image/font"
	"golang.org/x/image/math/fixed"
)

// PagedDocument reports whether cards show the file page by page.
func PagedDocument(name string) bool {
	ext := path.Ext(name)
	return office.Supported(ext) || strings.EqualFold(ext, ".pdf")
}

// RenderSlidePage draws the text and pictures of one slide at their positions.
// Shapes, charts, tables and themes are left out.
func RenderSlidePage(ctx context.Context, file io.ReaderAt, size int64, page int, binary bool) (PDFPreview, error) {
	var out PDFPreview
	read := office.ReadSlidePage
	if binary {
		read = office.ReadBinarySlidePage
	}
	s, e := read(ctx, file, size, page)
	if e != nil {
		return out, ErrStudyInvalid
	}
	scale := 1280 / max(s.Width, s.Height)
	out.Page, out.Count, out.Width, out.Height = page, s.Count, max(1, int(math.Round(s.Width*scale))), max(1, int(math.Round(s.Height*scale)))
	im := image.NewRGBA(image.Rect(0, 0, out.Width, out.Height))
	draw.Draw(im, im.Bounds(), image.White, image.Point{}, draw.Src)
	var text strings.Builder
	end := 0
	for _, shape := range s.Shapes {
		x, y := max(0, min(1, shape.X)), max(0, min(1, shape.Y))
		right, bottom := max(x, min(1, shape.X+shape.W)), max(y, min(1, shape.Y+shape.H))
		area := image.Rect(int(x*float64(out.Width)), int(y*float64(out.Height)), int(right*float64(out.Width)), int(bottom*float64(out.Height)))
		if len(shape.Image) > 0 && !area.Empty() {
			cfg, _, e := image.DecodeConfig(bytes.NewReader(shape.Image))
			if e == nil && cfg.Width > 0 && cfg.Height > 0 && int64(cfg.Width)*int64(cfg.Height) <= 16<<20 {
				img, _, e := image.Decode(bytes.NewReader(shape.Image))
				if e == nil {
					xdraw.ApproxBiLinear.Scale(im, area, img, img.Bounds(), draw.Over, nil)
				}
			}
		}
		if shape.Text != "" {
			if text.Len()+len(shape.Text) > 800000 {
				return out, ErrStudyLimit
			}
			if text.Len() > 0 {
				text.WriteByte('\n')
				end++
			}
			start := end
			end += len(utf16.Encode([]rune(shape.Text)))
			text.WriteString(shape.Text)
			if !area.Empty() {
				out.Boxes = append(out.Boxes, StudyTextBox{Start: start, End: end, X: x, Y: y, W: right - x, H: bottom - y})
				DrawText(im, area, shape.Text, min(36, max(12, float64(area.Dy())/4)))
			}
		}
	}
	out.Text = text.String()
	var buf bytes.Buffer
	if e = png.Encode(&buf, im); e != nil {
		return out, e
	}
	out.PNG = buf.Bytes()
	return out, nil
}

// DrawText wraps body inside area and drops the lines that do not fit.
func DrawText(dst *image.RGBA, area image.Rectangle, body string, size float64) {
	if area.Empty() {
		return
	}
	face := office.TextFace(size)
	defer face.Close()
	d := font.Drawer{Dst: dst.SubImage(area).(*image.RGBA), Src: image.NewUniform(color.RGBA{30, 34, 38, 255}), Face: face}
	step := face.Metrics().Height.Ceil() + 2
	x, y := area.Min.X, area.Min.Y+face.Metrics().Ascent.Ceil()
	var line strings.Builder
	flush := func() {
		d.Dot = fixed.P(area.Min.X, y)
		d.DrawString(line.String())
		line.Reset()
		y += step
		x = area.Min.X
	}
	for _, v := range body {
		if v == '\n' {
			flush()
			if y > area.Max.Y {
				break
			}
			continue
		}
		adv, _ := face.GlyphAdvance(v)
		if x+adv.Ceil() > area.Max.X && line.Len() > 0 {
			flush()
		}
		if y > area.Max.Y {
			break
		}
		line.WriteRune(v)
		x += adv.Ceil()
	}
	if y <= area.Max.Y {
		flush()
	}
}
