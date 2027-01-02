package datasync

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"maps"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// UpgradePeer is only used before opening the first generation. Reads have
// no authority to change the remote, the original data root or its baseline.
type UpgradePeer struct {
	cfg             config
	service         *Service
	marker          folderMarker
	publishedCopies map[string]Route
}

func (s *Service) ProbeUpgrade(ctx context.Context, lineage string) (*UpgradePeer, error) {
	s.mu.Lock()
	s.loadLocked()
	cfg := s.cfg
	s.mu.Unlock()
	if !cfg.configured() || !cfg.Auto || !cfg.FullLibrary {
		return nil, nil
	}
	f, e := s.folderStorage(cfg)
	if e != nil {
		return nil, e
	}
	defer f.close()
	marker, e := readMarker(ctx, f)
	if e != nil {
		return nil, e
	}
	if marker.Version == 0 {
		return nil, nil
	}
	if lineage != "" && marker.ID != lineage {
		return nil, errLineage
	}
	peer := &UpgradePeer{cfg: cfg, service: s, marker: marker}
	if marker.Version == folderVersion {
		records, mapping, err := s.bootstrapRecords(ctx, f, marker)
		if err != nil {
			return nil, err
		}
		// Only byte-preserving copies backed by the published manifest
		// can represent offline edits to the same v4 file.
		peer.publishedCopies = make(map[string]Route)
		for old, route := range mapping.Paths {
			v := records[0].Files[route.Target]
			if route.Before == route.After && route.After == v.Hash && route.Size == v.Size && v.Deleted == 0 {
				peer.publishedCopies[old] = route
			}
		}
	}
	return peer, nil
}

func (p *UpgradePeer) ID() string   { return p.marker.ID }
func (p *UpgradePeer) Native() bool { return p.marker.Version == folderVersion }

type readOnlyExchange struct {
	remote *folderStorage
	local  *LocalFolder
}

func (r *readOnlyExchange) close() { r.remote.close(); r.local.close() }
func (r *readOnlyExchange) open(ctx context.Context, name string) (io.ReadCloser, error) {
	file, e := r.local.open(ctx, name)
	if !os.IsNotExist(e) {
		return file, e
	}
	return r.remote.open(ctx, name)
}
func (r *readOnlyExchange) devices(ctx context.Context) ([]string, error) {
	return r.remote.devices(ctx)
}
func (r *readOnlyExchange) put(ctx context.Context, name string, data io.Reader) error {
	return r.local.put(ctx, name, data)
}
func (r *readOnlyExchange) create(ctx context.Context, name string, data []byte) error {
	return r.local.create(ctx, name, data)
}

type joinedCopy struct {
	Local     Route `json:"local"`
	Published Route `json:"published"`
}

type joinedCopies map[string]joinedCopy

type joinedBase struct {
	Target   string       `json:"target,omitempty"`
	Original string       `json:"original"`
	Base     folderBase   `json:"base"`
	Copies   joinedCopies `json:"copies,omitempty"`
}

// An offline edit is a file delta, not a second bootstrap mapping. Pin the
// verified route in the private join receipt so restarts use the same map.
func (copies joinedCopies) agreedMapping(local *MigrationMap, library string) (*MigrationMap, error) {
	if len(copies) == 0 {
		return local, nil
	}
	if local == nil || local.Library != library {
		return nil, errLineage
	}
	agreed := &MigrationMap{Library: local.Library, Paths: maps.Clone(local.Paths)}
	for old, pair := range copies {
		current, ok := local.Paths[old]
		if !ok || (current != pair.Local && current != pair.Published) ||
			pair.Local.Target != pair.Published.Target || pair.Local.Before != pair.Local.After ||
			pair.Published.Before != pair.Published.After || !digestOK(pair.Published.After) || pair.Published.Size < 0 {
			return nil, errLineage
		}
		agreed.Paths[old] = pair.Published
	}
	return agreed, nil
}

func (p *UpgradePeer) verifyCopies(ctx context.Context, shadow string, mapping *MigrationMap, base folderBase) (joinedCopies, error) {
	copies := joinedCopies{}
	root, err := os.OpenRoot(shadow)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	for old, local := range mapping.Paths {
		published, ok := p.publishedCopies[old]
		if !ok || local == published {
			continue
		}
		prior := base.Files[old]
		if base.Version >= folderVersion || base.Library != mapping.Library || prior.Deleted != 0 || !digestOK(prior.Hash) ||
			local.Target != published.Target || !strings.HasPrefix(local.Target, "library/") ||
			local.Before != local.After || local.After == published.After {
			return nil, errLineage
		}
		hash, size, err := vault.Digest(ctx, root, strings.TrimPrefix(local.Target, "library/"))
		if err != nil {
			return nil, err
		}
		if hash != local.After || size != local.Size {
			return nil, errLineage
		}
		copies[old] = joinedCopy{Local: local, Published: published}
	}
	return copies, nil
}

