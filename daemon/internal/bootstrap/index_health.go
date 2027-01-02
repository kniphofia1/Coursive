package bootstrap

import (
	"context"
	"crypto/rand"
	"errors"
	"fmt"
	"os"
	"path/filepath"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// Only a verified v5 graph and split durable databases can authorize automatic
// index replacement. A permissions error or a busy database fails closed.
func prepareLibraryIndex(ctx context.Context, dir string) (bool, error) {
	root, err := vault.OpenExternalRoot(dir)
	if errors.Is(err, os.ErrNotExist) {
		return true, nil
	}
	if err != nil {
		return false, err
	}
	defer root.Close()
	name := filepath.Join(dir, "library.db")
	damaged, err := store.CheckIndex(ctx, name)
	missing := errors.Is(err, os.ErrNotExist)
	if missing {
		for _, suffix := range []string{"-wal", "-shm", "-journal"} {
			if _, e := root.Lstat("library.db" + suffix); e == nil {
				damaged, err = true, nil
				break
			} else if !errors.Is(e, os.ErrNotExist) {
				return false, e
			}
		}
		if !damaged {
			return true, nil
		}
	}
	if err != nil || !damaged {
		return false, err
	}
	g, err := spaces.Open(root)
	if err != nil {
		return false, err
	}
	if len(g.Spaces) == 0 {
		return false, spaces.ErrGraph
	}
	for _, base := range []string{"device.db", "learning.db"} {
		damaged, e := store.CheckIndex(ctx, filepath.Join(dir, base))
		if e != nil || damaged {
			return false, fmt.Errorf("cannot recover index without healthy %s", base)
		}
	}
	recovery := ".index-recovery-" + rand.Text()
	if err = root.Mkdir(recovery, 0700); err != nil {
		return false, err
	}
	var moved []string
	// Move the main file last so an interrupted move cannot expose stale WAL
	// pages to a newly created index. Keep all originals for manual recovery.
	for _, base := range []string{"library.db-shm", "library.db-wal", "library.db-journal", "library.db"} {
		err = root.Rename(base, filepath.Join(recovery, base))
		if errors.Is(err, os.ErrNotExist) && (missing || base != "library.db") {
			continue
		}
		if err != nil {
			for _, file := range moved {
				err = errors.Join(err, root.Rename(filepath.Join(recovery, file), file))
			}
			return false, err
		}
		moved = append(moved, base)
	}
	return true, nil
}
