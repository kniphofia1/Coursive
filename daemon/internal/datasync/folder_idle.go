package datasync

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"maps"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync/atomic"

	"golang.org/x/text/unicode/norm"
)

const idleObjectBatch = 128

type idleReceipt struct {
	Device          string
	Video           bool
	Avatar          string
	Controls        map[string]fileVersion
	Directory, Base fileVersion
}

// Only the cursor changes after publication. Probes can overlap without
// retaining the service mutex during filesystem operations.
type folderBaseline struct {
	scope     folderScope
	receipt   *idleReceipt
	files     map[string]cachedFile
	objects   map[string]fileVersion
	bootstrap bootstrapReceipt
	keys      []string
	cursor    atomic.Uint64
}

func (cache *folderCache) baseline() *folderBaseline {
	keys := slices.Collect(maps.Keys(cache.Objects))
	slices.Sort(keys)
	return &folderBaseline{scope: cache.Scope, receipt: cache.Idle, files: cache.Files, objects: cache.Objects, bootstrap: cache.Bootstrap, keys: keys}
}

func (l *LocalFolder) objectDirectory() fileVersion {
	info, err := l.root.Lstat("objects")
	if err != nil || !info.IsDir() {
		return fileVersion{}
	}
	return versionOf(l.root, "objects", info)
}

func baseVersion(roots Roots, c config, library string) fileVersion {
	name := filepath.Join(roots.Data, c.baseName(library))
	info, err := os.Lstat(name)
	if err != nil || !info.Mode().IsRegular() {
		return fileVersion{}
	}
	return versionOf(nil, name, info)
}

func (r *Result) converged() bool {
	return r != nil && !r.Partial && r.Waiting == 0 && r.Error == "" && len(r.Errors) == 0
}

func (s *Service) canProbeLocked() bool {
	c := s.cfg
	last := c.Last
	return (s.idle != nil || s.restoreIdle) && !s.running && s.switchCancel == nil && s.seed == nil &&
		c.localExchange() && c.Auto && c.FullLibrary && !c.PendingSave && s.pendingSync == nil &&
		s.pendingRefreshLocked() == (RefreshScope{}) && last.converged()
}

