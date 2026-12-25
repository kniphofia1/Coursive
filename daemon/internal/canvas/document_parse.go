package canvas

import (
	"context"
	"io"
	"os"
	"path"
	"path/filepath"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/mineru"
)

// PDFOrigin describes a range on the original, independent of the editable
// Markdown and its ordinary, individually navigable source anchors.
type PDFOrigin struct {
	ObjectID   string `json:"objectId"`
	Source     string `json:"source"`
	First      int    `json:"first_page"`
	Last       int    `json:"last_page"`
	SpaceID    string `json:"spaceId,omitempty"`
	MaterialID string `json:"materialId,omitempty"`
	CanvasID   string `json:"canvasId,omitempty"`
}

func (a PDFOrigin) Valid() bool {
	return ValidStudyID(a.ObjectID) && len(a.Source) <= 1000 && strings.EqualFold(path.Ext(a.Source), ".pdf") &&
		path.Clean(a.Source) == a.Source && !strings.ContainsAny(a.Source, "\\:\x00") && !strings.HasPrefix(a.Source, "/") && !strings.HasPrefix(a.Source, "../") &&
		a.First > 0 && a.Last >= a.First && a.Last <= 5000
}

// CheckParseRange bounds a conversion job, independent of the page index
// stored on a saved card. A local-only job uses the standard limit.
func (a PDFOrigin) CheckParseRange(mode string) error {
	if !a.Valid() {
		return ErrStudyInvalid
	}
	limit := mineru.MaxPages
	switch mode {
	case "flash":
		limit = mineru.FlashMaxPages
	case "precise", "":
	default:
		return ErrStudyInvalid
	}
	if a.Last-a.First+1 > limit {
		return ErrStudyLimit
	}
	return nil
}

// Render from the checked original handle. The PDF cache, working copy,
// neighboring pages and handwritten overlays never become upload candidates.
func (l *Service) WithPDFPages(ctx context.Context, id string, a PDFOrigin, mode string, consume func(int, []byte) error) error {
	if err := a.CheckParseRange(mode); err != nil {
		return err
	}
	doc, e := l.StudyCanvas(ctx, id)
	if e != nil {
		return e
	}
	for _, c := range doc.Objects {
		if c.ID != a.ObjectID || c.Type != "pdfdoc" || c.Source != a.Source || c.PageCount < a.Last {
			continue
		}
		f, e := l.StudySource(ctx, id, c.Source)
		if e != nil {
			return e
		}
		defer f.Close()
		for page := a.First; page <= a.Last; page++ {
			if e := ctx.Err(); e != nil {
				return e
			}
			if _, e = f.Seek(0, 0); e != nil {
				return e
			}
			data, e := l.documentPNG(ctx, f, page)
			if e != nil {
				return e
			}
			if e = consume(page, data); e != nil {
				return e
			}
		}
		return nil
	}
	return ErrStudyInvalid
}

func (l *Service) documentPNG(ctx context.Context, f *os.File, page int) ([]byte, error) {
	dir, e := os.MkdirTemp("", "coursive-page-")
	if e != nil {
		return nil, e
	}
	defer os.RemoveAll(dir)
	p, e := l.renderPage(ctx, "", dir, page, f)
	if e != nil {
		return nil, e
	}
	if p.File != filepath.Base(p.File) || filepath.Ext(p.File) != ".png" {
		return nil, ErrStudyInvalid
	}
	image, e := os.Open(filepath.Join(dir, p.File))
	if e != nil {
		return nil, e
	}
	defer image.Close()
	data, e := io.ReadAll(io.LimitReader(image, 8<<20+1))
	if e != nil {
		return nil, e
	}
	if len(data) > 8<<20 {
		return nil, ErrStudyLimit
	}
	if len(data) < 8 || string(data[:8]) != "\x89PNG\r\n\x1a\n" {
		return nil, ErrStudyInvalid
	}
	return data, nil
}
