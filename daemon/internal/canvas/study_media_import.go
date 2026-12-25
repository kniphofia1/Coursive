package canvas

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"image"
	_ "image/gif"
	_ "image/jpeg"
	_ "image/png"
	"io"
	"os"
	"path/filepath"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/office"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	_ "golang.org/x/image/webp"
)

// Whole recordings are streamed straight into the canvas's asset directory.
// Documents that need rendering retain their smaller parser budget.
func StudyUploadLimit(name string) int64 {
	switch strings.ToLower(filepath.Ext(name)) {
	case ".html", ".svg":
		return widgetSourceLimit
	case ".mp4", ".mov", ".m4v", ".webm", ".mkv", ".m4a", ".wav", ".ogg", ".mp3":
		return 8 << 30
	default:
		return StudyAssetLimit
	}
}

func ImageReadingSize(path string) (float64, float64) {
	f, err := os.Open(path)
	if err != nil {
		return 600, 400
	}
	defer f.Close()
	cfg, _, err := image.DecodeConfig(io.LimitReader(f, 1<<20))
	if err != nil || cfg.Width < 1 || cfg.Height < 1 {
		return 600, 400
	}
	height := 600 * float64(cfg.Height) / float64(cfg.Width)
	return 600, max(240, min(900, height)) + 36
}

func (l *Service) importOriginal(ctx context.Context, root *os.Root, dir, name, ext, kind string, reader io.Reader, created *[]string) (StudyImport, error) {
	var out StudyImport
	assets := dir + "/study-assets"
	if err := CheckedStudyDir(root, assets, true); err != nil {
		return out, err
	}
	stage := assets + "/." + StudyID()
	if err := vault.At(root).Mkdir(stage, 0700); err != nil {
		return out, err
	}
	defer vault.At(root).RemoveAll(stage)
	base := "source" + ext
	file, err := vault.At(root).OpenFile(stage+"/"+base, os.O_WRONLY|os.O_CREATE|os.O_EXCL, 0600)
	if err != nil {
		return out, err
	}
	hash := sha256.New()
	limit := StudyUploadLimit(name)
	size, err := io.Copy(io.MultiWriter(file, hash), io.LimitReader(reader, limit+1))
	if err == nil {
		err = file.Sync()
	}
	closeErr := file.Close()
	if err != nil {
		return out, err
	}
	if closeErr != nil {
		return out, closeErr
	}
	if err = ctx.Err(); err != nil {
		return out, err
	}
	if size == 0 {
		return out, ErrStudyInvalid
	}
	if size > limit {
		return out, ErrStudyLimit
	}
	var text string
	if kind == "text" {
		source, err := root.Open(stage + "/" + base)
		if err != nil {
			return out, err
		}
		text, err = office.Read(ctx, source, ext)
		source.Close()
		if err != nil {
			return out, fmt.Errorf("%w：%w", ErrStudyInvalid, err)
		}
	}
	digest := hex.EncodeToString(hash.Sum(nil))
	// The extension selects the viewer and is part of the material identity.
	key := digest + ext
	if created != nil {
		key = StudyID() + ext
	}
	dest := assets + "/" + key
	if err = vault.At(root).Rename(stage, dest); err != nil {
		if created != nil {
			return out, err
		}
		if e := CheckedStudyDir(root, dest, false); e != nil {
			return out, err
		}
		st, e := root.Lstat(dest + "/" + base)
		if e != nil || !st.Mode().IsRegular() || st.Size() != size {
			return out, ErrStudyConflict
		}
		existing, e := root.Open(dest + "/" + base)
		if e != nil {
			return out, e
		}
		sum := sha256.New()
		_, e = io.Copy(sum, existing)
		if e = errors.Join(e, existing.Close()); e != nil {
			return out, e
		}
		if hex.EncodeToString(sum.Sum(nil)) != digest {
			return out, ErrStudyConflict
		}
	}
	if created != nil {
		*created = append(*created, dest)
	}
	card := StudyObject{ID: StudyID(), DocumentID: key, Layer: "main", Type: kind, Title: Sanitize(name, "素材"), Path: dest + "/" + base, Source: dest + "/" + base, W: 600, H: 400}
	if kind == "video" {
		f, e := root.Open(card.Path)
		if e != nil {
			return out, e
		}
		sample, e := sampleVideo(f, size)
		f.Close()
		if e != nil {
			return out, e
		}
		card.MediaRef = &MediaRef{Kind: "local", ID: digest, SHA256: digest, Sample: sample, Size: size}
	}
	if kind == "file" {
		card.Type, card.Generation = "text", "file-original"
		card.W, card.H = 380, 116
	}
	if kind == "text" {
		card.Generation = "office-original"
		card.Text = text
		card.W = 380
		card.H = 116
	}
	out.Objects = []StudyObject{card}
	return out, nil
}
