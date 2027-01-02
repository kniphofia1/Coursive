package bootstrap

import (
	"context"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"slices"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// copyMark holds the copy's name while it is unfinished. Only a folder with
// the journal's name in it may be removed.
const copyMark = ".coursive-copy"

// A file changed this shortly before it was read may change again without a
// new time on volumes with coarse clocks.
const clockSlack = 3 * time.Second

type stamp struct {
	size     int64
	modified time.Time
	settled  bool
	kind     fs.FileMode
}

type libraryCopy struct {
	id       string
	from, to *os.Root
	seen     map[string]stamp
}

func newLibraryCopy(from, to, id string) (*libraryCopy, error) {
	source, err := vault.OpenExternalRoot(from)
	if err != nil {
		return nil, err
	}
	target, err := markCopy(to, id)
	if err != nil {
		source.Close()
		return nil, err
	}
	return &libraryCopy{id: id, from: source, to: target, seen: map[string]stamp{}}, nil
}

func markCopy(to, id string) (*os.Root, error) {
	parent, name, err := vault.ExternalParent(to)
	if err != nil {
		return nil, err
	}
	defer parent.Close()
	if err := parent.Mkdir(name, 0o700); err != nil && !errors.Is(err, os.ErrExist) {
		return nil, err
	}
	target, err := vault.Directory(parent, name, false)
	if err != nil {
		return nil, err
	}
	if entries, err := fs.ReadDir(target.FS(), "."); err != nil || len(entries) > 0 {
		target.Close()
		return nil, errors.Join(err, fmt.Errorf("the target folder is not empty"))
	}
	if err = vault.Publish(target, copyMark, []byte(id)); err != nil {
		target.Close()
		return nil, err
	}
	return target, nil
}

func (c *libraryCopy) close() {
	c.from.Close()
	c.to.Close()
}

// settle ends the copy's unfinished state after the library opened from it.
func (c *libraryCopy) settle() { settleCopy(c.to) }

func settleCopy(root *os.Root) {
	if err := root.Remove(copyMark); err != nil && !errors.Is(err, os.ErrNotExist) {
		return // The next start removes it.
	}
	vault.Sync(root)
}

// discardCopy removes only a folder that still carries this copy's mark.
func discardCopy(to, id string) error {
	parent, name, err := vault.ExternalParent(to)
	if err != nil {
		return err
	}
	defer parent.Close()
	root, err := vault.Directory(parent, name, false)
	if errors.Is(err, fs.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	defer root.Close()
	mark, err := root.ReadFile(copyMark)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	if err != nil {
		return err
	}
	if id == "" || string(mark) != id {
		return errors.New("the folder is not this move's unfinished copy")
	}
	// Remove the mark last so an interrupted removal can continue.
	entries, err := fs.ReadDir(root.FS(), ".")
	if err != nil {
		return err
	}
	for _, e := range entries {
		if e.Name() != copyMark {
			if err = root.RemoveAll(e.Name()); err != nil {
				return err
			}
		}
	}
	if err = root.Remove(copyMark); err != nil {
		return err
	}
	if !vault.PruneEmpty(parent, name) {
		return fs.ErrInvalid
	}
	return nil
}

// live reports files that change constantly or only matter to running work.
func live(name string) bool {
	base := path.Base(name)
	return name == ".cache" || strings.HasPrefix(name, ".cache/") ||
		path.Dir(name) == "." && (strings.HasSuffix(base, ".db") || strings.Contains(base, ".db-"))
}

type entry struct {
	name string
	info fs.FileInfo
}

func (c *libraryCopy) list(ctx context.Context) ([]entry, error) {
	var out []entry
	err := fs.WalkDir(c.from.FS(), ".", func(name string, d fs.DirEntry, err error) error {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if errors.Is(err, fs.ErrNotExist) {
			return nil
		}
		if err != nil || name == "." || name == copyMark {
			return err
		}
		info, err := d.Info()
		if errors.Is(err, fs.ErrNotExist) {
			return nil
		}
		if err != nil {
			return err
		}
		out = append(out, entry{name, info})
		return nil
	})
	return out, err
}

// pass copies what the previous pass did not. The first one runs while the
// library is in use. The final one runs after it closed.
func (c *libraryCopy) pass(ctx context.Context, final bool, progress func(done, total int64)) error {
	entries, err := c.list(ctx)
	if err != nil {
		return err
	}
	var total, done int64
	present := make(map[string]bool, len(entries))
	for _, e := range entries {
		present[e.name] = true
		if e.info.Mode().IsRegular() {
			total += e.info.Size()
		}
	}
	if final {
		for _, name := range slices.Sorted(func(yield func(string) bool) {
			for name := range c.seen {
				if !present[name] && !yield(name) {
					return
				}
			}
		}) {
			if err = c.to.RemoveAll(filepath.FromSlash(name)); err != nil {
				return err
			}
			delete(c.seen, name)
		}
	}
	for _, e := range entries {
		if err = ctx.Err(); err != nil {
			return err
		}
		if e.info.Mode().IsRegular() {
			done += e.info.Size()
		}
		if !final && live(e.name) {
			continue
		}
		if err = c.copy(ctx, e); err != nil && (final || !errors.Is(err, fs.ErrNotExist)) {
			return err
		}
		progress(done, total)
	}
	return nil
}

func (c *libraryCopy) copy(ctx context.Context, e entry) error {
	name := filepath.FromSlash(e.name)
	before, known := c.seen[e.name]
	now := stamp{size: e.info.Size(), modified: e.info.ModTime(), settled: time.Since(e.info.ModTime()) > clockSlack, kind: e.info.Mode().Type()}
	if known && before.kind != now.kind {
		if err := c.to.RemoveAll(name); err != nil {
			return err
		}
		known = false
	}
	switch {
	case e.info.IsDir():
		if known {
			return nil
		}
		if err := c.to.Mkdir(name, e.info.Mode().Perm()|0o700); err != nil {
			return err
		}
	case e.info.Mode()&fs.ModeSymlink != 0:
		link, err := c.from.Readlink(name)
		if err != nil {
			return err
		}
		if known {
			if err = c.to.Remove(name); err != nil {
				return err
			}
		}
		if err = c.to.Symlink(link, name); err != nil {
			return err
		}
	case e.info.Mode().IsRegular():
		if known && before.settled && before.size == now.size && before.modified.Equal(now.modified) {
			return nil
		}
		if known {
			if err := c.to.Remove(name); err != nil && !errors.Is(err, fs.ErrNotExist) {
				return err
			}
		}
		// Record it first: a failed copy must still be replaced or removed.
		c.seen[e.name] = stamp{size: -1}
		if err := c.file(ctx, name, e.info); err != nil {
			return err
		}
	default:
		return fmt.Errorf("cannot copy a special file")
	}
	c.seen[e.name] = now
	return nil
}

func (c *libraryCopy) file(ctx context.Context, name string, info fs.FileInfo) error {
	in, err := c.from.Open(name)
	if err != nil {
		return err
	}
	defer in.Close()
	out, err := c.to.OpenFile(name, os.O_CREATE|os.O_EXCL|os.O_WRONLY, info.Mode().Perm()|0o600)
	if err != nil {
		return err
	}
	_, err = io.Copy(out, cancelReader{ctx, in})
	if err = errors.Join(err, out.Sync(), out.Close()); err != nil {
		return err
	}
	return c.to.Chtimes(name, time.Time{}, info.ModTime())
}

type cancelReader struct {
	ctx context.Context
	io.Reader
}

func (r cancelReader) Read(p []byte) (int, error) {
	if err := r.ctx.Err(); err != nil {
		return 0, err
	}
	return r.Reader.Read(p)
}

// verify compares both folders entry by entry and syncs every directory.
func (c *libraryCopy) verify(ctx context.Context) error {
	entries, err := c.list(ctx)
	if err != nil {
		return err
	}
	count := 0
	err = fs.WalkDir(c.to.FS(), ".", func(name string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if d.IsDir() {
			dir, err := c.to.OpenRoot(filepath.FromSlash(name))
			if err != nil {
				return err
			}
			defer dir.Close()
			if err = vault.Sync(dir); err != nil {
				return err
			}
		}
		if name != "." && name != copyMark {
			count++
		}
		return ctx.Err()
	})
	if err != nil {
		return err
	}
	if count != len(entries) {
		return fmt.Errorf("the copy has %d entries, the library has %d", count, len(entries))
	}
	for _, e := range entries {
		got, err := c.to.Lstat(filepath.FromSlash(e.name))
		if err != nil {
			return err
		}
		if got.Mode().Type() != e.info.Mode().Type() || got.Mode().IsRegular() && got.Size() != e.info.Size() {
			return errors.New("the copy differs from the library")
		}
	}
	return nil
}

func librarySize(ctx context.Context, root string) (uint64, error) {
	var total uint64
	dir, err := vault.OpenExternalRoot(root)
	if err != nil {
		return 0, err
	}
	defer dir.Close()
	err = fs.WalkDir(dir.FS(), ".", func(_ string, d fs.DirEntry, err error) error {
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if err != nil {
			if errors.Is(err, fs.ErrNotExist) {
				return nil
			}
			return err
		}
		if info, err := d.Info(); err == nil && info.Mode().IsRegular() {
			total += uint64(info.Size())
		}
		return nil
	})
	return total, err
}

// copyProgress reports megabytes, so one long recording still moves the bar.
func (h *DaemonHost) copyProgress() func(done, total int64) {
	var last time.Time
	return func(done, total int64) {
		if time.Since(last) < 200*time.Millisecond && done < total {
			return
		}
		last = time.Now()
		h.progress("copying", int(done>>20), max(1, int(total>>20)))
	}
}
