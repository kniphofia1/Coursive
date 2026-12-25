package vault

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
	"io"
	"io/fs"
	"os"
	"path"
	"strings"
)

type cancellable struct {
	ctx context.Context
	r   io.Reader
}

func (r cancellable) Read(p []byte) (int, error) {
	if err := r.ctx.Err(); err != nil {
		return 0, err
	}
	return r.r.Read(p)
}

func OpenFile(root *os.Root, name string) (*os.File, error) {
	if !fs.ValidPath(name) || strings.ContainsAny(name, "\\:\x00") {
		return nil, fs.ErrInvalid
	}
	dir, err := Directory(root, path.Dir(name), false)
	if err != nil {
		return nil, err
	}
	defer dir.Close()
	base := path.Base(name)
	before, err := dir.Lstat(base)
	if err != nil {
		return nil, err
	}
	if !before.Mode().IsRegular() {
		return nil, fs.ErrInvalid
	}
	f, err := dir.Open(base)
	if err != nil {
		return nil, err
	}
	after, err := f.Stat()
	if err != nil || !os.SameFile(before, after) {
		f.Close()
		return nil, fs.ErrInvalid
	}
	return f, nil
}

func Digest(ctx context.Context, root *os.Root, name string) (string, int64, error) {
	f, err := OpenFile(root, name)
	if err != nil {
		return "", 0, err
	}
	defer f.Close()
	h := sha256.New()
	n, err := io.Copy(h, cancellable{ctx, f})
	return hex.EncodeToString(h.Sum(nil)), n, err
}

// Stage creates a new file in a private shadow. Only immutable binary
// assets may use a filesystem clone. Streaming is always a separate inode.
func Stage(ctx context.Context, src *os.Root, from string, dst *os.Root, to string, immutable bool) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	if !fs.ValidPath(to) || strings.ContainsAny(to, "\\:\x00") {
		return fs.ErrInvalid
	}
	in, err := OpenFile(src, from)
	if err != nil {
		return err
	}
	defer in.Close()
	dir, err := Directory(dst, path.Dir(to), true)
	if err != nil {
		return err
	}
	defer dir.Close()
	name := path.Base(to)
	if _, err = dir.Lstat(name); !errors.Is(err, os.ErrNotExist) {
		if err == nil {
			return fs.ErrExist
		}
		return err
	}
	if immutable {
		copied, err := cloneMedia(in, dir, name)
		if err != nil {
			return err
		}
		if copied {
			return Sync(dir)
		}
	}
	if err = filecommit.Replace(dir, name, cancellable{ctx, in}, 0600); err != nil {
		return err
	}
	return Sync(dir)
}
