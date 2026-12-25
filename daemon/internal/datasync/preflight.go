package datasync

import (
	"context"
	"encoding/json"
	"errors"
	"io/fs"
	"net/http"
	"os"
	"path/filepath"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
)

var ErrIncomplete = errors.New("同步目录还在传输，请等待清单和对象到齐后重试。原连接已保留")

type inspectExchange struct{}

type rootLister interface {
	rootNames(context.Context) ([]string, error)
}

func (f *LocalFolder) rootNames(ctx context.Context) ([]string, error) {
	entries, err := fs.ReadDir(f.root.FS(), ".")
	var names []string
	for _, e := range entries {
		names = append(names, e.Name())
	}
	return names, err
}

func (f *WebDAV) rootNames(ctx context.Context) ([]string, error) {
	rows, err := f.dav.List(ctx, "")
	if errors.Is(err, ErrNotFound) {
		return nil, nil
	}
	var names []string
	for _, e := range rows {
		if e.Name == "objects" && e.Dir {
			members, err := f.dav.List(ctx, "objects")
			if err != nil {
				return nil, err
			}
			if len(members) == 0 {
				continue
			}
		}
		names = append(names, e.Name)
	}
	return names, err
}

func (f *AndroidSAF) rootNames(ctx context.Context) ([]string, error) {
	req, err := http.NewRequestWithContext(ctx, "GET", f.remote+"/list?path=root", nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+f.token)
	resp, err := f.request(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != 200 {
		return nil, ErrIncomplete
	}
	var names []string
	err = json.NewDecoder(http.MaxBytesReader(nil, resp.Body, 1<<20)).Decode(&names)
	return names, err
}

// Never create remote collections, probes, or objects until the lineage
// and bootstrap have been checked against the local format.
func (s *Service) preflight(ctx context.Context, f *folderStorage, c config) error {
	ctx = context.WithValue(ctx, inspectExchange{}, true)
	root, err := os.OpenRoot(s.Roots.Library)
	if err != nil {
		return err
	}
	defer root.Close()
	format, err := spaces.Inspect(root)
	if err != nil {
		return err
	}
	m, err := readMarker(ctx, f)
	if err != nil {
		return err
	}
	if m.ID == "" {
		if _, err := os.Stat(filepath.Join(s.Roots.Data, c.baseName(format.LibraryID))); err == nil {
			return errMissingMarker
		} else if !errors.Is(err, os.ErrNotExist) {
			return err
		}
		transport := f.Transport
		if lease, ok := transport.(*leasedFolder); ok {
			transport = lease.Transport
		}
		lister, ok := transport.(rootLister)
		if !ok {
			return ErrIncomplete
		}
		names, err := lister.rootNames(ctx)
		if err != nil {
			return err
		}
		for _, name := range names {
			switch name {
			case ".stfolder", ".stignore", ".stversions", ".DS_Store", "desktop.ini", "Thumbs.db":
				continue
			}
			return ErrIncomplete
		}
		return nil
	}
	if format.LibraryID != m.ID || s.Mapping != nil && s.Mapping.Library != m.ID {
		return errLineage
	}
	if m.Version != folderVersion {
		if m.Version == 4 && s.Mapping != nil {
			return nil
		}
		return errLineage
	}
	boot, _, err := s.bootstrapRecords(ctx, f, m)
	if err != nil {
		if errors.Is(err, os.ErrNotExist) {
			return ErrIncomplete
		}
		return err
	}
	combined := map[string]folderEntry{}
	for p, v := range boot[0].Files {
		combined[p] = v
	}
	names, err := f.devices(ctx)
	if err != nil {
		return err
	}
	for _, name := range names {
		if !strings.HasSuffix(name, ".json") || strings.Contains(name, "sync-conflict") {
			continue
		}
		if !validFolderPath(name) || strings.Contains(name, "/") {
			return errLineage
		}
		raw, err := f.get(ctx, "devices/"+name)
		if err != nil {
			return ErrIncomplete
		}
		var manifest folderManifest
		if json.Unmarshal(raw, &manifest) != nil || manifest.Files == nil {
			return ErrIncomplete
		}
		if manifest.Format != folderFormat || manifest.Device+".json" != name || manifest.Library != m.ID || manifest.Version < 4 || manifest.Version > folderVersion {
			return errLineage
		}
		if manifest.Version != folderVersion {
			continue
		}
		for p, entry := range manifest.Files {
			if _, ok := s.Roots.Abs(p); !ok || !portablePath(p) {
				return errLineage
			}
			if err = validateClocks(entry); err != nil {
				return err
			}
			combined[p] = combine(combined[p], entry)
		}
	}
	if err = validateFolderTransfer(combined, nil); err != nil {
		return err
	}
	return preflightObjects(ctx, f.Transport, combined)
}

// Check live references without downloading media. The actual round still
// verifies each payload. A listing alone is never an acknowledgement.
func preflightObjects(ctx context.Context, transport Transport, files map[string]folderEntry) error {
	if lease, ok := transport.(*leasedFolder); ok {
		transport = lease.Transport
	}
	known := map[string]bool{}
	switch f := transport.(type) {
	case *WebDAV:
		rows, err := f.dav.List(ctx, "objects")
		if err != nil {
			return err
		}
		for _, r := range rows {
			if !r.Dir {
				known[r.Name] = true
			}
		}
	case *AndroidSAF:
		names, err := f.objects(ctx)
		if err != nil {
			return err
		}
		known = names
	case *CloudTransport:
		names, err := f.list(ctx, "objects")
		if err != nil {
			return err
		}
		for _, name := range names {
			known[name] = true
		}
	case *LocalFolder:
		rows, err := fs.ReadDir(f.root.FS(), "objects")
		if err != nil {
			return err
		}
		for _, row := range rows {
			if row.Type().IsRegular() {
				known[row.Name()] = true
			}
		}
	default:
		return ErrIncomplete
	}
	for _, entry := range files {
		if entry.Deleted == 0 && !known[entry.Hash] {
			return ErrIncomplete
		}
	}
	return ctx.Err()
}
