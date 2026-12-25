package canvas

import (
	"context"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"strings"
	"unicode/utf8"

	"github.com/walkerkiller/coursive/daemon/internal/office"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

func (l *Service) PlaceFolderMaterial(ctx context.Context, id, rel string) (StudyImport, error) {
	if !ValidMaterialPath(rel, false) {
		return StudyImport{}, ErrStudyInvalid
	}
	g := l.Native.Snapshot()
	b, ok := g.Canvases[id]
	if !ok {
		return StudyImport{}, os.ErrNotExist
	}
	s := g.Spaces[b.SpaceID]
	m, e := l.RegisterMaterial(ctx, s, "materials/"+rel)
	if e != nil {
		return StudyImport{}, e
	}
	return l.materialCard(ctx, b, m, path.Base(rel))
}

func (l *Service) materialCard(ctx context.Context, b spaces.Canvas, m spaces.Material, name string) (StudyImport, error) {
	var out StudyImport
	g := l.Native.Snapshot()
	s := g.Spaces[b.SpaceID]
	root, e := os.OpenRoot(l.Root)
	if e != nil {
		return out, e
	}
	defer root.Close()
	f, e := g.OpenMaterial(root, b.ID, m.Path)
	if e != nil {
		return out, e
	}
	defer f.Close()
	card := StudyObject{ID: StudyID(), DocumentID: m.ID, Layer: "main", Title: Sanitize(name, "素材"), Path: m.Path, Source: m.Path, W: 600, H: 400}
	ext := strings.ToLower(path.Ext(name))
	switch ext {
	case ".html", ".svg":
		return importWidget(card, ext[1:], LocalUploadReader{ctx, f})
	case ".mp4", ".mov", ".m4v", ".webm", ".mkv", ".m4a", ".wav", ".ogg", ".mp3":
		card.Type = "video"
	case ".png", ".jpg", ".jpeg", ".webp", ".gif":
		card.Type = "image"
		card.W, card.H = ImageReadingSize(l.Abs(s.Dir() + "/" + m.Path))
	case ".pdf":
		temp, err := os.MkdirTemp("", "coursive-preview-")
		if err != nil {
			return out, err
		}
		defer os.RemoveAll(temp)
		page, err := l.renderPage(ctx, l.Abs(s.Dir()+"/"+m.Path), temp, 1, f)
		if err != nil {
			return out, err
		}
		if page.Width < 1 || page.Height < 1 || page.Count < 1 {
			return out, ErrStudyInvalid
		}
		card.Type, card.Path, card.Text = "pdfdoc", "", page.Text
		card.Page, card.PageCount, card.TextBoxes = 1, page.Count, page.Boxes
		card.PageAspect = float64(page.Width) / float64(page.Height)
		card.H = 600/card.PageAspect + 86
	case ".md", ".markdown", ".srt", ".txt", ".vtt":
		data, err := io.ReadAll(io.LimitReader(f, 800001))
		if err != nil {
			return out, err
		}
		if len(data) > 800000 {
			return out, ErrStudyLimit
		}
		if !utf8.Valid(data) {
			return out, ErrStudyInvalid
		}
		card.Type, card.Text, card.Path = "text", string(data), ""
		if ext == ".md" || ext == ".markdown" || longReadingText(card.Text) {
			card.H = 850
		}
	case ".doc", ".docx", ".ppt", ".pptx":
		text, err := office.Read(ctx, f, ext)
		if err != nil {
			return out, fmt.Errorf("%w：%w", ErrStudyInvalid, err)
		}
		card.Type, card.Text, card.Generation = "text", text, "office-original"
		card.W, card.H = 380, 116
	default:
		card.Type, card.Generation = "text", "file-original"
		card.W, card.H = 380, 116
	}
	out.Objects = []StudyObject{card}
	return out, nil
}

// Stage incoming bytes without holding the canvas lock. The private staging
// file is either adopted or removed after verifying a matching original.
func (l *Service) importMaterial(ctx context.Context, root *os.Root, dir, name string, reader io.Reader) (StudyImport, error) {
	var out StudyImport
	var board spaces.Canvas
	if e := spaces.Read(root, dir+"/canvas.json", &board); e != nil {
		return out, e
	}
	s := l.Native.Snapshot().Spaces[board.SpaceID]
	if !ValidMaterialPath(name, false) || path.Base(name) != name {
		return out, ErrStudyInvalid
	}
	stage := s.Dir() + "/.incoming/" + StudyID()
	dest, err := vault.Directory(root, stage, true)
	if err != nil {
		return out, err
	}
	defer vault.At(root).RemoveAll(stage)
	defer dest.Close()
	f, err := vault.At(dest).OpenFile("original", os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return out, err
	}
	limit := StudyUploadLimit(name)
	n, err := io.Copy(f, io.LimitReader(LocalUploadReader{ctx, reader}, limit+1))
	if err == nil {
		err = f.Sync()
	}
	if err = errors.Join(err, f.Close()); err != nil {
		return out, err
	}
	if n > limit {
		return out, ErrStudyLimit
	}
	if n == 0 {
		return out, ErrStudyInvalid
	}
	m, err := l.Native.AdoptMaterial(ctx, root, s.ID, stage+"/original", name, "")
	if errors.Is(err, spaces.ErrChanged) {
		return out, ErrStudyConflict
	}
	if err != nil {
		return out, err
	}
	return l.materialCard(ctx, board, m, name)
}
