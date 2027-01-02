package datasync

import (
	"archive/zip"
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	dp "github.com/walkerkiller/coursive/daemon/internal/displayprofile"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"io"
	"log/slog"
	"os"
	"path"
	"path/filepath"
	"strings"
	"time"
)

// A backup is a zip: manifest.json first, state/library.json (the personal
// state the index keeps, see store.UserState), then the files under their
// archive paths. Files keep their modification times, which restore
// compares to decide what is newer.

const (
	backupFormat = "coursive-backup"
	manifestName = "manifest.json"
	stateName    = "state/library.json"
	// mtimes closer than this count as equal: zip keeps 2 s precision.
	timeSlack = 2 * time.Second
)

// Entry describes one file in a manifest. Times are Unix milliseconds.
type Entry struct {
	Size    int64  `json:"size"`
	MTime   int64  `json:"mtime"`
	Hash    string `json:"sha256,omitempty"`
	Deleted int64  `json:"deleted,omitempty"` // tombstone in the sync manifest
}

type BackupManifest struct {
	LibraryID      string           `json:"libraryId,omitempty"`
	ProfileOmitted bool             `json:"profile_omitted,omitempty"`
	Format         string           `json:"format"`
	Version        int              `json:"version"`
	Created        int64            `json:"created"`
	Device         string           `json:"device"`
	App            string           `json:"app"`
	Media          bool             `json:"media"`
	Files          map[string]Entry `json:"files"`
}

// Estimate is what an export would contain.
type Estimate struct {
	ProfileOmitted bool  `json:"profile_omitted,omitempty"`
	Files          int   `json:"files"`
	Bytes          int64 `json:"bytes"`
	// Media are the videos and recordings left out unless asked for.
	MediaFiles int   `json:"media_files"`
	MediaBytes int64 `json:"media_bytes"`
}

func (s *Service) Estimate() Estimate {
	var e Estimate
	// The estimate and archive expose the same warning when the profile pair is unreadable.
	library, _ := s.Roots.ScanLibrary(true)
	data, err := s.Roots.ScanData()
	e.ProfileOmitted = errors.Is(err, errProfileUnavailable)
	for _, f := range append(library, data...) {
		if IsMedia(f.Path) {
			e.MediaFiles++
			e.MediaBytes += f.Size
			continue
		}
		e.Files++
		e.Bytes += f.Size
	}
	return e
}

// stored are formats that do not shrink further.
var stored = map[string]bool{".jpg": true, ".jpeg": true, ".png": true, ".webp": true, ".gif": true,
	".zip": true, ".gz": true, ".7z": true, ".pptx": true, ".docx": true, ".xlsx": true}

