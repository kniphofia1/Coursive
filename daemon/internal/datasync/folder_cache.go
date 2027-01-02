package datasync

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/json"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

type fileID struct{ Device, Inode uint64 }
type fileVersion struct {
	ID                 fileID
	Size, Mtime, Ctime int64
}

func (v fileVersion) reliable() bool {
	return v.ID.Inode != 0 && v.Ctime != 0
}

type cachedFile struct {
	Version fileVersion
	Hash    string
}

type folderScope struct {
	Target, Library            string
	Working, Private, Exchange fileID
	Format                     fileVersion
}

// Cache positive evidence per mounted volume for this service. An individual
// file can legitimately have a whole-second change time. Never write probes
// into an exchange or reuse versions from unprobed nested mounts.
type volumeCapabilities struct {
	mu      sync.Mutex
	precise map[uint64]bool
}

func (v *volumeCapabilities) supports(roots ...fileVersion) bool {
	v.mu.Lock()
	defer v.mu.Unlock()
	if v.precise == nil {
		v.precise = make(map[uint64]bool)
	}
	for _, root := range roots {
		if !root.reliable() {
			return false
		}
		if root.Ctime%changeTimeTicks != 0 {
			v.precise[root.ID.Device] = true
		}
	}
	for _, root := range roots {
		if !v.precise[root.ID.Device] {
			return false
		}
	}
	return true
}

func (c *folderCache) accepts(p string, version fileVersion) bool {
	if c == nil || !version.reliable() {
		return false
	}
	root := c.Scope.Working
	if strings.HasPrefix(p, "data/") {
		root = c.Scope.Private
	}
	return root.Device == version.ID.Device
}

func (c config) localExchange() bool {
	return c.Kind == "folder" && c.LocalFolder != "" && c.BridgeURL == "" && c.URL == "" && !c.BackupOnly
}

// Capture the roots and local lineage before reading the exchange marker.
// A remounted grant can resolve the same bookmark to a different directory.
func (s *Service) folderScope(c config, local *LocalFolder) (folderScope, bool) {
	r := s.Roots
	var probes []fileVersion
	var scope folderScope
	scope.Target = c.targetID()
	for _, dir := range []struct {
		name string
		id   *fileID
	}{
		{r.Library, &scope.Working}, {r.Data, &scope.Private},
	} {
		root, err := vault.OpenExternalRoot(dir.name)
		if err != nil {
			return scope, false
		}
		defer root.Close()
		info, err := root.Stat(".")
		if err != nil || !info.IsDir() {
			return scope, false
		}
		v := versionOf(root, ".", info)
		probes = append(probes, v)
		*dir.id = v.ID
		if dir.id.Inode == 0 {
			return scope, false
		}
	}
	if local != nil {
		info, err := local.root.Stat(".")
		if err != nil || !info.IsDir() {
			return scope, false
		}
		v := versionOf(local.root, ".", info)
		scope.Exchange = v.ID
		probes = append(probes, v)
	}
	root, err := vault.OpenExternalRoot(r.Library)
	if err != nil {
		return scope, false
	}
	defer root.Close()
	info, err := root.Lstat(spaces.Marker)
	if err != nil || !info.Mode().IsRegular() {
		return scope, false
	}
	scope.Format = versionOf(root, spaces.Marker, info)
	return scope, scope.Format.ID.Device == scope.Working.Device && s.volumes.supports(append(probes, scope.Format)...)
}

// Disposable private receipts. Bump the version when validation rules change.
// No entry is authoritative for deletion, lineage or a destination CAS.
const folderCacheVersion = 2
const maxCacheSize = 128 << 20

type folderCache struct {
	Version   int
	Scope     folderScope
	Files     map[string]cachedFile
	Objects   map[string]fileVersion
	Graph     graphReceipt
	Indexes   map[string]string
	Bootstrap bootstrapReceipt
	Idle      *idleReceipt
}

func (scope folderScope) cacheName() string {
	return "folder-cache-" + sum([]byte(scope.Library+"/"+scope.Target))
}

func (scope folderScope) load(data string) *folderCache {
	cold := &folderCache{Version: folderCacheVersion, Scope: scope, Files: make(map[string]cachedFile), Objects: make(map[string]fileVersion)}
	root, err := os.OpenRoot(data)
	if err != nil {
		return cold
	}
	defer root.Close()
	name := scope.cacheName()
	info, err := root.Lstat(name)
	if err != nil || !info.Mode().IsRegular() || info.Size() <= sha256.Size || info.Size() > maxCacheSize {
		return cold
	}
	f, err := root.Open(name)
	if err != nil {
		return cold
	}
	defer f.Close()
	pinned, err := f.Stat()
	if err != nil || !sameRevision(info, pinned) {
		return cold
	}
	raw := make([]byte, info.Size())
	if _, err = io.ReadFull(f, raw); err != nil {
		return cold
	}
	payload := raw[sha256.Size:]
	checksum := sha256.Sum256(payload)
	var c folderCache
	if !bytes.Equal(raw[:sha256.Size], checksum[:]) || json.Unmarshal(payload, &c) != nil {
		return cold
	}
	if c.Version != folderCacheVersion || c.Scope != scope || c.Files == nil || c.Objects == nil {
		return cold
	}
	return &c
}

func (c *folderCache) save(data string) {
	b, err := json.Marshal(c)
	if err != nil || len(b)+sha256.Size > maxCacheSize {
		return
	}
	checksum := sha256.Sum256(b)
	// Cache write failures cost a cold scan, never a failed publication.
	_ = filecommit.WriteFile(filepath.Join(data, c.Scope.cacheName()), append(checksum[:], b...), 0600)
}

// Optional instrumentation for the real I/O paths in regression tests.
type folderIO struct {
	localBytes, copies, objectBytes, directories int64
}

func (c *folderCache) installed(ctx context.Context, i installation, stats *folderIO) {
	if c == nil {
		return
	}
	delete(c.Files, i.name)
	if i.incoming.Deleted != 0 {
		return
	}
	// Only recheck the particular files just installed. The application may
	// have edited them immediately after the installation gate was released.
	dir, err := workingParent(i.root, i.dest, false)
	if err != nil {
		return
	}
	defer dir.Close()
	name := filepath.Base(i.dest)
	info, err := dir.Lstat(name)
	if err != nil || !info.Mode().IsRegular() || info.Size() != i.incoming.Size {
		return
	}
	v := versionOf(dir, name, info)
	if !c.accepts(i.name, v) {
		return
	}
	f, err := dir.Open(name)
	if err != nil {
		return
	}
	defer f.Close()
	pinned, err := f.Stat()
	if err != nil || !sameRevision(info, pinned) {
		return
	}
	var src io.Reader = f
	if stats != nil {
		src = countedReader{f, &stats.localBytes}
	}
	if copyVerified(ctx, io.Discard, src, info.Size(), i.incoming.Hash) != nil {
		return
	}
	after, err := dir.Lstat(name)
	if err == nil && sameRevision(info, after) && versionOf(dir, name, after) == v {
		c.Files[i.name] = cachedFile{v, i.incoming.Hash}
	}
}
