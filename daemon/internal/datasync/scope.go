// Package datasync moves a user's data between devices: backup archives to
// export and restore, and a full-library exchange over a directory, SAF or WebDAV.
// Contract: docs/specs/0014-data-sync-and-backup.md
package datasync

import (
	"crypto/rand"
	"errors"
	"fmt"
	dp "github.com/walkerkiller/coursive/daemon/internal/displayprofile"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"golang.org/x/text/unicode/norm"
	"io/fs"
	"os"
	"path"
	"path/filepath"
	"runtime"
	"sort"
	"strings"
	"time"
)

// Paths inside an archive or the sync tree are slash separated and start
// with "library/" (the course library) or "data/" (the assistant's data).

// media are the large files that come back by downloading the lecture again.
var media = map[string]bool{
	".mp4": true, ".m4v": true, ".mkv": true, ".webm": true, ".flv": true, ".ts": true, ".mov": true,
	".mp3": true, ".m4a": true, ".aac": true, ".wav": true, ".flac": true, ".ogg": true, ".opus": true,
}

func isVideo(rel string) bool {
	switch strings.ToLower(path.Ext(rel)) {
	case ".mp4", ".m4v", ".mkv", ".webm", ".flv", ".ts", ".mov", ".avi", ".mpeg", ".mpg":
		return true
	}
	return false
}

// All non-video portable files (including recorded audio) are synchronized.
func includeSyncFile(rel string, video *bool) bool { return !isVideo(rel) || video != nil && *video }

// IsMedia reports whether rel is a video or audio file.
func IsMedia(rel string) bool { return media[strings.ToLower(path.Ext(rel))] }

// Only named v5 entities enter replication or backups. Validate directory
// boundaries before walking them so even an unreadable private cache stays local.
func libraryFile(rel string, withMedia bool) bool {
	if rel == "migration-aliases.json" {
		return true
	}
	rel = norm.NFC.String(rel)
	if !portablePath(rel) || !withMedia && IsMedia(rel) {
		return false
	}
	parts := strings.Split(rel, "/")
	if len(parts) < 3 || parts[0] != "spaces" || !spaces.IsDirectoryKey(parts[1]) {
		return false
	}
	for _, seg := range parts {
		switch strings.ToLower(seg) {
		case "library.migrating", "library.v4.bak", "library.db", "device.db", "learning.db", "sync.json", "keys.json", "seal.key", "auth.json":
			return false
		}
		if strings.HasPrefix(seg, ".") || strings.HasSuffix(seg, ".db-shm") || strings.HasSuffix(seg, ".db-wal") || strings.HasSuffix(seg, ".part") || strings.HasSuffix(seg, ".part.json") || strings.HasSuffix(seg, ".tmp") || strings.HasSuffix(seg, ".moving") {
			return false
		}
	}
	switch parts[2] {
	case "space.json", "activity.json":
		return len(parts) == 3
	case "materials":
		return len(parts) >= 4
	case "activity", "quizzes":
		return len(parts) == 4 && strings.HasSuffix(parts[3], ".json")
	case "conversations":
		if len(parts) != 5 || !digestOK(parts[3]) {
			return false
		}
		switch parts[4] {
		case "conversation.json", "tree.json", "turns.jsonl":
			return true
		}
	case "canvases":
		if len(parts) < 5 || !spaces.IsDirectoryKey(parts[3]) {
			return false
		}
		switch parts[4] {
		case "canvas.json", "study-memory.json", "memory.md", "memory.md.edited", "reading.json":
			return len(parts) == 5
		case "study-parts", "drafts", "study-assets", "study-drafts", "desk-drafts", "reading", "study-reading", "study-memory", "materials":
			return len(parts) >= 6
		}
	}
	return false
}

// dataFiles are the assistant's portable data under the data directory.
// Credentials (keys, sessions, sealed tokens and seal.key), caches and
// device settings stay on the device: sealed values cannot be opened on
// another one anyway.
var dataFiles = []string{
	assistantPrefsRelative, // model-choice.json stays on this installation
	sessionIndexRelative,
	taskIndexRelative,
	"agent/tasks-runs.jsonl",
	"agent/usage.jsonl",
}

var dataDirs = []string{"agent/bot", "profile", "agent/attachments"}

