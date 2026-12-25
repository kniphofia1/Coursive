package server

import (
	"bytes"
	"context"
	"image"
	"image/color"
	"image/draw"
	_ "image/jpeg"
	"image/png"
	"io"
	"math"
	"net/http"
	"os"
	"strings"
	"sync"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
	xdraw "golang.org/x/image/draw"
	"golang.org/x/image/font"
	"golang.org/x/image/font/basicfont"
	"golang.org/x/image/font/opentype"
	"golang.org/x/image/math/f64"
	"golang.org/x/image/math/fixed"
	"golang.org/x/image/vector"
	_ "golang.org/x/image/webp"
)

var deskFont = sync.OnceValue(func() *opentype.Font {
	for _, file := range []string{"/System/Library/Fonts/PingFang.ttc", "/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc", "C:/Windows/Fonts/msyh.ttc"} {
		b, e := os.ReadFile(file)
		if e != nil {
			continue
		}
		collection, e := opentype.ParseCollection(b)
		if e != nil {
			continue
		}
		f, e := collection.Font(0)
		if e == nil {
			return f
		}
	}
	return nil
})

func deskTextFace(size float64) font.Face {
	if f := deskFont(); f != nil {
		face, e := opentype.NewFace(f, &opentype.FaceOptions{Size: size, DPI: 72})
		if e == nil {
			return face
		}
	}
	return basicfont.Face7x13
}
func drawDeskText(dst *image.RGBA, area image.Rectangle, body string, size float64) {
	if area.Empty() {
		return
	}
	face := deskTextFace(size)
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
func (s *Server) deskCardImage(ctx context.Context, g deskGrant, c board.StudyObject) (image.Image, error) {
	rel := c.Path
	if c.Type == "pdfdoc" && c.Source != "" {
		load := s.Lib.StudyPDFPage
		if g.Kind == "notebook" {
			load = s.Lib.NotebookPDFPage
		}
		p, e := load(ctx, g.ID, c.Source, max(1, c.Page))
		if e != nil {
			return nil, e
		}
		rel = p.File
	}
	if rel == "" {
		return nil, nil
	}
	f, e := s.Lib.Boards.StudySource(ctx, g.ID, rel)
	if e != nil {
		return nil, e
	}
	defer f.Close()
	cfg, _, e := image.DecodeConfig(f)
	if e != nil {
		return nil, e
	}
	if cfg.Width < 1 || cfg.Height < 1 || int64(cfg.Width)*int64(cfg.Height) > 32<<20 {
		return nil, board.ErrStudyLimit
	}
	if _, e = f.Seek(0, 0); e != nil {
		return nil, e
	}
	im, _, e := image.Decode(io.LimitReader(f, 64<<20))
	return im, e
}

// Clip before rasterizing so drawing cost is bounded by the viewport.
func deskLine(dst *image.RGBA, x, y, endX, endY float64, col color.RGBA) {
	dx, dy := endX-x, endY-y
	lo, hi := 0., 1.
	for _, edge := range [][2]float64{{-dx, x}, {dx, float64(dst.Bounds().Dx()-1) - x}, {-dy, y}, {dy, float64(dst.Bounds().Dy()-1) - y}} {
		p, q := edge[0], edge[1]
		if p == 0 {
			if q < 0 {
				return
			}
			continue
		}
		t := q / p
		if p < 0 {
			lo = max(lo, t)
		} else {
			hi = min(hi, t)
		}
		if lo > hi {
			return
		}
	}
	steps := max(1, int(math.Ceil(max(math.Abs(dx), math.Abs(dy))*(hi-lo))))
	for i := 0; i <= steps; i++ {
		t := lo + (hi-lo)*float64(i)/float64(steps)
		dst.SetRGBA(int(math.Round(x+dx*t)), int(math.Round(y+dy*t)), col)
	}
}
func validDeskRect(rect []float64) bool {
	if len(rect) != 4 || rect[2] <= 0 || rect[3] <= 0 {
		return false
	}
	for _, n := range []float64{rect[0], rect[1], rect[0] + rect[2], rect[1] + rect[3]} {
		if math.IsNaN(n) || math.IsInf(n, 0) {
			return false
		}
	}
	return true
}

func (s *Server) clippedDeskRegion(ctx context.Context, g deskGrant, camera board.StudyCamera, rect []float64) ([]float64, error) {
	view, ok, err := s.St.DeskViewport(ctx, s.canvasForDesk(g.Kind, g.ID))
	if err != nil {
		return nil, err
	}
	if !ok {
		// A canvas created headlessly has no device window yet.
		z := camera.Z
		if z <= 0 {
			z = 1
		}
		view = [4]float64{-camera.X / z, -camera.Y / z, 1024 / z, 768 / z}
	}
	x, y := max(view[0], rect[0]), max(view[1], rect[1])
	w := min(view[0]+view[2], rect[0]+rect[2]) - x
	h := min(view[1]+view[3], rect[1]+rect[3]) - y
	if w <= 0 || h <= 0 {
		return nil, badRequest("取图区域在该画布视口之外")
	}
	return []float64{x, y, w, h}, nil
}

func (s *Server) readDeskRegion(w http.ResponseWriter, r *http.Request, ctx context.Context, g deskGrant) (any, error) {
	var q struct {
		Card   string    `json:"card_id"`
		Region []float64 `json:"region"`
	}
	if e := deskBody(w, r, &q); e != nil {
		return nil, e
	}
	if (q.Card != "") == (len(q.Region) > 0) {
		return nil, board.ErrStudyInvalid
	}
	doc, e := s.Lib.Boards.StudyCanvas(ctx, g.ID)
	if e != nil {
		return nil, e
	}
	v := visibleDesk(doc)
	rect := q.Region
	if q.Card != "" {
		c, ok := v.cards[q.Card]
		if !ok {
			return nil, apiError{404, "可见卡片不存在"}
		}
		rect = []float64{c.X, c.Y, c.W, c.H}
	}
	if !validDeskRect(rect) || rect[2] > 100000 || rect[3] > 100000 {
		return nil, board.ErrStudyInvalid
	}
	if q.Card == "" {
		rect, e = s.clippedDeskRegion(ctx, g, doc.Camera, rect)
		if e != nil {
			return nil, e
		}
	}
	scale := min(2, 1024/max(rect[2], rect[3]))
	width := max(1, int(math.Ceil(rect[2]*scale)))
	height := max(1, int(math.Ceil(rect[3]*scale)))
	dst := image.NewRGBA(image.Rect(0, 0, width, height))
	draw.Draw(dst, dst.Bounds(), image.NewUniform(color.RGBA{245, 245, 242, 255}), image.Point{}, draw.Src)
	px := func(x float64) float64 { return (x - rect[0]) * scale }
	py := func(y float64) float64 { return (y - rect[1]) * scale }
	for _, e := range doc.Connections {
		a, ok := v.cards[e.From]
		b, linked := v.cards[e.To]
		if ok && linked {
			deskLine(dst, px(a.X+a.W/2), py(a.Y+a.H/2), px(b.X+b.W/2), py(b.Y+b.H/2), color.RGBA{100, 108, 116, 255})
		}
	}
	pixels := 0
	for _, c := range doc.Objects {
		if err := ctx.Err(); err != nil {
			return nil, err
		}
		if !v.layers[c.Layer] {
			continue
		}
		cx, cy := px(c.X+c.W/2), py(c.Y+c.H/2)
		rad := math.Hypot(c.W, c.H) * scale / 2
		if cx+rad < 0 || cy+rad < 0 || cx-rad > float64(width) || cy-rad > float64(height) {
			continue
		}
		factor := min(scale, 1200/max(c.W, c.H))
		cw, ch := max(1, int(c.W*factor)), max(1, int(c.H*factor))
		pixels += cw * ch
		if pixels > 64<<20 {
			return nil, board.ErrStudyLimit
		}
		card := image.NewRGBA(image.Rect(0, 0, cw, ch))
		draw.Draw(card, card.Bounds(), image.White, image.Point{}, draw.Src)
		title := c.Title
		if c.HeaderTitle != "" {
			title = c.HeaderTitle
		}
		titleHeight := min(ch, max(15, int(28*factor)))
		drawDeskText(card, image.Rect(3, 0, cw-2, titleHeight), title, max(8, 14*factor))
		content := image.Rect(3, titleHeight, cw-2, ch-2)
		if !c.Collapsed && !content.Empty() {
			switch c.Type {
			case "pdf", "pdfdoc", "image":
				im, e := s.deskCardImage(ctx, g, c)
				if e != nil {
					return nil, e
				}
				if im != nil {
					xdraw.ApproxBiLinear.Scale(card, content, im, im.Bounds(), draw.Src, nil)
				}
			default:
				body := c.Text
				for _, b := range c.Blocks {
					body += "\n" + b.Text
				}
				drawDeskText(card, content, body, max(8, 14*factor))
			}
		}
		angle := c.Rotation + float64(c.QuarterTurns)*math.Pi/2
		sn, cs := math.Sincos(angle)
		sx, sy := c.W*scale/float64(cw), c.H*scale/float64(ch)
		a, b, dd, ee := cs*sx, -sn*sy, sn*sx, cs*sy
		transform := f64.Aff3{a, b, cx - (a*float64(cw)+b*float64(ch))/2, dd, ee, cy - (dd*float64(cw)+ee*float64(ch))/2}
		xdraw.ApproxBiLinear.Transform(dst, transform, card, card.Bounds(), draw.Over, nil)
	}
	for _, stroke := range doc.Strokes {
		if !v.stroke(stroke) {
			continue
		}
		col := color.NRGBA{uint8(stroke.Color >> 16), uint8(stroke.Color >> 8), uint8(stroke.Color), uint8(stroke.Color >> 24)}
		if col.A == 0 {
			col.A = 255
		}
		radius := min(128, max(0.75, stroke.Width*scale/2))
		if stroke.Tool == "highlighter" && col.A > 100 {
			col.A = 100
		}
		left, top, right, bottom := float64(width), float64(height), 0., 0.
		for _, point := range stroke.Points {
			x, y := px(point[0]), py(point[1])
			left = min(left, x-radius-1)
			right = max(right, x+radius+1)
			top = min(top, y-radius-1)
			bottom = max(bottom, y+radius+1)
		}
		area := image.Rect(int(max(0, math.Floor(left))), int(max(0, math.Floor(top))), int(min(float64(width), math.Ceil(right))), int(min(float64(height), math.Ceil(bottom)))).Intersect(dst.Bounds())
		if area.Empty() {
			continue
		}
		pixels += area.Dx() * area.Dy()
		if pixels > 64<<20 {
			return nil, board.ErrStudyLimit
		}
		var ras *vector.Rasterizer
		for i, p := range stroke.Points {
			prev := stroke.Points[max(0, i-1)]
			x, y, xx, yy := px(prev[0]), py(prev[1]), px(p[0]), py(p[1])
			if max(x, xx) < -radius || min(x, xx) > float64(width)+radius || max(y, yy) < -radius || min(y, yy) > float64(height)+radius {
				continue
			}
			if ras == nil {
				ras = vector.NewRasterizer(area.Dx(), area.Dy())
			}
			x -= float64(area.Min.X)
			xx -= float64(area.Min.X)
			y -= float64(area.Min.Y)
			yy -= float64(area.Min.Y)
			dx, dy := xx-x, yy-y
			ll := math.Hypot(dx, dy)
			if ll < 0.01 {
				xx += radius
				dx = radius
				ll = radius
			}
			nx, ny := -dy*radius/ll, dx*radius/ll
			ras.MoveTo(float32(x+nx), float32(y+ny))
			ras.LineTo(float32(xx+nx), float32(yy+ny))
			ras.LineTo(float32(xx-nx), float32(yy-ny))
			ras.LineTo(float32(x-nx), float32(y-ny))
			ras.ClosePath()
		}
		if ras != nil {
			ras.Draw(dst, area, image.NewUniform(col), image.Point{})
		}
	}
	var pngBytes bytes.Buffer
	if e = png.Encode(&pngBytes, dst); e != nil {
		return nil, e
	}
	return map[string]any{"mimeType": "image/png", "data": pngBytes.Bytes(), "width": width, "height": height, "region": rect, "base": doc.BaseHash}, nil
}
