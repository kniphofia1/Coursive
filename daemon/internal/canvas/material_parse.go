package canvas

import (
	"context"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/mineru"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

// Both entry points hand the parser a private copy of an already opened file.
type MaterialParser interface {
	Status() mineru.Status
	Parse(context.Context, string, string, mineru.Progress) (int, string, error)
}

func (l *Service) PrepareFolderPDF(ctx context.Context, id, rel string, parser MaterialParser) (ParseInfo, error) {
	var out ParseInfo
	if !ValidMaterialPath(rel, false) || !strings.EqualFold(path.Ext(rel), ".pdf") {
		return out, ErrStudyInvalid
	}
	l.Entities.Lock()
	folder, _, err := l.canvasFolderRoot(ctx, id)
	l.Entities.Unlock()
	if err != nil {
		return out, err
	}
	defer folder.Close()
	source, err := openRegularPath(folder, rel)
	if err != nil {
		return out, err
	}
	defer source.Close()
	directory := l.Rel(folder.Name())
	if !ValidMaterialPath(directory, false) || path.Base(directory) != "materials" {
		return out, ErrStudyInvalid
	}
	return l.prepareMaterial(ctx, source, path.Base(rel), path.Dir(directory)+"/.coursive/mineru", parser, nil)
}

func (l *Service) prepareMaterial(ctx context.Context, source *os.File, label, cacheRel string, parser MaterialParser, progress mineru.Progress) (ParseInfo, error) {
	var out ParseInfo
	settings := parser.Status()
	stamp, err := statMaterial(source)
	stat := stamp.info
	if err != nil {
		return out, err
	}
	if stat.Size() > settings.MaxBytes || stat.Size() > mineru.MaxBytes {
		return out, ErrStudyLimit
	}
	temp, err := os.MkdirTemp("", "coursive-material-parse-")
	if err != nil {
		return out, err
	}
	defer os.RemoveAll(temp)
	local, err := os.OpenRoot(temp)
	if err != nil {
		return out, err
	}
	defer local.Close()
	// Keep provider inputs and outputs distinct even when a file is named "result".
	if err := vault.At(local).Mkdir("input", 0700); err != nil {
		return out, err
	}
	inputDir, err := local.OpenRoot("input")
	if err != nil {
		return out, err
	}
	defer inputDir.Close()
	if err := stageParserInput(ctx, source, inputDir, label); err != nil {
		return out, err
	}
	in, err := inputDir.Open(label)
	if err != nil {
		return out, err
	}
	key, err := materialParseKey(ctx, in, label, settings)
	in.Close()
	if err != nil {
		return out, err
	}
	if current, err := statMaterial(source); err != nil {
		return out, err
	} else if !stamp.same(current) {
		return out, ErrStudyConflict
	}
	l.rememberMaterialKey(source, label, settings, stamp, key)
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return out, err
	}
	defer root.Close()
	// A generated cache may be recreated; a removed canvas or source directory
	// must not be created again while parsing.
	base, suffix, ok := strings.Cut(cacheRel, "/.coursive/")
	if !ok {
		return out, ErrStudyInvalid
	}
	cache, err := OpenMaterialDirectory(root, base)
	if err != nil {
		return out, err
	}
	for _, part := range strings.Split(".coursive/"+suffix, "/") {
		next, e := childMaterialDirectory(cache, part)
		cache.Close()
		if e != nil {
			return out, e
		}
		cache = next
	}
	defer cache.Close()
	for {
		ready := make(chan struct{})
		existing, busy := l.materialParses.LoadOrStore(cacheRel+"/"+key, ready)
		if busy {
			select {
			case <-ctx.Done():
				return out, ctx.Err()
			case <-existing.(chan struct{}):
				continue
			}
		}
		defer func() { l.materialParses.Delete(cacheRel + "/" + key); close(ready) }()
		break
	}
	md := cacheRel + "/" + key + "/full.md"
	if previous, e := OpenMaterialDirectory(cache, key); e == nil {
		e = readMaterialReceipt(previous, "parse.json", &out)
		if e == nil {
			if out.MD != md || out.State != "done" {
				previous.Close()
				return ParseInfo{}, ErrStudyInvalid
			}
			f, err := openRegularPath(previous, "full.md")
			if err == nil {
				f.Close()
				previous.Close()
				return out, nil
			}
			e = err
		}
		previous.Close()
		if !errors.Is(e, os.ErrNotExist) {
			return ParseInfo{}, e
		}
		// Only this exact, generated content key is rebuildable.
		if e = vault.At(cache).RemoveAll(key); e != nil {
			return ParseInfo{}, e
		}
	} else if !errors.Is(e, os.ErrNotExist) {
		return out, e
	}
	if progress == nil {
		progress = func(string, float64) {}
	}
	pages, mode, err := parser.Parse(ctx, filepath.Join(temp, "input", label), filepath.Join(temp, "result"), progress)
	if err != nil {
		return out, err
	}
	result, err := local.OpenRoot("result")
	if err != nil {
		return out, err
	}
	defer result.Close()
	stage := ".parse-" + StudyID()
	if err = vault.At(cache).Mkdir(stage, 0700); err != nil {
		return out, err
	}
	defer vault.At(cache).RemoveAll(stage)
	staged, err := cache.OpenRoot(stage)
	if err != nil {
		return out, err
	}
	defer staged.Close()
	var size int64
	count := 0
	err = fs.WalkDir(result.FS(), ".", func(rel string, entry fs.DirEntry, e error) error {
		if e != nil || rel == "." {
			return e
		}
		if e = ctx.Err(); e != nil {
			return e
		}
		if !ValidMaterialPath(rel, false) || entry.Type()&os.ModeSymlink != 0 {
			return ErrStudyInvalid
		}
		count++
		if count > 10000 {
			return ErrStudyLimit
		}
		if entry.IsDir() {
			return vault.At(staged).Mkdir(rel, 0700)
		}
		if rel == "parse.json" || !entry.Type().IsRegular() {
			return ErrStudyInvalid
		}
		f, e := openRegularPath(result, rel)
		if e != nil {
			return e
		}
		defer f.Close()
		fi, e := f.Stat()
		if e != nil {
			return e
		}
		size += fi.Size()
		if size > 512<<20 {
			return ErrStudyLimit
		}
		return stageParserInput(ctx, f, staged, rel)
	})
	if err != nil {
		return out, err
	}
	f, err := openRegularPath(staged, "full.md")
	if err != nil {
		return out, err
	}
	f.Close()
	out = ParseInfo{State: "done", Pages: pages, Mode: mode, MD: md, At: time.Now().Unix()}
	b, err := json.Marshal(out)
	if err != nil {
		return out, err
	}
	if err = filecommit.PrivateBytes(staged, "parse.json", b); err != nil {
		return out, err
	}
	current, err := OpenMaterialDirectory(root, cacheRel)
	if err != nil {
		return out, err
	}
	defer current.Close()
	a, err := cache.Stat(".")
	if err != nil {
		return out, err
	}
	other, err := current.Stat(".")
	if err != nil || !os.SameFile(a, other) {
		return out, ErrStudyConflict
	}
	if err = ctx.Err(); err != nil {
		return out, err
	}
	return out, moveMaterialEntry(cache, stage, current, key)
}

