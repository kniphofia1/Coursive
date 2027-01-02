package canvas

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"image/png"
	"io"
	"os"
	"path"
	"strconv"

	"github.com/walkerkiller/coursive/daemon/internal/office"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

// Bound concurrent conversions on mobile. Hits don't wait for another deck.
var officeRenderer = make(chan struct{}, 1)

func officePreview(ctx context.Context, root *os.Root, dir, source string, f *os.File, page int) (StudyPDFPage, error) {
	var result StudyPDFPage
	info, err := f.Stat()
	if err != nil {
		return result, err
	}
	if info.Size() > StudyAssetLimit {
		return result, ErrStudyLimit
	}
	// Shared originals can be edited or replaced in place, even at the same
	// size and timestamp. Hash the checked handle without moving its offset.
	sum := sha256.New()
	if _, err = io.Copy(sum, LocalUploadReader{ctx, io.NewSectionReader(f, 0, info.Size())}); err != nil {
		return result, err
	}
	hash := hex.EncodeToString(sum.Sum(nil))
	cache := StudyPDFCacheDir(dir, source)
	if err := CheckedStudyDir(root, cache, false); err != nil && !errors.Is(err, os.ErrNotExist) {
		return result, err
	}
	if p, ok := cachedPage(ctx, root, cache, page, hash); ok {
		return p, nil
	}
	select {
	case officeRenderer <- struct{}{}:
		defer func() { <-officeRenderer }()
	case <-ctx.Done():
		return result, ctx.Err()
	}
	if p, ok := cachedPage(ctx, root, cache, page, hash); ok {
		return p, nil
	}

	// Publish a complete set together. A cancelled or malformed document must
	// never make an earlier page of a partial conversion look like a cache hit.
	parent, err := vault.Directory(root, path.Dir(cache), true)
	if err != nil {
		return result, err
	}
	defer parent.Close()
	stage := "." + StudyID()
	if err = vault.At(parent).Mkdir(stage, 0700); err != nil {
		return result, err
	}
	defer vault.At(parent).RemoveAll(stage)
	dest, err := vault.Directory(parent, stage, false)
	if err != nil {
		return result, err
	}
	result, err = renderOffice(ctx, dest, cache, hash, f, path.Ext(source), page)
	dest.Close()
	if err != nil {
		return result, err
	}
	current, err := f.Stat()
	if err != nil {
		return result, err
	}
	if current.Size() != info.Size() || !current.ModTime().Equal(info.ModTime()) {
		return result, ErrStudyConflict
	}
	if err = ctx.Err(); err != nil {
		return result, err
	}
	name, old := path.Base(cache), "."+StudyID()
	if err = vault.At(parent).Rename(name, old); errors.Is(err, os.ErrNotExist) {
		return result, vault.At(parent).Rename(stage, name)
	} else if err != nil {
		return result, err
	}
	if err = vault.At(parent).Rename(stage, name); err != nil {
		return result, errors.Join(err, vault.At(parent).Rename(old, name))
	}
	return result, vault.At(parent).RemoveAll(old)
}

func renderOffice(ctx context.Context, dest *os.Root, cache, hash string, f *os.File, ext string, page int) (StudyPDFPage, error) {
	var result StudyPDFPage
	file, err := vault.At(dest).OpenFile("preview.pdf", os.O_CREATE|os.O_WRONLY|os.O_EXCL, 0600)
	if err != nil {
		return result, err
	}
	pdf := office.NewPDF(file)
	remaining := StudyAssetLimit
	err = office.Preview(ctx, f, ext, func(n int, p office.Page) error {
		if page > p.Count {
			return ErrStudyInvalid
		}
		if err := pdf.Add(p); err != nil {
			return err
		}
		base := "page-" + strconv.Itoa(n)
		filename := pagePNG(base, hash)
		w, h := p.Image.Bounds().Dx(), p.Image.Bounds().Dy()
		out := StudyPDFPage{File: cache + "/" + filename, Width: w, Height: h, Count: p.Count, Text: p.Text}
		for _, line := range p.Lines {
			r := line.Area
			out.Boxes = append(out.Boxes, StudyTextBox{
				Start: line.Start, End: line.End,
				X: float64(r.Min.X) / float64(w), Y: float64(r.Min.Y) / float64(h),
				W: float64(r.Dx()) / float64(w), H: float64(r.Dy()) / float64(h),
			})
		}
		out.NormalizeBoxes()
		var image bytes.Buffer
		if err := png.Encode(&image, p.Image); err != nil {
			return err
		}
		meta, err := json.Marshal(cachedPDFPage{StudyPDFPage: out, SourceHash: hash})
		if err != nil {
			return err
		}
		remaining -= image.Len() + len(meta)
		if remaining < 0 || len(meta) > 8<<20 {
			return ErrStudyLimit
		}
		if err = filecommit.PrivateBytes(dest, filename, image.Bytes()); err != nil {
			return err
		}
		if err = filecommit.PrivateBytes(dest, base+".json", meta); err != nil {
			return err
		}
		if n == page {
			result = out
		}
		return nil
	})
	if err != nil {
		file.Close()
		if errors.Is(err, ErrStudyLimit) || ctx.Err() != nil {
			return result, err
		}
		return result, fmt.Errorf("%w：%w", ErrStudyInvalid, err)
	}
	if err = pdf.Finish(); err == nil {
		err = file.Sync()
	}
	return result, errors.Join(err, file.Close())
}

func previewCard(c *StudyObject, p StudyPDFPage) {
	c.Type, c.Generation, c.Path, c.Format = "pdfdoc", "", "", ""
	c.Page, c.PageCount, c.PageAspect = 1, p.Count, float64(p.Width)/float64(p.Height)
	c.Text, c.TextBoxes = p.Text, p.Boxes
	c.W = 600
	c.H = c.W/c.PageAspect + 86
}