func (s *Service) folderUnchanged(ctx context.Context) bool {
	s.mu.Lock()
	s.loadLocked()
	if !s.canProbeLocked() {
		s.mu.Unlock()
		return false
	}
	prior, c, generation, epoch := s.idle, s.cfg, s.saveGeneration, s.epoch
	s.mu.Unlock()
	if ctx.Err() != nil {
		return false
	}
	f, err := s.folderStorage(c)
	if err != nil {
		return false
	}
	defer f.close()
	local := f.localFolder()
	if local == nil {
		return false
	}
	scope, ok := s.folderScope(c, local)
	if !ok {
		return false
	}
	baseline := prior
	if prior == nil {
		marker, err := readMarker(ctx, f)
		if err != nil || marker.Version != folderVersion || c.BoundTarget != scope.Target {
			return false
		}
		scope.Library = marker.ID
		cache := scope.load(s.Roots.Data)
		if cache.Idle == nil || cache.Bootstrap.Marker != marker {
			return false
		}
		baseline = cache.baseline()
	} else {
		scope.Library = prior.scope.Library
	}
	if scope != baseline.scope || !baseline.matches(ctx, s.Roots, c, local, prior == nil) {
		return false
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if ctx.Err() != nil || s.idle != prior || generation != s.saveGeneration || epoch != s.epoch || c.Last != s.cfg.Last || !s.canProbeLocked() {
		return false
	}
	s.idle = baseline
	s.restoreIdle = false
	return true
}

func (b *folderBaseline) matches(ctx context.Context, roots Roots, c config, local *LocalFolder, cold bool) bool {
	r := b.receipt
	if r.Device != c.DeviceID || r.Video != (c.Video != nil && *c.Video) || !r.Controls["devices/"+c.DeviceID+".json"].reliable() ||
		r.Directory != local.objectDirectory() || r.Base != baseVersion(roots, c, b.scope.Library) {
		return false
	}
	boot, ok := local.bootstrapVersions(b.bootstrap.Marker)
	if !ok || boot.Mapping != b.bootstrap.Mapping || boot.Manifest != b.bootstrap.Manifest {
		return false
	}
	controls := local.controlVersions(ctx)
	if controls == nil || !maps.Equal(r.Controls, controls) {
		return false
	}
	library, err := roots.ScanLibrary(true)
	if err != nil {
		return false
	}
	data, err := roots.scanData(b, nil)
	if err != nil {
		return false
	}
	seen := make(map[string]bool, len(b.files))
	var versions idleVersions
	for _, f := range append(library, data...) {
		p := norm.NFC.String(f.Path)
		if !includeSyncFile(p, c.Video) {
			continue
		}
		v, ok := b.files[p]
		if ctx.Err() != nil || !ok || seen[p] || v.Version != versions.version(f.Abs, f.revision) {
			return false
		}
		seen[p] = true
	}
	if len(seen) != len(b.files) {
		return false
	}
	// A restarted process verifies every receipt once. Warm polls always
	// cover directory edits and rotate through in-place object changes.
	n := uint64(len(b.keys))
	if n == 0 {
		return true
	}
	count := min(n, idleObjectBatch)
	if cold {
		count = n
	}
	start := b.cursor.Add(count) - count
	for i := range count {
		h := b.keys[(start+i)%n]
		want := b.objects[h]
		if ctx.Err() != nil {
			return false
		}
		if got, err := local.version("objects/" + h); err != nil || got != want {
			return false
		}
	}
	return true
}

// Observe before reading any peer. Never establish a baseline from a second
// directory walk after publication: it could acknowledge a late arrival.
func (l *LocalFolder) controlVersions(ctx context.Context) map[string]fileVersion {
	names, err := l.devices(ctx)
	if err != nil {
		return nil
	}
	keys := []string{"library.json", "migration.json"}
	for _, name := range names {
		if strings.HasSuffix(name, ".json") {
			keys = append(keys, "devices/"+name)
		}
	}
	out := make(map[string]fileVersion, len(keys))
	for _, p := range keys {
		v, err := l.version(p)
		if errors.Is(err, os.ErrNotExist) && !strings.HasPrefix(p, "devices/") {
			continue
		}
		if err != nil || !v.reliable() {
			return nil
		}
		out[p] = v
	}
	return out
}

// The two immutable bootstrap objects are metadata, outside the working
// file inventory. Remember their verified versions and the identity of the
// initial publisher. Its live device manifest supersedes the initial one.
type bootstrapReceipt struct {
	Marker            folderMarker
	Mapping, Manifest fileVersion
	Routes            MigrationMap
	Device            string
}

func (l *LocalFolder) bootstrapVersions(m folderMarker) (bootstrapReceipt, bool) {
	a, e := l.version("objects/" + m.MappingDigest)
	if e != nil || !a.reliable() {
		return bootstrapReceipt{}, false
	}
	b, e := l.version("objects/" + m.BootstrapManifest)
	if e != nil || !b.reliable() {
		return bootstrapReceipt{}, false
	}
	return bootstrapReceipt{Marker: m, Mapping: a, Manifest: b}, true
}

func (s *Service) roundBootstrap(ctx context.Context, f *folderStorage, m folderMarker, cache *folderCache) ([]folderManifest, MigrationMap, error) {
	if cache == nil || m.Version != folderVersion {
		return s.bootstrapRecords(ctx, f, m)
	}
	versions, ok := f.localFolder().bootstrapVersions(m)
	prior := cache.Bootstrap
	if ok && prior.Marker == m && prior.Mapping == versions.Mapping && prior.Manifest == versions.Manifest && prior.Device != "" && s.validateMapping(m, prior.Routes) == nil {
		// mergeDeviceManifests reloads the full bootstrap if this slot is
		// not filled by the corresponding current device manifest.
		return []folderManifest{{Device: prior.Device}}, prior.Routes, nil
	}
	cache.Bootstrap = bootstrapReceipt{}
	manifests, mapping, err := s.bootstrapRecords(ctx, f, m)
	if err == nil && ok {
		versions.Routes = mapping
		versions.Device = manifests[0].Device
		cache.Bootstrap = versions
	}
	return manifests, mapping, err
}

// Only the publisher's own writes may amend the pre-read control set.
// Pin their versions before checking the exact bytes the round produced.
func (s *Service) finishFolder(ctx context.Context, f *folderStorage, c config, cache *folderCache, controls map[string]fileVersion, marker folderMarker, mapping MigrationMap, own string, out []byte, next map[string]folderEntry, enabled func(string) bool) {
	cache.Idle = nil
	defer cache.save(s.Roots.Data)
	l := f.localFolder()
	if marker.Version == 0 {
		encoded, _ := json.Marshal(mapping)
		v, err := l.version("library.json")
		actual, readErr := readMarker(ctx, f)
		if err != nil || !v.reliable() || readErr != nil || actual.ID != marker.ID || actual.MappingDigest != sum(encoded) || actual.BootstrapManifest != sum(out) {
			return
		}
		if controls != nil {
			controls["library.json"] = v
		}
		if _, _, err = s.roundBootstrap(ctx, f, actual, cache); err != nil {
			return
		}
	}
	receipt := &idleReceipt{Device: c.DeviceID, Video: c.Video != nil && *c.Video, Controls: controls, Directory: l.objectDirectory(), Base: baseVersion(s.Roots, c, cache.Scope.Library)}
	objects := make(map[string]fileVersion, len(cache.Files))
	boot := cache.Bootstrap
	complete := controls != nil && boot.Marker.Version == folderVersion && receipt.Directory.reliable() && receipt.Base.reliable() &&
		receipt.Directory.ID.Device == cache.Scope.Exchange.Device && boot.Mapping.ID.Device == cache.Scope.Exchange.Device && boot.Manifest.ID.Device == cache.Scope.Exchange.Device
	matched := 0
	for p, v := range next {
		if !enabled(p) || v.Deleted != 0 {
			continue
		}
		record, ok := cache.Files[p]
		object := cache.Objects[v.Hash]
		if !ok || record.Hash != v.Hash || record.Version.Size != v.Size || !object.reliable() || object.Size != v.Size {
			complete = false
			continue
		}
		matched++
		objects[v.Hash] = object
		if strings.HasPrefix(p, "data/profile/avatar-") {
			receipt.Avatar = strings.TrimPrefix(p, "data/")
		}
	}
	// Prune receipts for objects that are no longer represented locally.
	cache.Objects = objects
	if !complete || matched != len(cache.Files) || ctx.Err() != nil {
		return
	}
	v, err := l.version(own)
	if err != nil || !v.reliable() {
		return
	}
	current, err := f.get(ctx, own)
	if err != nil || !bytes.Equal(current, out) {
		return
	}
	controls[own] = v
	for _, version := range controls {
		if version.ID.Device != cache.Scope.Exchange.Device {
			return
		}
	}
	cache.Idle = receipt
	b := cache.baseline()
	s.mu.Lock()
	s.idle = b
	s.mu.Unlock()
}
