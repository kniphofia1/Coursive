package library

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
)

// PDFProvider writes either the import manifest (page zero) or one rendered page.
type PDFProvider interface {
	Render(ctx context.Context, source, output string, page int) error
}

func (l *Library) renderPDF(ctx context.Context, source, output string) error {
	if l.PDF == nil {
		return renderStudyPDF(ctx, source, output)
	}
	return l.PDF.Render(ctx, source, output, 0)
}

func (l *Library) renderPage(ctx context.Context, source, output string, page int, files ...*os.File) (StudyPDFPage, error) {
	var result StudyPDFPage
	if l.PDF == nil {
		result, err := renderStudyPage(ctx, source, output, page, files...)
		result.normalizeBoxes()
		return result, err
	}
	if page < 1 || page > 5000 {
		return result, ErrStudyInvalid
	}
	if len(files) > 0 {
		var err error
		source, err = stageStudyPDF(files[0], output, StudyAssetLimit)
		if err != nil {
			return result, err
		}
	}
	if err := l.PDF.Render(ctx, source, output, page); err != nil {
		return result, err
	}
	b, err := os.ReadFile(filepath.Join(output, "page.json"))
	if err != nil {
		return result, err
	}
	err = json.Unmarshal(b, &result)
	result.normalizeBoxes()
	return result, err
}