// File is one file of the data set.
type File struct {
	revision fs.FileInfo
	Path     string    // "library/…" or "data/…"
	Abs      string    // on this device
	Size     int64     //
	ModTime  time.Time //
}

// Roots locates the data on this device.
type Roots struct {
	Library string
	Data    string
}

func (r Roots) base(p string) string {
	if strings.HasPrefix(p, "data/") {
		return r.Data
	}
	return r.Library
}

// Abs maps an archive path to this device; false for paths outside the set.
func (r Roots) Abs(p string) (string, bool) {
	if !portablePath(norm.NFC.String(p)) || p != path.Clean(p) || strings.Contains(p, "\\") || strings.HasPrefix(p, "/") {
		return "", false
	}
	switch {
	case strings.HasPrefix(p, "library/"):
		rel := strings.TrimPrefix(p, "library/")
		if rel == "" || !libraryFile(rel, true) {
			return "", false
		}
		return filepath.Join(r.Library, filepath.FromSlash(rel)), true
	case strings.HasPrefix(p, "data/"):
		rel := strings.TrimPrefix(p, "data/")
		if !dataAllowed(rel) {
			return "", false
		}
		return filepath.Join(r.Data, filepath.FromSlash(rel)), true
	}
	return "", false
}

func dataAllowed(rel string) bool {
	if strings.HasPrefix(rel, pool) {
		return validAttachmentPath(rel)
	}
	if name, ok := strings.CutPrefix(rel, "profile/"); ok {
		return dp.Allowed(name)
	}
	for _, f := range dataFiles {
		if rel == f {
			return true
		}
	}
	switch rel {
	case "agent/bot/bot.json", "agent/bot/proposals.json", "agent/bot/runs.jsonl":
		return true
	}
	if !portablePath(norm.NFC.String(rel)) {
		return false
	}
	for _, part := range strings.Split(rel, "/") {
		if strings.HasPrefix(part, ".") {
			return false
		}
	}
	if strings.HasPrefix(rel, "agent/bot/memory/") {
		return strings.HasSuffix(rel, ".md") || strings.HasSuffix(rel, ".md.edited")
	}
	return false
}

// An empty mount point cannot establish a deletion of the last library files.
func (r Roots) checkLibraryBaseline(base map[string]folderEntry, local map[string]File) error {
	for p := range local {
		if strings.HasPrefix(p, "library/") {
			return nil
		}
	}
	for p, v := range base {
		if strings.HasPrefix(p, "library/") && v.Deleted == 0 {
			return fmt.Errorf("资料库目录当前为空或未就绪，已阻止发布批量删除")
		}
	}
	return nil
}

// ScanLibrary lists the library's files, sorted by path.
func (r Roots) ScanLibrary(withMedia bool) ([]File, error) {
	return r.scanLibrary(".", withMedia)
}

func (r Roots) scanLibrary(start string, withMedia bool) ([]File, error) {
	root, err := vault.OpenExternalRoot(r.Library)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	var out []File
	err = fs.WalkDir(root.FS(), start, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel := p
		if d.IsDir() {
			if rel == "." || rel == "spaces" {
				return nil
			}
			if strings.HasPrefix(d.Name(), ".") || !strings.HasPrefix(rel, "spaces/") {
				return filepath.SkipDir
			}
			// No descendant of a private space cache can pass libraryFile.
			switch strings.Count(rel, "/") {
			case 1:
				if !spaces.IsDirectoryKey(norm.NFC.String(d.Name())) {
					return filepath.SkipDir
				}
			case 2:
				switch d.Name() {
				case "materials", "canvases", "conversations", "activity", "quizzes":
				default:
					return filepath.SkipDir
				}
			}
			return nil
		}
		if !d.Type().IsRegular() || !libraryFile(rel, withMedia) {
			return nil
		}
		fi, err := d.Info()
		if err != nil {
			return err
		}
		if strings.Contains(rel, "/study-assets/chat-attachments/") && fi.Size() > 20<<20 {
			return nil
		}
		out = append(out, File{revision: fi, Path: "library/" + rel, Abs: filepath.Join(r.Library, filepath.FromSlash(rel)), Size: fi.Size(), ModTime: fi.ModTime()})
		return nil
	})
	sort.Slice(out, func(i, j int) bool { return out[i].Path < out[j].Path })
	return out, err
}

