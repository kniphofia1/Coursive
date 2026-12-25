package datasync

import (
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

type installedFiles struct {
	RefreshScope
	paths map[string]bool
}

type installation struct {
	name, dest, root, tmp string
	old                   os.FileInfo
	oldHash               string
	checkedAt             int64
	incoming              folderEntry
}

func (i installation) current(ctx context.Context) (bool, error) {
	now, e := os.Lstat(i.dest)
	if errors.Is(e, os.ErrNotExist) {
		return i.old == nil, nil
	}
	if e != nil {
		return false, e
	}
	if !now.Mode().IsRegular() || !sameRevision(i.old, now) {
		return false, nil
	}
	// In-place writes can preserve every stat field on a coarse clock.
	// Hash only an existing destination about to be replaced or removed.
	rel, err := filepath.Rel(i.root, i.dest)
	if err != nil {
		return false, err
	}
	root, err := os.OpenRoot(i.root)
	if err != nil {
		return false, err
	}
	defer root.Close()
	digest, size, err := vault.Digest(ctx, root, filepath.ToSlash(rel))
	if err != nil {
		return false, err
	}
	after, err := os.Lstat(i.dest)
	if err != nil {
		return false, err
	}
	return sameRevision(now, after) && size == now.Size() && digest == i.oldHash, nil
}

// Files belonging to one entity advance together. The material, canvas and
// conversation identities are disk keys, never parsed logical IDs.
func entity(p string) string {
	parts := strings.Split(p, "/")
	if len(parts) >= 5 && parts[0] == "library" && parts[1] == "spaces" {
		switch parts[3] {
		case "canvases", "conversations":
			return strings.Join(parts[:5], "/")
		}
	}
	if strings.HasPrefix(p, "data/profile/") {
		return "data/profile"
	}
	return p
}

func (s *Service) prepareIncoming(ctx context.Context, i *installation, source string, snap *roundSnapshot) error {
	if i.name == "data/"+assistantPrefsRelative {
		if err := s.Roots.preserveModelChoice(); err != nil {
			return err
		}
	}
	v := i.incoming
	if i.oldHash != "" && (v.Deleted != 0 || len(v.Frontier) > 1) {
		trash := filepath.Join(s.Roots.Library, TrashDir, "folder-"+hashPrefix(i.oldHash), filepath.FromSlash(i.name))
		if err := safeWorkingPath(trash, s.Roots.Library); err != nil {
			return err
		}
		original, err := snap.source(ctx, i.name)
		if err != nil {
			return err
		}
		if err := copyAside(original, trash); err != nil {
			return err
		}
	}
	if v.Deleted != 0 {
		return nil
	}
	r, err := os.Open(source)
	if err != nil {
		return err
	}
	defer r.Close()
	dir := filepath.Dir(i.dest)
	if err = os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	file, err := os.CreateTemp(dir, ".receive-")
	if err != nil {
		return err
	}
	i.tmp = file.Name()
	_, err = io.Copy(file, &ctxReader{ctx, r})
	if err == nil {
		err = file.Sync()
	}
	if closeErr := file.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	stamp := time.UnixMilli(v.MTime)
	return os.Chtimes(i.tmp, stamp, stamp)
}

func (s *Service) commitEntities(ctx context.Context, snap *roundSnapshot, keys []string, combined map[string]folderEntry, staged map[string]string, next, base map[string]folderEntry, result *Result, arrived *installedFiles, ready func() error) error {
	// Publish parents before children, retire descriptors only after their
	// payloads. An interrupted removal can then leave only empty shells.
	rank := func(p string) int {
		n := 0
		switch filepath.Base(p) {
		case "space.json":
			n = 3
		case "canvas.json":
			n = 2
		case "conversation.json":
			n = 1
		}
		if combined[p].Deleted == 0 {
			return -n
		}
		return n
	}
	sort.SliceStable(keys, func(i, j int) bool { return rank(keys[i]) < rank(keys[j]) })
	var order []string
	groups := map[string][]string{}
	for _, p := range keys {
		id := entity(p)
		if groups[id] == nil {
			order = append(order, id)
		}
		groups[id] = append(groups[id], p)
	}
	for _, id := range order {
		if err := ctx.Err(); err != nil {
			return err
		}
		group := groups[id]
		changes := make([]installation, 0, len(group))
		for _, p := range group {
			v := combined[p]
			if v.Hash == snap.hashes[p] && (v.Deleted == 0 || snap.hashes[p] == "") {
				continue
			}
			if len(changes) == 0 {
				if err := ready(); err != nil {
					return err
				}
			}
			root := s.Roots.Library
			if strings.HasPrefix(p, "data/") {
				root = s.Roots.Data
			}
			abs, err := portableDestination(root, strings.SplitN(p, "/", 2)[1])
			if err != nil {
				return err
			}
			if err = safeWorkingPath(abs, root); err != nil {
				return err
			}
			i := installation{name: p, dest: abs, root: root, old: snap.files[p].revision, oldHash: snap.hashes[p], incoming: v}
			if err = s.prepareIncoming(ctx, &i, staged[v.Hash], snap); err != nil {
				if i.tmp != "" {
					os.Remove(i.tmp)
				}
				return err
			}
			if i.tmp != "" {
				defer os.Remove(i.tmp)
			}
			changes = append(changes, i)
		}
		if len(changes) > 0 {
			dirty, err := s.installGroup(ctx, changes, ready, arrived, result)
			if err != nil {
				return err
			}
			if dirty {
				s.mu.Lock()
				s.saveGeneration++
				s.cfg.PendingSave = true
				s.mu.Unlock()
				result.Partial = true
				for _, p := range group {
					if prev, ok := base[p]; ok {
						next[p] = prev
					}
				}
				continue
			}
			for _, i := range changes {
				snap.cache.installed(ctx, i, snap.stats)
			}
		}
		for _, p := range group {
			next[p] = combined[p]
		}
	}
	return nil
}

func (s *Service) installGroup(ctx context.Context, changes []installation, ready func() error, arrived *installedFiles, result *Result) (bool, error) {
	changed, closeWatch, watchErr := watchWrites(changes)
	if errors.Is(watchErr, os.ErrNotExist) {
		return true, nil
	}
	if watchErr != nil {
		return false, watchErr
	}
	defer closeWatch()
	// Hash before acquiring either the short local gate or business leases.
	// A second metadata CAS under the lease also detects equal-mtime writes.
	for j := range changes {
		i := &changes[j]
		if i.old != nil {
			at, err := changeTime(i.dest, i.old)
			if errors.Is(err, os.ErrNotExist) {
				return true, nil
			}
			if err != nil {
				return false, err
			}
			i.checkedAt = at
		}
		ok, err := i.current(ctx)
		if err != nil || !ok {
			return !ok, err
		}
	}
	if err := s.local.acquire(ctx); err != nil {
		return false, err
	}
	defer s.local.Unlock()
	dirty := false
	publish := func() error {
		if e := ready(); e != nil {
			return e
		}
		for _, i := range changes {
			if e := safeWorkingPath(i.dest, i.root); e != nil {
				return e
			}
			fi, e := os.Lstat(i.dest)
			if i.old == nil && errors.Is(e, os.ErrNotExist) {
				continue
			}
			if e != nil && !errors.Is(e, os.ErrNotExist) {
				return e
			}
			if !sameRevision(i.old, fi) {
				dirty = true
				return nil
			}
			at, e := changeTime(i.dest, fi)
			if e != nil {
				return e
			}
			if at != i.checkedAt {
				dirty = true
				return nil
			}
		}
		if e := ready(); e != nil {
			return e
		}
		if changed() {
			dirty = true
			return nil
		}
		for _, i := range changes {
			if i.incoming.Deleted != 0 {
				if e := removeWorkingFile(i.dest, i.root); e != nil {
					if os.IsNotExist(e) {
						continue
					}
					return e
				}
				result.Deleted++
			} else {
				if e := writableOperation(i.dest, func() error { return os.Rename(i.tmp, i.dest) }); e != nil {
					return e
				}
				result.Downloaded++
				result.Bytes += i.incoming.Size
			}
			arrived.recordFile(i.name)
			if rel, ok := strings.CutPrefix(i.name, "library/"); ok && strings.HasPrefix(rel, "spaces/") {
				arrived.paths[rel] = i.incoming.Deleted != 0
			}
		}
		return nil
	}
	var e error
	if s.ApplyFiles != nil {
		e = s.ApplyFiles(publish)
	} else {
		e = publish()
	}
	return dirty, e
}
