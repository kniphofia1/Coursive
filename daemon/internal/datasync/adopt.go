package datasync

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"os"
	"path/filepath"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

var ErrConfirmJoin = errors.New("此设备有其他资料。加入前会将本机资料库完整保留在同级目录，是否继续？")

// Candidate is owned by the generation controller once admitted. The live
// generation never opens the staged index or publishes its device manifest.
type Candidate struct {
	Root      string
	Automatic bool
	Connect   func() error
}

func (r Roots) Blank() bool {
	root, e := os.OpenRoot(r.Library)
	if e != nil {
		return false
	}
	defer root.Close()
	g, e := spaces.Open(root)
	if e != nil || len(g.Spaces) != 1 || len(g.Canvases)+len(g.Conversations)+len(g.Materials) != 0 {
		return false
	}
	p := g.Personal()
	if p.ID == "" || p.Title != "个人空间" || p.State != "active" || len(p.Sources) != 0 {
		return false
	}
	files, e := r.ScanLibrary(true)
	return e == nil && len(files) == 1 && files[0].Path == "library/"+p.Dir()+"/space.json"
}

func blankStage(parent, id string) (string, error) {
	if len(id) != 32 && len(id) != 64 {
		return "", ErrNotBackup
	}
	if _, e := hex.DecodeString(id); e != nil {
		return "", ErrNotBackup
	}
	base, _, e := vault.ExternalParent(parent)
	if e != nil {
		return "", e
	}
	defer base.Close()
	name := ".coursive-join-" + rand.Text()
	if e = base.Mkdir(name, 0700); e != nil {
		return "", e
	}
	root, e := vault.Directory(base, name, false)
	if e == nil {
		defer root.Close()
		if e = root.Mkdir("spaces", 0700); e == nil {
			e = spaces.Write(root, spaces.Marker, spaces.Format{Version: spaces.Version, LibraryID: id})
		}
	}
	if e != nil {
		base.RemoveAll(name)
		return "", e
	}
	return filepath.Join(base.Name(), name), nil
}

func (s *Service) stageJoin(ctx context.Context, f *folderStorage, c config, in Settings, epoch uint64) error {
	m, e := readMarker(ctx, f)
	if e != nil {
		return e
	}
	current, e := s.Roots.archiveLibraryID()
	if e != nil || current == m.ID || m.Version != folderVersion {
		return errLineage
	}
	if !in.Adopt && !s.Roots.Blank() {
		return ErrConfirmJoin
	}
	stage, e := blankStage(s.Roots.Library, m.ID)
	if e != nil {
		return e
	}
	keep := false
	defer func() {
		if !keep {
			os.RemoveAll(stage)
		}
	}()
	tmp, e := os.MkdirTemp(s.Roots.Data, ".join-data-")
	if e != nil {
		return e
	}
	defer os.RemoveAll(tmp)
	cache, e := os.OpenRoot(tmp)
	if e != nil {
		return e
	}
	defer cache.Close()
	var device [6]byte
	rand.Read(device[:])
	c.DeviceID = hex.EncodeToString(device[:])
	c.BoundTarget = c.targetID()
	c.PendingSave = true
	shadow := &Service{Roots: Roots{Library: stage, Data: tmp}, loaded: true, cfg: c, seed: &readOnlyExchange{f, &LocalFolder{cache}}}
	result, e := shadow.syncFolder(ctx)
	if e != nil {
		return e
	}
	if result.Partial || result.Waiting != 0 {
		return ErrIncomplete
	}
	base := c.baseName(m.ID)
	data, e := os.ReadFile(filepath.Join(tmp, base))
	if e != nil {
		return e
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if ctx.Err() != nil || s.epoch != epoch {
		return context.Canceled
	}
	e = s.admit(stage, !in.Adopt, func() error {
		if e := filecommit.WriteFile(filepath.Join(s.Roots.Data, base), data, 0600); e != nil {
			return e
		}
		return (&Service{Roots: s.Roots}).persistConfigLocked(c)
	})
	keep = e == nil
	return e
}

func (s *Service) admit(stage string, automatic bool, connect func() error) error {
	root, e := os.OpenRoot(stage)
	if e != nil {
		return e
	}
	g, e := spaces.Open(root)
	root.Close()
	if e != nil {
		return e
	}
	if g.Personal().ID == "" {
		return ErrIncomplete
	}
	return s.Adopt(Candidate{stage, automatic, connect})
}

// An explicit foreign restore is confined to the portable library. Device
// settings, daemon credentials and the previous generation remain separate.
func (s *Service) adoptArchive(ctx context.Context, id string) (RestoreResult, error) {
	var result RestoreResult
	p, e := s.importPath(id)
	if e != nil {
		return result, e
	}
	z, m, e := openBackup(p)
	if e != nil {
		return result, e
	}
	defer z.Close()
	current, e := s.Roots.archiveLibraryID()
	if e != nil || current == m.LibraryID {
		return result, ErrNotBackup
	}
	stage, e := blankStage(s.Roots.Library, m.LibraryID)
	if e != nil {
		return result, e
	}
	defer func() {
		if stage != "" {
			os.RemoveAll(stage)
		}
	}()
	tmp, e := os.MkdirTemp(s.Roots.Data, ".restore-data-")
	if e != nil {
		return result, e
	}
	defer os.RemoveAll(tmp)
	shadow := &Service{Roots: Roots{Library: stage, Data: tmp}}
	dest, _ := shadow.importPath(id)
	if e = os.Mkdir(filepath.Dir(dest), 0700); e != nil {
		return result, e
	}
	if e = os.Link(p, dest); e != nil {
		return result, e
	}
	result, e = shadow.Restore(ctx, id, "overwrite")
	if e != nil {
		return result, e
	}
	if ctx.Err() != nil {
		return result, ctx.Err()
	}
	e = s.admit(stage, false, func() error { return nil })
	if e == nil {
		stage = ""
	}
	return result, e
}

func (s *Service) foreignArchive(m BackupManifest) bool {
	if s.Adopt == nil || strings.TrimSpace(m.LibraryID) == "" {
		return false
	}
	id, e := s.Roots.archiveLibraryID()
	return e == nil && id != m.LibraryID
}
