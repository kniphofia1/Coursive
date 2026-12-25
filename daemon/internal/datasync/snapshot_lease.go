package datasync

import (
	"crypto/rand"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"time"
)

const (
	snapshotPrefix = ".snapshot-"
	stagePrefix    = "folder-stage-"
	publishPrefix  = "folder-publish-"
)

// Lock a sibling before making the directory visible. Kernel locks survive
// concurrent Run calls and are released automatically on process exit.
// An unmarked directory made by an older version has no lease to acquire.
type snapshotLease struct {
	root  *os.Root
	owner *os.File
	name  string
}

func newSnapshotLease(data string) (*snapshotLease, error) {
	return newTransferLease(data, snapshotPrefix)
}

func leaseOwner(prefix, id string) string {
	return "." + strings.TrimPrefix(prefix, ".") + "owner." + id
}

func newTransferLease(data, prefix string) (*snapshotLease, error) {
	root, err := os.OpenRoot(data)
	if err != nil {
		return nil, err
	}
	id := rand.Text()
	owner := leaseOwner(prefix, id)
	f, err := root.OpenFile(owner, os.O_CREATE|os.O_EXCL|os.O_RDWR, 0600)
	if err != nil {
		root.Close()
		return nil, err
	}
	name := prefix + id
	if err = lockSnapshot(f); err == nil {
		err = root.Mkdir(name, 0700)
	}
	if err != nil {
		f.Close()
		root.Remove(owner)
		root.Close()
		return nil, err
	}
	return &snapshotLease{root, f, name}, nil
}

func (l *snapshotLease) close() {
	l.root.RemoveAll(l.name)
	l.owner.Close()
	l.root.Remove(filepath.Base(l.owner.Name()))
	l.root.Close()
}

func (s *Service) cleanSnapshots() {
	root, err := os.OpenRoot(s.Roots.Data)
	if err != nil {
		return
	}
	defer root.Close()
	children, err := root.Open(".")
	if err != nil {
		return
	}
	entries, err := children.ReadDir(-1)
	children.Close()
	if err != nil {
		return
	}
	for _, entry := range entries {
		name := entry.Name()
		var prefix string
		switch {
		case strings.HasPrefix(name, snapshotPrefix) && entry.IsDir():
			prefix = snapshotPrefix
		case strings.HasPrefix(name, stagePrefix) && entry.IsDir():
			prefix = stagePrefix
		case strings.HasPrefix(name, publishPrefix) && (entry.Type().IsRegular() || entry.IsDir()):
			prefix = publishPrefix
		default:
			continue
		}
		id := strings.TrimPrefix(name, prefix)
		if id == "" || strings.HasPrefix(id, "owner.") {
			continue
		}
		owner := leaseOwner(prefix, id)
		info, err := root.Lstat(owner)
		if err == nil {
			if !info.Mode().IsRegular() {
				continue
			}
			f, err := root.OpenFile(owner, os.O_RDWR, 0)
			if err != nil {
				continue
			}
			pinned, err := f.Stat()
			if err == nil && os.SameFile(info, pinned) && lockSnapshot(f) == nil {
				root.RemoveAll(name)
				f.Close()
				root.Remove(owner)
			} else {
				f.Close()
			}
		} else if errors.Is(err, os.ErrNotExist) {
			// Older daemons did not take leases. Leave recent unmarked trees
			// alone so an overlapping upgrade cannot reap a live transfer.
			if info, err := root.Lstat(name); err == nil && (info.IsDir() || prefix == publishPrefix && info.Mode().IsRegular()) && time.Since(info.ModTime()) >= 24*time.Hour {
				root.RemoveAll(name)
			}
		}
	}
}