// Export writes a backup archive to w.
func (s *Service) Export(ctx context.Context, w io.Writer, withMedia bool) error {
	if err := s.control.acquire(ctx); err != nil {
		return err
	}
	defer s.control.Unlock()
	// An admitted sync releases control before transfer. Drain it before
	// scanning, and keep new rounds out until the ZIP has closed.
	s.mu.Lock()
	done := s.roundDone
	s.mu.Unlock()
	if done != nil {
		select {
		case <-done:
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	return s.writeBackup(ctx, w, withMedia)
}

func (s *Service) writeBackup(ctx context.Context, w io.Writer, withMedia bool) error {
	library, err := s.Roots.ScanLibrary(withMedia)
	if err != nil {
		return err
	}
	data, err := s.Roots.ScanData()
	omitted := errors.Is(err, errProfileUnavailable)
	if err != nil && !omitted {
		return err
	}
	files := append(library, data...)
	id, err := s.Roots.archiveLibraryID()
	if err != nil {
		return err
	}
	m := BackupManifest{LibraryID: id, ProfileOmitted: omitted, Format: backupFormat, Version: 1, Created: time.Now().UnixMilli(), Device: s.deviceName(),
		App: s.App, Media: withMedia, Files: map[string]Entry{}}
	for _, f := range files {
		m.Files[f.Path] = Entry{Size: f.Size, MTime: f.ModTime.UnixMilli()}
	}
	zw := zip.NewWriter(w)
	put := func(name string, v any) error {
		b, err := json.MarshalIndent(v, "", "  ")
		if err != nil {
			return err
		}
		fw, err := zw.CreateHeader(&zip.FileHeader{Name: name, Method: zip.Deflate, Modified: time.Now()})
		if err == nil {
			_, err = fw.Write(b)
		}
		return err
	}
	if err := put(manifestName, m); err != nil {
		return err
	}
	if s.State != nil {
		st, err := s.State(ctx)
		if err != nil {
			return err
		}
		if err := put(stateName, json.RawMessage(st)); err != nil {
			return err
		}
	}
	for _, f := range files {
		if err := ctx.Err(); err != nil {
			return err
		}
		method := zip.Deflate
		if IsMedia(f.Path) || stored[strings.ToLower(path.Ext(f.Path))] {
			method = zip.Store
		}
		fw, err := zw.CreateHeader(&zip.FileHeader{Name: f.Path, Method: method, Modified: f.ModTime})
		if err != nil {
			return err
		}
		if name, ok := strings.CutPrefix(f.Path, "data/profile/"); ok {
			if err := safeWorkingPath(f.Abs, s.Roots.Data); err != nil {
				return err
			}
			b, _, err := dp.ReadLocal(f.Abs, name)
			if err != nil {
				return err
			}
			if _, err := fw.Write(b); err != nil {
				return err
			}
			continue
		}
		src, err := vault.OpenExternalFile(f.Abs)
		if err != nil {
			continue // deleted since the scan
		}
		_, err = io.Copy(fw, src)
		src.Close()
		if err != nil {
			return err
		}
	}
	return zw.Close()
}

// Preview summarizes a backup before it is restored.
type Preview struct {
	Foreign        bool   `json:"foreign,omitempty"`
	ProfileOmitted bool   `json:"profile_omitted,omitempty"`
	ID             string `json:"id"`
	Created        int64  `json:"created"`
	Device         string `json:"device"`
	App            string `json:"app"`
	Media          bool   `json:"media"`
	Files          int    `json:"files"`
	Bytes          int64  `json:"bytes"`
	New            int    `json:"new"`   // not on this device
	Newer          int    `json:"newer"` // newer in the backup
	Older          int    `json:"older"` // newer on this device
	Same           int    `json:"same"`
	// Skipped are entries outside what a backup may restore (credentials,
	// paths escaping the library).
	Skipped int  `json:"skipped"`
	State   bool `json:"state"`
}

var ErrNotBackup = errors.New("这不是 Coursive 的备份文件")

// RestoreResult reports an applied backup.
type RestoreResult struct {
	Written  int    `json:"written"`
	Kept     int    `json:"kept"`
	Bytes    int64  `json:"bytes"`
	Library  bool   `json:"library"`            // library files changed
	Data     bool   `json:"data"`               // assistant files changed
	Conflict string `json:"conflict,omitempty"` // where replaced newer files went
}

type verdict int

const (
	vNew verdict = iota
	vNewer
	vOlder
	vSame
)

func compare(base, abs string, size int64, mod time.Time) verdict {
	fi, err := workingStat(base, abs)
	if err != nil {
		return vNew
	}
	d := fi.ModTime().Sub(mod)
	switch {
	case d > timeSlack:
		return vOlder
	case d < -timeSlack:
		return vNewer
	case fi.Size() == size:
		return vSame
	}
	return vNewer
}

func openBackup(p string) (*zip.ReadCloser, BackupManifest, error) {
	var m BackupManifest
	zr, err := zip.OpenReader(p)
	if err != nil {
		return nil, m, ErrNotBackup
	}
	for _, f := range zr.File {
		if f.Name != manifestName {
			continue
		}
		rc, err := f.Open()
		if err == nil {
			err = json.NewDecoder(io.LimitReader(rc, 64<<20)).Decode(&m)
			rc.Close()
		}
		if err == nil && m.Format == backupFormat {
			if m.Version > 1 {
				zr.Close()
				return nil, m, errors.New("备份来自更新版本的 Coursive，请先升级")
			}
			return zr, m, nil
		}
		break
	}
	zr.Close()
	return nil, m, ErrNotBackup
}

func (s *Service) importPath(id string) (string, error) {
	if id == "" || strings.ContainsAny(id, `/\.`) {
		return "", os.ErrNotExist
	}
	return filepath.Join(s.Roots.Data, "imports", id+".zip"), nil
}

// Receive stores an uploaded backup and previews it.
func (s *Service) Receive(ctx context.Context, r io.Reader) (Preview, error) {
	dir := filepath.Join(s.Roots.Data, "imports")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return Preview{}, err
	}
	s.cleanImports(24 * time.Hour)
	id := fmt.Sprintf("%d", time.Now().UnixNano())
	p, _ := s.importPath(id)
	err := writeFile(s.Roots.Data, p, time.Time{}, func(f *os.File) error {
		_, err := io.Copy(f, &ctxReader{ctx, r})
		return err
	})
	if err != nil {
		return Preview{}, err
	}
	pv, err := s.Inspect(id)
	if err != nil {
		os.Remove(p)
	}
	return pv, err
}

// Inspect previews a received backup.
func (s *Service) Inspect(id string) (Preview, error) {
	p, err := s.importPath(id)
	if err != nil {
		return Preview{}, err
	}
	zr, m, err := openBackup(p)
	if err != nil {
		return Preview{}, err
	}
	defer zr.Close()
	view := s.Roots
	foreign := s.foreignArchive(m)
	if foreign {
		stage, e := blankStage(view.Library, m.LibraryID)
		if e != nil {
			return Preview{}, e
		}
		defer os.RemoveAll(stage)
		view.Library = stage
	}
	if err := view.checkArchive(zr.File, m, ""); err != nil {
		return Preview{}, err
	}
	if _, err := backupProfile(zr.File); err != nil {
		return Preview{}, fmt.Errorf("%w: %v", ErrNotBackup, err)
	}
	pv := Preview{Foreign: foreign, ProfileOmitted: m.ProfileOmitted, ID: id, Created: m.Created, Device: m.Device, App: m.App, Media: m.Media}
	for _, f := range zr.File {
		switch {
		case f.Name == manifestName:
			continue
		case f.Name == stateName:
			pv.State = true
			continue
		case strings.HasSuffix(f.Name, "/"):
			continue
		}
		abs, ok := s.Roots.Abs(f.Name)
		if !ok {
			pv.Skipped++
			continue
		}
		pv.Files++
		pv.Bytes += int64(f.UncompressedSize64)
		switch compare(s.Roots.base(f.Name), abs, int64(f.UncompressedSize64), f.Modified) {
		case vNew:
			pv.New++
		case vNewer:
			pv.Newer++
		case vOlder:
			pv.Older++
		default:
			pv.Same++
		}
	}
	return pv, nil
}

// Discard forgets a received backup.
func (s *Service) Discard(id string) {
	if p, err := s.importPath(id); err == nil {
		os.Remove(p)
	}
}

func (s *Service) cleanImports(age time.Duration) {
	ents, _ := os.ReadDir(filepath.Join(s.Roots.Data, "imports"))
	for _, e := range ents {
		if fi, err := e.Info(); err == nil && time.Since(fi.ModTime()) > age {
			os.Remove(filepath.Join(s.Roots.Data, "imports", e.Name()))
		}
	}
}

// Restore applies a received backup. In "merge" mode files newer on this
// device stay; "overwrite" takes every file from the backup and copies the
// newer local ones (library and assistant data) to the conflict folder.
func (s *Service) Restore(ctx context.Context, id, mode string) (RestoreResult, error) {
	var res RestoreResult
	if mode == "adopt" && s.Adopt != nil {
		return s.adoptArchive(ctx, id)
	}
	if mode != "merge" && mode != "overwrite" {
		return res, errors.New("未知的恢复方式")
	}
	// A running round may hold the gate for a whole library index budget plus
	// the cancellation cleanup window, so a confirmed restore waits that long.
	wait, cancel := context.WithTimeout(ctx, syncIndexTimeout+receivedRefreshTimeout)
	defer cancel()
	if err := s.acquireConfirmed(wait); err != nil {
		if ctx.Err() != nil {
			return res, ctx.Err()
		}
		return res, ErrBusy
	}
	defer s.local.Unlock()
	defer s.control.Unlock()
	checkRoots, err := s.Roots.retainIdentity()
	if err != nil {
		return res, err
	}
	p, err := s.importPath(id)
	if err != nil {
		return res, err
	}
	zr, manifest, err := openBackup(p)
	if err != nil {
		return res, err
	}
	defer zr.Close()
	if err := s.Roots.checkArchive(zr.File, manifest, mode); err != nil {
		return res, err
	}
	incoming, err := backupProfile(zr.File)
	if err != nil {
		return res, err
	}
	refreshed := false
	var state []byte
	defer func() {
		if !refreshed && checkRoots() == nil {
			s.refreshFiles(ctx, RefreshScope{Library: res.Library, Assistant: res.Data}, syncIndexTimeout)
		}
	}()
	conflicts := filepath.Join(s.Roots.Library, ConflictDir, recoveryStamp()+"-restore")
	for _, f := range zr.File {
		if err := ctx.Err(); err != nil {
			return res, err
		}
		if f.Name == stateName {
			if s.MergeState != nil {
				if f.UncompressedSize64 > 64<<20 {
					return res, ErrNotBackup
				}
				state, err = readZip(f, 64<<20)
				if err != nil {
					return res, err
				}
			}
			continue
		}
		if strings.HasPrefix(f.Name, "data/profile/") {
			continue
		}
		abs, ok := s.Roots.Abs(f.Name)
		if !ok || f.Name == manifestName {
			continue
		}
		if err := safeWorkingPath(abs, s.Roots.base(f.Name)); err != nil {
			return res, err
		}
		size := int64(f.UncompressedSize64)
		v := compare(s.Roots.base(f.Name), abs, size, f.Modified)
		if v == vSame || (v == vOlder && mode == "merge") {
			res.Kept++
			continue
		}
		if f.Name == "data/"+assistantPrefsRelative {
			if err := s.Roots.preserveModelChoice(); err != nil {
				return res, err
			}
		}
		if v == vOlder {
			if err := copyAside(s.Roots.Library, abs, keptPath(conflicts, f.Name)); err != nil {
				return res, err
			}
			res.Conflict = conflicts
		}
		err := writeFile(s.Roots.base(f.Name), abs, f.Modified, func(dst *os.File) error {
			rc, err := f.Open()
			if err != nil {
				return err
			}
			defer rc.Close()
			n, err := io.Copy(dst, io.LimitReader(rc, size+1))
			if err == nil && n != size {
				err = fmt.Errorf("%s: 备份中的文件已损坏", f.Name)
			}
			return err
		})
		if err != nil {
			return res, err
		}
		res.Written++
		res.Bytes += size
		if strings.HasPrefix(f.Name, "library/") {
			res.Library = true
		} else {
			res.Data = true
		}
	}
	if incoming != nil {
		if err := s.restoreProfile(incoming, mode, conflicts, &res); err != nil {
			return res, err
		}
	}
	if err := checkRoots(); err != nil {
		return res, err
	}
	failed := s.refreshFiles(ctx, RefreshScope{Library: res.Library, Assistant: res.Data}, syncIndexTimeout)
	refreshed = true
	if failed.Library {
		return res, errors.New("资料库索引尚未更新，请重试恢复")
	}
	if len(state) > 0 {
		changed, err := s.MergeState(ctx, state)
		if err != nil {
			return res, err
		}
		res.Library = res.Library || changed
	}
	zr.Close()
	os.Remove(p)
	return res, nil
}

func readZip(f *zip.File, limit int64) ([]byte, error) {
	rc, err := f.Open()
	if err != nil {
		return nil, err
	}
	defer rc.Close()
	return io.ReadAll(io.LimitReader(rc, limit))
}

// copyAside keeps a copy of a file that is about to be replaced.
// Repeated runs within one clock tick must retain separate recovery copies.
func recoveryStamp() string {
	return time.Now().Format("2006-01-02_150405") + "-" + rand.Text()
}

func copyAside(base, src, dst string) error {
	in, err := vault.OpenExternalFile(src)
	if err != nil {
		return err
	}
	defer in.Close()
	fi, err := in.Stat()
	if err != nil {
		return err
	}
	return writeFile(base, dst, fi.ModTime(), func(f *os.File) error {
		_, err := io.Copy(f, in)
		return err
	})
}

type ctxReader struct {
	ctx context.Context
	r   io.Reader
}

func (c *ctxReader) Read(p []byte) (int, error) {
	if err := c.ctx.Err(); err != nil {
		return 0, err
	}
	return c.r.Read(p)
}

// Treat the document and its immutable image as a single backup selection.
type archiveProfile struct {
	profile         dp.Profile
	document, image []byte
	modified        time.Time
}

func backupProfile(files []*zip.File) (*archiveProfile, error) {
	entries := map[string]*zip.File{}
	for _, f := range files {
		name, ok := strings.CutPrefix(f.Name, "data/profile/")
		if !ok || !dp.Allowed(name) {
			continue
		}
		if entries[name] != nil || !f.Mode().IsRegular() || f.UncompressedSize64 > uint64(dp.Limit(name)) {
			return nil, ErrNotBackup
		}
		entries[name] = f
	}
	if len(entries) == 0 {
		return nil, nil
	}
	read := func(name string) ([]byte, dp.Profile, error) {
		f := entries[name]
		if f == nil {
			return nil, dp.Profile{}, ErrNotBackup
		}
		rc, err := f.Open()
		if err != nil {
			return nil, dp.Profile{}, err
		}
		defer rc.Close()
		return dp.Read(rc, name)
	}
	doc, p, err := read(dp.Document)
	if err != nil {
		return nil, err
	}
	archive := &archiveProfile{profile: p, document: doc, modified: entries[dp.Document].Modified}
	if p.Kind == "file" {
		archive.image, _, err = read(p.Value)
		if err != nil {
			return nil, err
		}
	}
	return archive, nil
}

func (s *Service) restoreProfile(a *archiveProfile, mode, conflicts string, res *RestoreResult) error {
	dir := filepath.Join(s.Roots.Data, "profile")
	path := filepath.Join(dir, dp.Document)
	if err := safeWorkingPath(path, s.Roots.Data); err != nil {
		return err
	}
	_, old, err := dp.ReadLocal(path, dp.Document)
	if err != nil && !os.IsNotExist(err) {
		return err
	}
	if old.UpdatedAt >= a.profile.UpdatedAt && mode == "merge" {
		res.Kept++
		return nil
	}
	if old.UpdatedAt > a.profile.UpdatedAt {
		if err := copyAside(s.Roots.Library, path, keptPath(conflicts, "data/profile/"+dp.Document)); err != nil {
			return err
		}
		if old.Kind == "file" {
			src := filepath.Join(dir, old.Value)
			if err := safeWorkingPath(src, s.Roots.Data); err != nil {
				return err
			}
			if err := copyAside(s.Roots.Library, src, keptPath(conflicts, "data/profile/"+old.Value)); err != nil {
				return err
			}
		}
		res.Conflict = conflicts
	}
	write := func(name string, b []byte) error {
		path := filepath.Join(dir, name)
		if err := safeWorkingPath(path, s.Roots.Data); err != nil {
			return err
		}
		if err := writeFile(s.Roots.Data, path, a.modified, func(f *os.File) error { _, err := f.Write(b); return err }); err != nil {
			return err
		}
		res.Written++
		res.Bytes += int64(len(b))
		res.Data = true
		return nil
	}
	if a.image != nil {
		if err := write(a.profile.Value, a.image); err != nil {
			return err
		}
	}
	if err := write(dp.Document, a.document); err != nil {
		return err
	}
	if old.Kind == "file" && (a.profile.Kind != "file" || old.Value != a.profile.Value) {
		if err := removeWorkingFile(filepath.Join(dir, old.Value), s.Roots.Data); err != nil && !os.IsNotExist(err) {
			slog.Warn("could not retire previous avatar after restore", "err", err)
		}
	}
	return nil
}