var materialDigest = regexp.MustCompile("^[0-9a-f]{64}$")

// Only display artifacts use /files. Temporary inputs and cache receipts stay private.
func (l *Service) OpenDerivedMaterial(rel string) (*os.File, bool, error) {
	base, inner, derived := strings.Cut(rel, "/.coursive/")
	if !derived {
		return nil, false, nil
	}
	if !ValidMaterialPath(base, false) || !ValidMaterialPath(inner, false) ||
		!strings.HasPrefix(base, "spaces/") {
		return nil, true, ErrStudyInvalid
	}
	ext := strings.ToLower(path.Ext(inner))
	image := ext == ".png" || ext == ".jpg" || ext == ".jpeg" || ext == ".webp" || ext == ".gif"
	isFrame := path.Dir(inner) == "media" && ext == ".png" && materialDigest.MatchString(strings.TrimSuffix(path.Base(inner), ext))
	isPaper := strings.HasPrefix(inner, "mineru/") && (image || path.Base(inner) == "full.md")
	if !isFrame && !isPaper {
		return nil, true, ErrStudyInvalid
	}
	r, err := os.OpenRoot(l.Root)
	if err != nil {
		return nil, true, err
	}
	defer r.Close()
	f, err := openRegularPath(r, rel)
	return f, true, err
}

func materialParseKey(ctx context.Context, source io.Reader, label string, settings mineru.Status) (string, error) {
	h := sha256.New()
	recipe, err := json.Marshal(settings.Options)
	if err != nil {
		return "", err
	}
	fmt.Fprintf(h, "MinerU/1/%s/%s/%s\x00", settings.Mode, path.Ext(label), recipe)
	if _, err = io.Copy(h, LocalUploadReader{ctx, source}); err != nil {
		return "", err
	}
	return fmt.Sprintf("%x", h.Sum(nil)), nil
}
