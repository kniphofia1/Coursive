package canvas

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"strings"
	"unicode/utf8"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

// ImportStudyAsset converts in a private temporary directory and publishes the entire asset set with one rename.
func (l *Service) ImportStudyAsset(ctx context.Context, id, name string, reader io.Reader) (StudyImport, error) {
	return l.importStudyAsset(ctx, id, name, reader, false)
}

func (l *Service) ImportStudyModule(ctx context.Context, id, name string, reader io.Reader) (StudyImport, error) {
	return l.importStudyAsset(ctx, id, name, reader, true)
}

// The name is a title and an extension, never a path. Files on a learner's disk
// may be called "Week 1: notes...pdf".
func validImportName(name string) bool {
	return name != "" && name != "." && name != ".." && !strings.ContainsAny(name, "/\\\x00")
}

func (l *Service) importStudyAsset(ctx context.Context, id, name string, reader io.Reader, paged bool) (StudyImport, error) {
	if !validImportName(name) {
		return StudyImport{}, ErrStudyInvalid
	}
	l.Entities.Lock()
	r, dir, e := l.StudyRoot(ctx, id)
	l.Entities.Unlock()
	if e != nil {
		return StudyImport{}, e
	}
	defer r.Close()
	// PDF uploads stay private. HTML and SVG travel inline on the card.
	// Only a deliberate placement from the shelf uses a shared original.
	if ext := strings.ToLower(path.Ext(name)); ext == ".pdf" || ext == ".html" || ext == ".svg" {
		return l.importStudyAssetAt(ctx, r, dir, name, reader, paged, nil)
	}
	return l.importMaterial(ctx, r, dir, name, reader)
}