const joinedReceipt = "migration/replication.json"

func (p *UpgradePeer) Join(ctx context.Context, shadow string, mapping *MigrationMap) error {
	if !p.Native() || mapping == nil || mapping.Library != p.ID() {
		return errLineage
	}
	dir, e := os.MkdirTemp(filepath.Dir(shadow), ".join-")
	if e != nil {
		return e
	}
	defer os.RemoveAll(dir)
	name := p.cfg.baseName(p.ID())
	current, e := p.cfg.readBase(p.service.Roots.Data, p.ID())
	if e != nil && !os.IsNotExist(e) {
		return e
	}
	var before folderBase
	if len(current) > 0 {
		if e = json.Unmarshal(current, &before); e != nil {
			return e
		}
		if e = os.WriteFile(filepath.Join(dir, name), current, 0600); e != nil {
			return e
		}
	}
	copies, e := p.verifyCopies(ctx, shadow, mapping, before)
	if e != nil {
		return e
	}
	agreed, e := copies.agreedMapping(mapping, p.ID())
	if e != nil {
		return e
	}
	remote, e := p.service.folderStorage(p.cfg)
	if e != nil {
		return e
	}
	cache, e := os.OpenRoot(dir)
	if e != nil {
		remote.close()
		return e
	}
	overlay := &readOnlyExchange{remote, &LocalFolder{cache}}
	defer overlay.close()
	svc := &Service{Roots: Roots{Library: shadow, Data: dir}, cfg: p.cfg, loaded: true, Mapping: agreed, seed: overlay}
	res, e := svc.syncFolder(ctx)
	if e != nil {
		return e
	}
	if res.Partial {
		return errors.New("incomplete peer generation")
	}
	b, e := os.ReadFile(filepath.Join(dir, name))
	if e != nil {
		return e
	}
	record := joinedBase{Target: p.cfg.targetID(), Original: sum(current), Copies: copies}
	if e = json.Unmarshal(b, &record.Base); e != nil {
		return e
	}
	// Do not discard the agent and profile baseline during a library-only join.
	if len(current) > 0 {
		for k, v := range before.Files {
			if len(k) > 5 && k[:5] == "data/" {
				record.Base.Files[k] = v
			}
		}
	}
	dst, e := os.OpenRoot(shadow)
	if e != nil {
		return e
	}
	defer dst.Close()
	return spaces.Write(dst, joinedReceipt, record)
}

// Commit the joined baseline only after the shadow is the active directory.
// Replay is safe when a process exits before publishing its device record.
func (s *Service) AdoptJoinedBase() (bool, error) {
	root, e := os.OpenRoot(s.Roots.Library)
	if e != nil {
		return false, e
	}
	defer root.Close()
	var record joinedBase
	if e = spaces.Read(root, joinedReceipt, &record); os.IsNotExist(e) || errors.Is(e, os.ErrNotExist) {
		return false, nil
	} else if e != nil {
		return false, e
	}
	f, e := spaces.Inspect(root)
	if e != nil {
		return false, e
	}
	if record.Base.Library != f.LibraryID || record.Base.Version != folderVersion || !portablePath(f.LibraryID) {
		return false, errLineage
	}
	agreed, e := record.Copies.agreedMapping(s.Mapping, f.LibraryID)
	if e != nil {
		return false, e
	}
	s.mu.Lock()
	s.loadLocked()
	cfg := s.cfg
	s.mu.Unlock()
	if record.Target != "" && record.Target != cfg.targetID() {
		return false, nil
	}
	s.Mapping = agreed
	name := filepath.Join(s.Roots.Data, cfg.baseName(f.LibraryID))
	old, e := cfg.readBase(s.Roots.Data, f.LibraryID)
	if e != nil && !os.IsNotExist(e) {
		return false, e
	}
	if sum(old) != record.Original {
		return false, nil
	}
	b, e := json.Marshal(record.Base)
	if e != nil {
		return false, e
	}
	if e = writeFile(s.Roots.Data, name, time.Time{}, func(file *os.File) error { _, e := io.Copy(file, bytes.NewReader(b)); return e }); e != nil {
		return false, e
	}
	return true, s.MarkPending()
}
