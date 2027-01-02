package upgrade

import (
	"context"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"slices"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/upgrade/internal/legacy"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

type Inventory struct {
	LibraryID string `json:"libraryId"`
	Version   int    `json:"version"`
	Files     int    `json:"files"`
	Bytes     int64  `json:"bytes"`
}

// Inspect never opens the index, follows links or mutates an unmarked root.
func Inspect(name string) (Inventory, error) {
	parent, leaf, err := vault.ExternalParent(name)
	if err != nil {
		return Inventory{}, err
	}
	defer parent.Close()
	root, err := vault.Directory(parent, leaf, false)
	if err != nil {
		return Inventory{}, err
	}
	defer root.Close()
	return inspectRoot(root)
}

func inspectRoot(root *os.Root) (Inventory, error) {
	var inv Inventory
	var f spaces.Format
	if err := spaces.Read(root, spaces.Marker, &f); err == nil {
		if f.Version != spaces.Version || f.LibraryID == "" {
			return inv, spaces.ErrGraph
		}
		inv.LibraryID = f.LibraryID
		inv.Version = f.Version
		return inv, nil
	} else if !errors.Is(err, fs.ErrNotExist) {
		return inv, err
	}
	entries, err := fs.ReadDir(root.FS(), ".")
	if err != nil {
		return inv, err
	}
	nonempty := false
	var keys []string
	for _, entry := range entries {
		name := entry.Name()
		switch name {
		case ".DS_Store":
			continue
		case "courses", "notebooks", "notes", "quizzes", "library.db", "schedule.json", "study-canvas.json":
			inv.Version = 4
			if entry.IsDir() {
				children, err := fs.ReadDir(root.FS(), name)
				if err != nil {
					return inv, err
				}
				for _, child := range children {
					if child.IsDir() {
						keys = append(keys, name+"/"+child.Name())
					}
				}
			}
		}
		nonempty = true
	}
	if !nonempty {
		return inv, nil
	}
	if inv.Version == 0 {
		return inv, spaces.ErrUnmarked
	}
	// Replicated roots instead use their shared library-base lineage.
	inv.LibraryID = spaces.Key("unpaired", "v4", strings.Join(keys, "\x00"))
	return inv, nil
}

func Preflight(ctx context.Context, source, active string) (Inventory, error) {
	var inv Inventory
	if !filepath.IsAbs(source) {
		return inv, fs.ErrInvalid
	}
	root, e := vault.OpenExternalRoot(source)
	if e != nil {
		return inv, e
	}
	defer root.Close()
	src, e := vault.RootPath(root)
	if e != nil {
		return inv, e
	}
	live, e := filepath.EvalSymlinks(active)
	if e != nil {
		return inv, e
	}
	if r, e := filepath.Rel(live, src); e == nil && filepath.IsLocal(r) {
		return inv, errors.New("please choose a separate legacy library")
	}
	if _, e = shadowPath(src, live); e != nil {
		return inv, e
	}
	inv, e = inspectRoot(root)
	if e != nil {
		return inv, e
	}
	if inv.Version != 4 {
		return inv, errors.New("请选择旧版资料库目录")
	}
	t, e := legacy.Discover(ctx, root, inv.LibraryID)
	if e != nil {
		return inv, e
	}
	plan, e := t.Plan()
	if e != nil {
		return inv, e
	}
	dst, e := vault.OpenExternalRoot(filepath.Dir(live))
	if e != nil {
		return inv, e
	}
	defer dst.Close()
	for _, item := range plan {
		inv.Files++
		inv.Bytes += item.Size
	}
	return inv, preflight(t, dst, plan)
}

func HasBackup(active string) bool {
	info, e := vault.LstatExternal(active + ".v4.bak")
	return e == nil && info.IsDir()
}

// Only a matching immutable source inventory may be explicitly deleted.
// Manual replacement does not transfer deletion authority to a new library.
func Cleanup(ctx context.Context, active, id string) error {
	s, e := openSlot(active)
	if e != nil {
		return e
	}
	defer s.parent.Close()
	if ok, e := s.present(s.backup); e != nil || !ok {
		return fs.ErrInvalid
	}
	root, e := s.parent.OpenRoot(s.active)
	if e != nil {
		return e
	}
	defer root.Close()
	g, e := spaces.Open(root)
	if e != nil {
		return e
	}
	var l Ledger
	if e = spaces.Read(root, ledgerName, &l); e != nil {
		return e
	}
	if l.LibraryID != id || g.Format.LibraryID != id || len(l.Inputs) == 0 {
		return spaces.ErrGraph
	}
	backup, e := s.parent.OpenRoot(s.backup)
	if e != nil {
		return e
	}
	before, e := backup.Stat(".")
	if e != nil {
		backup.Close()
		return e
	}
	files, e := legacy.Scan(ctx, backup)
	backup.Close()
	if e != nil {
		return e
	}
	after, e := s.parent.Lstat(s.backup)
	if e != nil || !os.SameFile(before, after) || !backupMatchesLedger(files, l.Inputs) {
		return errors.New("备份内容已变化，已取消清理")
	}
	if e = ctx.Err(); e != nil {
		return e
	}
	return s.parent.RemoveAll(s.backup)
}

func backupMatchesLedger(files []legacy.File, inputs []legacy.Target) bool {
	if len(files) == 0 {
		return false
	}
	expected := make([]legacy.File, 0, len(inputs))
	hasExternal := false
	for _, v := range inputs {
		if v.External {
			hasExternal = true
			continue
		}
		expected = append(expected, v.File)
	}
	if slices.Equal(files, expected) {
		return true
	}
	if hasExternal {
		return false
	}
	// Libraries upgraded before Target.External existed appended attached
	// DataDir session transcripts at the tail of l.Inputs. Require an exact
	// prefix match against the backup, allowing only device-session paths in
	// that appended tail.
	if len(files) > len(expected) || !slices.Equal(files, expected[:len(files)]) {
		return false
	}
	for _, v := range expected[len(files):] {
		if !legacy.IsDeviceInputPath(v.Name) {
			return false
		}
	}
	return true
}