// A draft records only newly published, private batches for rollback by its owning decision.
func (l *Service) importStudyAssetAt(ctx context.Context, r *os.Root, dir, name string, reader io.Reader, paged bool, created *[]string) (StudyImport, error) {
	var out StudyImport
	if !validImportName(name) {
		return out, ErrStudyInvalid
	}
	ext := strings.ToLower(filepath.Ext(name))
	kind := ""
	switch ext {
	case ".html", ".svg":
		card := StudyObject{ID: StudyID(), Layer: "main", Title: Sanitize(name, "素材"), W: 600, H: 420}
		return importWidget(card, ext[1:], LocalUploadReader{ctx, reader})
	case ".png", ".jpg", ".jpeg", ".webp", ".gif":
		kind = "image"
	case ".pdf":
		kind = "pdf"
	case ".txt", ".md", ".markdown", ".vtt", ".srt":
		kind = "text"
	case ".doc", ".docx", ".ppt", ".pptx":
		kind = "office"
	case ".mp4", ".mov", ".m4v", ".webm", ".mkv", ".m4a", ".wav", ".ogg", ".mp3":
		kind = "video"
	default:
		kind = "file"
		if len(ext) > 20 || strings.Trim(ext, ".abcdefghijklmnopqrstuvwxyz0123456789_+-") != "" || ext == "." {
			ext = ".bin"
		}
	}
	if kind == "office" || kind == "video" || kind == "file" {
		return l.importOriginal(ctx, r, dir, name, ext, kind, reader, created)
	}
	temp, e := os.MkdirTemp("", "coursive-study-import-")
	if e != nil {
		return out, e
	}
	defer os.RemoveAll(temp)
	scratch, e := vault.OpenExternalRoot(temp)
	if e != nil {
		return out, e
	}
	defer scratch.Close()
	input := "source" + ext
	source := filepath.Join(temp, input)
	f, e := vault.At(scratch).OpenFile(input, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if e != nil {
		return out, e
	}
	n, e := io.Copy(f, io.LimitReader(reader, StudyAssetLimit+1))
	ce := f.Close()
	if e == nil {
		e = ce
	}
	if e != nil {
		return out, e
	}
	if n > StudyAssetLimit {
		return out, ErrStudyLimit
	}
	if n == 0 {
		return out, fmt.Errorf("%w：空文件", ErrStudyInvalid)
	}
	object := StudyObject{ID: StudyID(), Type: kind, Layer: "main", W: 600, H: 440, Title: Sanitize(name, "素材")}
	switch kind {
	case "text":
		b, e := scratch.ReadFile(input)
		if e != nil {
			return out, e
		}
		if len(b) > 800000 {
			return out, ErrStudyLimit
		}
		if !utf8.Valid(b) {
			return out, fmt.Errorf("%w：文字文件须为 UTF-8", ErrStudyInvalid)
		}
		object.Text = string(b)
		if ext == ".md" || ext == ".markdown" || longReadingText(object.Text) {
			object.W, object.H = 600, 850
		}
		out.Objects = []StudyObject{object}
	case "pdf":
		if paged {
			page, e := l.renderPage(ctx, source, temp, 1)
			if e != nil {
				return out, e
			}
			if !vault.ValidSegment(page.File) {
				return out, ErrStudyInvalid
			}
			object.PageAspect = float64(page.Width) / float64(page.Height)
			object.Type = "pdfdoc"
			object.Path = page.File
			object.Text = page.Text
			object.Page = 1
			object.PageCount = page.Count
			object.TextBoxes = page.Boxes
			object.W = 600
			object.H = 600*float64(page.Height)/float64(page.Width) + 86
			out.Objects = []StudyObject{object}
			break
		}
		if e = l.renderPDF(ctx, source, temp); e != nil {
			return out, e
		}
		b, e := scratch.ReadFile("pages.json")
		if e != nil {
			return out, e
		}
		var pages []struct {
			File   string `json:"file"`
			Width  int    `json:"width"`
			Height int    `json:"height"`
			Text   string `json:"text"`
		}
		if e = json.Unmarshal(b, &pages); e != nil {
			return out, e
		}
		if len(pages) < 1 || len(pages) > 100 {
			return out, ErrStudyLimit
		}
		for i, p := range pages {
			if !vault.ValidSegment(p.File) || !strings.HasSuffix(p.File, ".png") ||
				p.Width < 1 || p.Height < 1 || int64(p.Width)*int64(p.Height) > 2100000 ||
				len(p.Text) > 800000 {
				return out, ErrStudyLimit
			}
			a := object
			a.ID = StudyID()
			a.Path = p.File
			a.Title = fmt.Sprintf("%s · %d", object.Title, i+1)
			a.W = 600
			a.H = 600 * float64(p.Height) / float64(p.Width)
			a.Text = p.Text
			a.Page = i + 1
			a.Y = float64(i) * (a.H + 50)
			out.Objects = append(out.Objects, a)
		}
	case "image":
		image, err := vault.OpenFile(scratch, input)
		if err != nil {
			return out, err
		}
		object.W, object.H = imageReadingSize(image)
		image.Close()
		object.Path = "source" + ext
		out.Objects = []StudyObject{object}
	}
	if e = CheckedStudyDir(r, dir+"/study-assets", true); e != nil {
		return out, e
	}
	batch := StudyID()
	stage := dir + "/study-assets/." + batch
	dest := dir + "/study-assets/" + batch
	if e = vault.At(r).Mkdir(stage, 0700); e != nil {
		return out, e
	}
	defer vault.At(r).RemoveAll(stage)
	entries, e := fs.ReadDir(scratch.FS(), ".")
	if e != nil {
		return out, e
	}
	var total int64
	for _, en := range entries {
		if !vault.ValidSegment(en.Name()) || !en.Type().IsRegular() {
			return out, ErrStudyInvalid
		}
		if en.Name() == "pages.json" || paged && kind == "pdf" && en.Name() != "source"+ext {
			continue
		}
		s, e := en.Info()
		if e != nil {
			return out, e
		}
		total += s.Size()
		if total > 400<<20 {
			return out, ErrStudyLimit
		}
		src, e := vault.OpenFile(scratch, en.Name())
		if e != nil {
			return out, e
		}
		dst, e := vault.At(r).OpenFile(stage+"/"+en.Name(), os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
		if e != nil {
			src.Close()
			return out, e
		}
		_, e = io.Copy(dst, src)
		src.Close()
		ce = dst.Close()
		if e == nil {
			e = ce
		}
		if e != nil {
			return out, e
		}
	}
	if e = ctx.Err(); e != nil {
		return out, e
	}
	if e = vault.At(r).Rename(stage, dest); e != nil {
		return out, e
	}
	if created != nil {
		*created = append(*created, dest)
	}
	for i := range out.Objects {
		if paged && kind == "pdf" {
			card := &out.Objects[i]
			if err := CheckedStudyDir(r, StudyPDFCacheDir(dir, dest+"/source"+ext), true); err != nil {
				return out, err
			}
			if created != nil {
				*created = append(*created, StudyPDFCacheDir(dir, dest+"/source"+ext))
			}
			b, err := scratch.ReadFile(card.Path)
			if err != nil {
				return out, err
			}
			card.Path = StudyPDFCacheDir(dir, dest+"/source"+ext) + "/" + card.Path
			if err = filecommit.PrivateBytes(r, card.Path, b); err != nil {
				return out, err
			}
		} else if out.Objects[i].Path != "" {
			out.Objects[i].Path = dest + "/" + out.Objects[i].Path
		}
		out.Objects[i].Source = dest + "/source" + ext
		out.Objects[i].DocumentID = batch
	}
	return out, nil
}
