package datasync

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strconv"

	dp "github.com/walkerkiller/coursive/daemon/internal/displayprofile"
	"golang.org/x/text/unicode/norm"
)

// Working files remain mutable. Only source exposes paths to consumers that
// need bytes. With a cache hit, no private directory exists until that point.
type roundSnapshot struct {
	data     string
	lease    *snapshotLease
	sequence int
	files    map[string]File
	hashes   map[string]string
	lazy     map[string]fileVersion
	cache    *folderCache
	stats    *folderIO
	profile  dp.Profile
}

func (s *roundSnapshot) close() {
	if s.lease != nil {
		s.lease.close()
	}
}

func (s *Service) snapshot(ctx context.Context, video *bool, cache *folderCache) (*roundSnapshot, error) {
	s.setProgress(&Progress{Step: "检查本地文件"})
	library, err := s.scanWorking(ctx, cache)
	if err != nil {
		return nil, err
	}
	var doc []byte
	data, scanErr := s.Roots.scanData(nil, &doc)
	if scanErr != nil && !errors.Is(scanErr, errProfileUnavailable) {
		return nil, scanErr
	}
	all := append(library, data...)
	snap := &roundSnapshot{data: s.Roots.Data, files: make(map[string]File, len(all)), hashes: make(map[string]string, len(all)), lazy: make(map[string]fileVersion), cache: cache, stats: s.folderIO}
	var previous map[string]cachedFile
	if cache != nil {
		previous = cache.Files
		cache.Files = make(map[string]cachedFile, len(all))
	}
	ok := false
	defer func() {
		if !ok {
			snap.close()
		}
	}()
	for i, f := range all {
		if i%50 == 0 {
			s.setProgress(&Progress{Step: "检查本地文件", Done: i, Total: len(all)})
		}
		if err = ctx.Err(); err != nil {
			return nil, err
		}
		f.Path = norm.NFC.String(f.Path)
		if !includeSyncFile(f.Path, video) {
			continue
		}
		if _, found := snap.files[f.Path]; found {
			return nil, fmt.Errorf("同步路径重名：%s", f.Path)
		}
		v := versionOf(nil, f.Abs, f.revision)
		old := previous[f.Path]
		digest := old.Hash
		if cache.accepts(f.Path, v) && v == old.Version && digestOK(digest) {
			snap.lazy[f.Path] = v
		} else {
			digest, err = snap.capture(ctx, &f, v, !IsMedia(f.Path))
			if err != nil {
				return nil, err
			}
			if IsMedia(f.Path) {
				snap.lazy[f.Path] = v
			}
		}
		if f.Path == profilePath {
			// ScanData already validated the selected avatar. Bind its document
			// bytes to this exact snapshot before using any profile decisions.
			if sum(doc) != digest {
				return nil, errProfileUnavailable
			}
			snap.profile, err = dp.ValidateFile(dp.Document, doc)
			if err != nil {
				return nil, errProfileUnavailable
			}
		}
		if cache.accepts(f.Path, v) {
			cache.Files[f.Path] = cachedFile{v, digest}
		}
		snap.files[f.Path] = f
		snap.hashes[f.Path] = digest
	}
	s.setProgress(&Progress{Step: "检查本地文件", Done: len(all), Total: len(all)})
	ok = true
	return snap, scanErr
}

// Capture lazily for index parsing and conflict backups. A stale digest must
// never authorize reading a later revision under the old name.
func (s *roundSnapshot) source(ctx context.Context, p string) (string, error) {
	f, ok := s.files[p]
	if !ok {
		return "", os.ErrNotExist
	}
	if v, lazy := s.lazy[p]; lazy {
		h, err := s.capture(ctx, &f, v, true)
		if err != nil {
			return "", err
		}
		if h != s.hashes[p] {
			return "", errObjectMismatch
		}
		s.files[p] = f
		delete(s.lazy, p)
	}
	return f.Abs, nil
}

func matchesVersion(name string, before os.FileInfo, v fileVersion) bool {
	now, err := os.Lstat(name)
	return err == nil && now.Mode().IsRegular() && sameRevision(before, now) && (!v.reliable() || versionOf(nil, name, now) == v)
}

func (s *roundSnapshot) capture(ctx context.Context, f *File, v fileVersion, retain bool) (string, error) {
	original := f.Abs
	r, err := os.Open(original)
	if err != nil {
		return "", err
	}
	defer r.Close()
	fi, err := r.Stat()
	if err != nil {
		return "", err
	}
	if !sameRevision(f.revision, fi) || !matchesVersion(original, fi, v) {
		return "", fmt.Errorf("file changed while scanning %s", f.Path)
	}
	hash := sha256.New()
	var w io.Writer = hash
	var out *os.File
	if retain {
		if s.lease == nil {
			s.lease, err = newSnapshotLease(s.data)
			if err != nil {
				return "", err
			}
			if s.stats != nil {
				s.stats.directories++
			}
		}
		s.sequence++
		dst := filepath.Join(s.lease.name, strconv.Itoa(s.sequence))
		out, err = s.lease.root.OpenFile(dst, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
		if err != nil {
			return "", err
		}
		w = io.MultiWriter(hash, out)
		f.Abs = filepath.Join(s.data, dst)
		if s.stats != nil {
			s.stats.copies++
		}
	}
	n, err := io.Copy(w, &ctxReader{ctx, r})
	if s.stats != nil {
		s.stats.localBytes += n
	}
	if out != nil {
		err = errors.Join(err, out.Close())
	}
	if err != nil {
		return "", err
	}
	after, err := r.Stat()
	if err != nil {
		return "", err
	}
	if n != f.Size || !sameRevision(fi, after) || !matchesVersion(original, fi, v) {
		return "", fmt.Errorf("file changed while reading %s", f.Path)
	}
	return hex.EncodeToString(hash.Sum(nil)), nil
}

func sameRevision(before, after os.FileInfo) bool {
	return before != nil && after != nil && os.SameFile(before, after) && before.Size() == after.Size() && before.ModTime().Equal(after.ModTime())
}
