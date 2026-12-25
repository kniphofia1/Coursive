package canvas

import (
	"bufio"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path"
	"strings"
	"unicode/utf16"
	"unicode/utf8"
)

type MaterialPassage struct {
	Path        string `json:"path"`
	Text        string `json:"text"`
	Offset      int    `json:"offset"`
	End         int    `json:"end"`
	NextOffset  int    `json:"next_offset,omitempty"`
	Fingerprint string `json:"fingerprint"`
}

// Read just the requested UTF-16 range. For a PDF, use its verified, content-keyed
// Markdown cache. Reading evidence never starts an upload or parser.
func (l *Service) MaterialPassage(ctx context.Context, id, rel string, offset, limit int, parser MaterialParser) (MaterialPassage, error) {
	return l.materialPassage(ctx, id, rel, offset, limit, parser, 3000)
}

var ErrMaterialEvidenceStale = errors.New("原件与保存的引用不符")

// VerifyMaterialPassage authenticates the entire saved range, then returns a bounded preview.
func (l *Service) VerifyMaterialPassage(ctx context.Context, id, rel string, offset, limit int, parser MaterialParser, fingerprint string) (MaterialPassage, error) {
	if len(fingerprint) != sha256.Size*2 {
		return MaterialPassage{}, ErrStudyInvalid
	}
	if _, err := hex.DecodeString(fingerprint); err != nil {
		return MaterialPassage{}, ErrStudyInvalid
	}
	if offset < 0 || offset > 1000000 || limit < 1 || !ValidMaterialPath(rel, false) || (!strings.EqualFold(path.Ext(rel), ".pdf") && !plainMaterial(rel)) {
		return MaterialPassage{}, ErrStudyInvalid
	}
	if limit > 1000000 {
		return MaterialPassage{}, ErrStudyLimit
	}
	out, err := l.materialPassage(ctx, id, rel, offset, limit, parser, 1000000)
	if errors.Is(err, ErrStudyInvalid) {
		return MaterialPassage{}, ErrMaterialEvidenceStale
	}
	if err != nil {
		return out, err
	}
	if out.End != offset+limit || out.Fingerprint != fingerprint {
		return MaterialPassage{}, ErrMaterialEvidenceStale
	}
	if limit > 3000 {
		units := 0
		for i, ch := range out.Text {
			units += utf16.RuneLen(ch)
			if units > 3000 {
				out.Text = out.Text[:i]
				break
			}
		}
	}
	return out, nil
}

func (l *Service) materialPassage(ctx context.Context, id, rel string, offset, limit int, parser MaterialParser, maxUnits int) (MaterialPassage, error) {
	out := MaterialPassage{Path: rel, Offset: offset}
	if !ValidMaterialPath(rel, false) || offset < 0 || offset > 1000000 || limit < 1 || limit > maxUnits {
		return out, ErrStudyInvalid
	}
	l.Entities.Lock()
	folder, _, err := l.OpenCanvasFolderRoot(ctx, id, false)
	l.Entities.Unlock()
	if err != nil {
		return out, err
	}
	defer folder.Close()
	f, err := openRegularPath(folder, rel)
	if err != nil {
		return out, err
	}
	defer f.Close()
	version := ""
	if strings.EqualFold(path.Ext(rel), ".pdf") {
		if parser == nil {
			return out, ErrCoursewareUnparsed
		}
		settings := parser.Status()
		stamp, err := statMaterial(f)
		if err != nil {
			return out, err
		}
		if stamp.info.Size() > settings.MaxBytes {
			return out, ErrStudyLimit
		}
		key, err := l.passageParseKey(ctx, f, path.Base(rel), settings, stamp)
		if err != nil {
			return out, err
		}
		root, err := os.OpenRoot(l.Root)
		if err != nil {
			return out, err
		}
		defer root.Close()
		cachePath := path.Join(path.Dir(l.Rel(folder.Name())), ".coursive/mineru", key)
		cache, err := OpenMaterialDirectory(root, cachePath)
		if errors.Is(err, os.ErrNotExist) {
			return out, ErrCoursewareUnparsed
		}
		if err != nil {
			return out, err
		}
		defer cache.Close()
		var receipt ParseInfo
		if err = readMaterialReceipt(cache, "parse.json", &receipt); err != nil {
			if errors.Is(err, os.ErrNotExist) {
				return out, ErrCoursewareUnparsed
			}
			return out, err
		}
		if receipt.State != "done" || receipt.MD != cachePath+"/full.md" {
			return out, ErrStudyConflict
		}
		version = key + "\x00"
		f, err = openRegularPath(cache, "full.md")
		if errors.Is(err, os.ErrNotExist) {
			return out, ErrCoursewareUnparsed
		}
		if err != nil {
			return out, err
		}
		defer f.Close()
	} else if !plainMaterial(rel) {
		return out, ErrStudyInvalid
	}
	reader := bufio.NewReader(f)
	pos := 0
	var part strings.Builder
	for {
		if err := ctx.Err(); err != nil {
			return out, err
		}
		ch, n, err := reader.ReadRune()
		if err == io.EOF {
			if pos < offset {
				return out, ErrStudyInvalid
			}
			break
		}
		if err != nil {
			return out, err
		}
		if ch == utf8.RuneError && n == 1 {
			return out, ErrStudyInvalid
		}
		width := utf16.RuneLen(ch)
		if pos < offset && pos+width > offset {
			return out, ErrStudyInvalid
		}
		if pos >= offset {
			if pos-offset+width > limit {
				if part.Len() == 0 {
					return out, ErrStudyInvalid
				}
				out.NextOffset = pos
				break
			}
			part.WriteRune(ch)
		}
		pos += width
	}
	out.End = pos
	out.Text = part.String()
	out.Fingerprint = fmt.Sprintf("%x", sha256.Sum256([]byte(fmt.Sprintf("%s\x00%d\x00%s", version+rel, offset, out.Text))))
	return out, nil
}
