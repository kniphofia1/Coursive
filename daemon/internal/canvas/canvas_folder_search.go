package canvas

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"io"
	"io/fs"
	"os"
	"path"
	"strings"
	"unicode/utf8"
)

// Search reads text on demand from the originals, including files edited in
// another application. PDF/OCR, transcription and previews are never started here.
func (l *Service) SearchCanvasFolder(ctx context.Context, id, dir, query string) (CanvasFolderListing, error) {
	return l.searchMaterialFolder(ctx, id, dir, query, true)
}

// BrowseDeskFolder lists existing material without creating default folders.
func (l *Service) BrowseDeskFolder(ctx context.Context, id, dir, query string) (CanvasFolderListing, error) {
	return l.searchMaterialFolder(ctx, id, dir, query, false)
}

func (l *Service) searchMaterialFolder(ctx context.Context, id, dir, query string, initialize bool) (CanvasFolderListing, error) {
	var out CanvasFolderListing
	query = strings.ToLower(strings.TrimSpace(query))
	if query == "" {
		return l.listMaterialFolder(ctx, id, dir, initialize)
	}
	if !ValidMaterialPath(dir, true) || len(query) > 512 {
		return out, ErrStudyInvalid
	}
	l.Entities.Lock()
	root, owner, err := l.OpenCanvasFolderRoot(ctx, id, initialize)
	l.Entities.Unlock()
	if !initialize && dir == "" && errors.Is(err, os.ErrNotExist) {
		return CanvasFolderListing{Items: []CanvasFolderItem{}}, nil
	}
	if err != nil {
		return out, err
	}
	defer root.Close()
	sub, err := OpenMaterialDirectory(root, dir)
	if err != nil {
		return out, err
	}
	defer sub.Close()
	relative := l.Rel(root.Name())
	if !ValidMaterialPath(relative, false) {
		return out, ErrStudyInvalid
	}
	out = CanvasFolderListing{Owner: owner, LibraryDir: relative, Path: dir, Items: []CanvasFolderItem{}}
	err = fs.WalkDir(sub.FS(), ".", func(rel string, entry fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if err = ctx.Err(); err != nil {
			return err
		}
		if rel == "." {
			return nil
		}
		if !ValidMaterialPath(rel, false) || entry.Type()&os.ModeSymlink != 0 {
			if entry.IsDir() {
				return fs.SkipDir
			}
			return nil
		}
		if !entry.IsDir() && !entry.Type().IsRegular() {
			return nil
		}
		hit := strings.Contains(strings.ToLower(entry.Name()), query)
		if !hit && !entry.IsDir() && plainMaterial(entry.Name()) {
			f, err := openRegularPath(sub, rel)
			if err != nil {
				return err
			}
			hit, err = materialContains(ctx, f, query)
			f.Close()
			if err != nil {
				return err
			}
		}
		if !hit {
			return nil
		}
		if len(out.Items) == 200 {
			out.Truncated = true
			return fs.SkipAll
		}
		info, err := entry.Info()
		if err != nil {
			return err
		}
		item := CanvasFolderItem{Path: path.Join(dir, rel), Directory: entry.IsDir()}
		if !item.Directory {
			item.Size = info.Size()
		}
		out.Items = append(out.Items, item)
		return nil
	})
	return out, err
}

func plainMaterial(name string) bool {
	switch strings.ToLower(path.Ext(name)) {
	case ".md", ".markdown", ".txt", ".csv", ".srt", ".vtt", ".json", ".yaml", ".yml", ".toml", ".py", ".dart", ".js", ".mjs", ".ts", ".go", ".c", ".cpp", ".h", ".java", ".kt", ".swift", ".rs", ".tex", ".log":
		return true
	}
	return false
}

func materialContains(ctx context.Context, file *os.File, term string) (bool, error) {
	r := bufio.NewReaderSize(file, 32<<10)
	needle := []byte(term)
	var carry, partial []byte
	for {
		if err := ctx.Err(); err != nil {
			return false, err
		}
		chunk, err := r.ReadSlice('\n')
		chunk = append(partial, chunk...)
		cut := len(chunk)
		if err == bufio.ErrBufferFull {
			for i := len(chunk) - 1; i >= 0 && i >= len(chunk)-utf8.UTFMax; i-- {
				if utf8.RuneStart(chunk[i]) {
					if !utf8.FullRune(chunk[i:]) {
						cut = i
					}
					break
				}
			}
		}
		buf := append(carry, bytes.ToLower(chunk[:cut])...)
		if bytes.Contains(buf, needle) {
			return true, nil
		}
		keep := min(len(buf), len(needle)-1)
		carry = append([]byte(nil), buf[len(buf)-keep:]...)
		partial = append([]byte(nil), chunk[cut:]...)
		if err == io.EOF {
			return false, nil
		}
		if err != nil && err != bufio.ErrBufferFull {
			return false, err
		}
	}
}