var errProfileUnavailable = errors.New("个人资料或头像不可用，本轮已跳过此资料。请检查资料或重新选择头像后重试")

// ScanData lists portable files; an unreadable subtree is not a deletion.
func (r Roots) ScanData() ([]File, error) {
	return r.scanData(nil, nil)
}

// With an idle baseline, a matching profile document selects the same
// avatar as the last validated scan. Never parse user data on the idle path.
func (r Roots) scanData(idle *folderBaseline, document *[]byte) ([]File, error) {
	data, err := vault.OpenExternalRoot(r.Data)
	if err != nil {
		return nil, err
	}
	defer data.Close()
	var out []File
	var profileErr error
	add := func(rel string) error {
		p := filepath.Join(r.Data, filepath.FromSlash(rel))
		fi, err := data.Lstat(filepath.FromSlash(rel))
		if err != nil {
			return err
		}
		if fi.Mode().IsRegular() && !(strings.HasPrefix(rel, blobs) && fi.Size() > 20<<20) {
			out = append(out, File{revision: fi, Path: "data/" + rel, Abs: p, Size: fi.Size(), ModTime: fi.ModTime()})
		}
		return nil
	}
	for _, f := range dataFiles {
		if err := safeWorkingPath(filepath.Join(r.Data, filepath.FromSlash(f)), r.Data); err != nil {
			return nil, err
		}
		if err := add(f); err != nil && !os.IsNotExist(err) {
			return out, err
		}
	}
	for _, d := range dataDirs {
		root := filepath.Join(r.Data, filepath.FromSlash(d))
		if err := safeWorkingPath(root, r.Data); err != nil {
			return nil, err
		}
		if d == "profile" {
			doc := filepath.Join(root, dp.Document)
			if idle != nil {
				info, err := data.Lstat(filepath.Join(d, dp.Document))
				if os.IsNotExist(err) {
					continue
				}
				if err != nil || !info.Mode().IsRegular() || versionOf(data, filepath.Join(d, dp.Document), info) != idle.files[profilePath].Version {
					return nil, errProfileUnavailable
				}
				if err := add("profile/" + dp.Document); err != nil {
					return nil, err
				}
				if idle.receipt.Avatar != "" {
					if err := add(idle.receipt.Avatar); err != nil {
						return nil, err
					}
				}
				continue
			}
			b, profile, err := dp.ReadLocal(doc, dp.Document)
			if os.IsNotExist(err) {
				continue
			}
			if err == nil && profile.Kind == "file" {
				_, _, err = dp.ReadLocal(filepath.Join(root, profile.Value), profile.Value)
			}
			if err != nil {
				profileErr = fmt.Errorf("%w: %v", errProfileUnavailable, err)
				continue
			}
			if document != nil {
				*document = b
			}
			if err := add("profile/" + dp.Document); err != nil {
				return nil, err
			}
			if profile.Kind == "file" {
				if err := add("profile/" + profile.Value); err != nil {
					return nil, err
				}
			}
			continue
		}
		err := fs.WalkDir(data.FS(), d, func(rel string, e fs.DirEntry, err error) error {
			if err != nil {
				if rel == d && os.IsNotExist(err) {
					return nil
				}
				return err
			}
			if e.IsDir() && d == "agent/attachments" {
				key := rel + "/"
				if rel == d || key == blobs || strings.HasPrefix(key, blobs) && shardName.MatchString(strings.TrimSuffix(strings.TrimPrefix(key, blobs), "/")) {
					return nil
				}
				return filepath.SkipDir
			}
			if e.IsDir() && rel != d && (strings.HasPrefix(e.Name(), ".") || d == "agent/bot" && !strings.HasPrefix(rel, "agent/bot/memory")) {
				return filepath.SkipDir
			}
			if e.Type().IsRegular() && dataAllowed(rel) {
				return add(rel)
			}
			return nil
		})
		if err != nil {
			return out, err
		}
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Path < out[j].Path })
	return out, profileErr
}

// writeFile replaces dst atomically with the bytes from fill.
func writeFile(base, dst string, mod time.Time, fill func(f *os.File) error) error {
	stage, err := stageFile(base, dst, mod, fill)
	if err != nil {
		return err
	}
	defer stage.discard()
	return stage.publish()
}

