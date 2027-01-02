package canvas

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"image/png"
	"io"
	"os"
	"path"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/office"
)

// One Office page is drawn at a time, which bounds memory on a phone.
var officeRenderer = make(chan struct{}, 1)

// officeHash identifies the bytes a page was drawn from. Shared originals can be
// edited or replaced in place, even at the same size and time.
func officeHash(ctx context.Context, f *os.File) (string, error) {
	info, err := f.Stat()
	if err != nil {
		return "", err
	}
	if info.Size() > StudyAssetLimit {
		return "", ErrStudyLimit
	}
	sum := sha256.New()
	if _, err = io.Copy(sum, LocalUploadReader{ctx, io.NewSectionReader(f, 0, info.Size())}); err != nil {
		return "", err
	}
	return hex.EncodeToString(sum.Sum(nil)), nil
}

func officePage(ctx context.Context, f *os.File, ext string, page int) (StudyPDFPage, office.Page, error) {
	select {
	case officeRenderer <- struct{}{}:
		defer func() { <-officeRenderer }()
	case <-ctx.Done():
		return StudyPDFPage{}, office.Page{}, ctx.Err()
	}
	p, err := office.RenderPage(ctx, f, ext, page)
	if ctx.Err() != nil {
		return StudyPDFPage{}, p, ctx.Err()
	}
	if err != nil {
		return StudyPDFPage{}, p, fmt.Errorf("%w：%w", ErrStudyInvalid, err)
	}
	size := p.Image.Bounds().Size()
	w, h := float64(size.X), float64(size.Y)
	out := StudyPDFPage{Width: size.X, Height: size.Y, Count: p.Count, Text: p.Text}
	for _, line := range p.Lines {
		r := line.Area
		out.Boxes = append(out.Boxes, StudyTextBox{
			Start: line.Start, End: line.End,
			X: float64(r.Min.X) / w, Y: float64(r.Min.Y) / h, W: float64(r.Dx()) / w, H: float64(r.Dy()) / h,
		})
	}
	out.NormalizeBoxes()
	return out, p, nil
}

// officePagePNG draws a page for the cache. The file must still be the one that
// was hashed once the page is finished.
func officePagePNG(ctx context.Context, f *os.File, ext string, page int) (StudyPDFPage, []byte, error) {
	before, err := f.Stat()
	if err != nil {
		return StudyPDFPage{}, nil, err
	}
	out, p, err := officePage(ctx, f, ext, page)
	if err != nil {
		return out, nil, err
	}
	after, err := f.Stat()
	if err != nil {
		return out, nil, err
	}
	if after.Size() != before.Size() || !after.ModTime().Equal(before.ModTime()) {
		return out, nil, ErrStudyConflict
	}
	var image bytes.Buffer
	err = png.Encode(&image, p.Image)
	return out, image.Bytes(), err
}

// officeCard shows an Office file page by page. A file whose first page cannot
// be drawn keeps its text on a card, and one that cannot be read is refused.
func officeCard(ctx context.Context, card *StudyObject, f *os.File) error {
	ext := strings.ToLower(path.Ext(card.Source))
	page, _, err := officePage(ctx, f, ext, 1)
	if err == nil {
		previewCard(card, page)
		return nil
	}
	if ctx.Err() != nil {
		return ctx.Err()
	}
	text, err := office.Read(ctx, f, ext)
	if err != nil {
		return fmt.Errorf("%w：%w", ErrStudyInvalid, err)
	}
	card.Type, card.Text, card.Generation = "text", text, "office-original"
	card.W, card.H = 380, 116
	return nil
}

func previewCard(c *StudyObject, p StudyPDFPage) {
	c.Type, c.Path = "pdfdoc", ""
	c.Page, c.PageCount, c.PageAspect = 1, p.Count, float64(p.Width)/float64(p.Height)
	c.Text, c.TextBoxes = p.Text, p.Boxes
	c.W = 600
	c.H = c.W/c.PageAspect + 86
}