// A group may stage many files before the commit gate. Retain file
// identity instead of holding an open descriptor for each destination.
type stagedFile struct {
	base, dst, tmp string
	info           os.FileInfo
}

func stageFile(base, dst string, mod time.Time, fill func(*os.File) error) (*stagedFile, error) {
	dir, err := workingParent(base, dst, true)
	if err != nil {
		return nil, err
	}
	defer dir.Close()
	s := &stagedFile{base: base, dst: dst, tmp: ".sync-" + rand.Text()}
	f, err := dir.OpenFile(s.tmp, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if err != nil {
		return nil, err
	}
	s.info, err = f.Stat()
	if err == nil {
		err = fill(f)
	}
	if err == nil && !mod.IsZero() {
		if err = s.check(dir); err == nil {
			err = dir.Chtimes(s.tmp, mod, mod)
		}
	}
	if err == nil {
		err = f.Sync()
	}
	if err = errors.Join(err, f.Close()); err != nil {
		dir.Remove(s.tmp)
		return nil, err
	}
	return s, nil
}

func (s *stagedFile) check(dir *os.Root) error {
	current, err := dir.Lstat(s.tmp)
	if err != nil {
		return err
	}
	if !current.Mode().IsRegular() || !os.SameFile(s.info, current) {
		return errors.New("同步暂存文件已变化，已中止写入")
	}
	return nil
}

func (s *stagedFile) discard() {
	if s.tmp != "" {
		if dir, err := workingParent(s.base, s.dst, false); err == nil {
			defer dir.Close()
			dir.Remove(s.tmp)
		}
	}
}

func (s *stagedFile) publish() error {
	dir, err := workingParent(s.base, s.dst, false)
	if err != nil {
		return err
	}
	defer dir.Close()
	name := filepath.Base(s.dst)
	return writableOperation(dir, name, func() error {
		if err := s.check(dir); err != nil {
			return err
		}
		if err := dir.Rename(s.tmp, name); err != nil {
			return err
		}
		s.tmp = ""
		return nil
	})
}

// Retain directory identity across a sync round: an unmounted or replaced root
// must not be recreated or mistaken for the library that was scanned.
func (r Roots) retainIdentity() (func() error, error) {
	roots := []string{r.Library, r.Data}
	infos := make([]os.FileInfo, len(roots))
	for i, root := range roots {
		info, err := vault.StatDirectory(root)
		if err != nil {
			return nil, err
		}
		infos[i] = info
	}
	return func() error {
		for i, root := range roots {
			current, err := vault.StatDirectory(root)
			if err != nil {
				return err
			}
			if !os.SameFile(infos[i], current) {
				return fmt.Errorf("同步根目录已被替换，请恢复原目录后重试：%s", root)
			}
		}
		return nil
	}, nil
}

// Windows requires the destination's read-only attribute to be clear during
// replacement or removal. Restore the old mode if publication fails.
func writableOperation(dir *os.Root, dst string, commit func() error) error {
	err := commit()
	if err == nil || runtime.GOOS != "windows" {
		return err
	}
	info, statErr := dir.Lstat(dst)
	if statErr != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0200 != 0 {
		return err
	}
	if dir.Chmod(dst, info.Mode().Perm()|0200) != nil {
		return err
	}
	if err = commit(); err != nil {
		err = errors.Join(err, dir.Chmod(dst, info.Mode().Perm()))
	}
	return err
}
func removeWorkingFile(dst, base string) error {
	rel, err := filepath.Rel(base, dst)
	if err != nil || !filepath.IsLocal(rel) || rel == "." {
		return fs.ErrInvalid
	}
	root, err := vault.OpenExternalRoot(base)
	if err != nil {
		return err
	}
	defer root.Close()
	if err = writableOperation(root, rel, func() error { return vault.At(root).Remove(filepath.ToSlash(rel)) }); err != nil && !os.IsNotExist(err) {
		return err
	}
	for dir := path.Dir(filepath.ToSlash(rel)); dir != "." && dir != "spaces"; dir = path.Dir(dir) {
		if !vault.PruneEmpty(root, dir) {
			break
		}
	}
	return err
}
