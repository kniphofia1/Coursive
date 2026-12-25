// Package datasync moves a user's data between devices: backup archives to
// export and restore, and a full-library exchange over a directory, SAF or WebDAV.
// Contract: docs/specs/0014-data-sync-and-backup.md
package datasync

import (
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

// Optional children may be absent; the configured root itself must exist.
func checkScanRoot(root string) error {
	st, err := os.Stat(root)
	if err != nil {
		return fmt.Errorf("工作目录不可用 %s：%w", root, err)
	}
	if !st.IsDir() {
		return fmt.Errorf("工作目录不是目录：%s", root)
	}
	return nil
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
	return r.scanLibrary(r.Library, withMedia)
}

func (r Roots) scanLibrary(start string, withMedia bool) ([]File, error) {
	if err := checkScanRoot(r.Library); err != nil {
		return nil, err
	}
	var out []File
	err := filepath.WalkDir(start, func(p string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		rel, err := filepath.Rel(r.Library, p)
		if err != nil {
			return err
		}
		rel = filepath.ToSlash(rel)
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
		out = append(out, File{revision: fi, Path: "library/" + rel, Abs: p, Size: fi.Size(), ModTime: fi.ModTime()})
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
	if err := checkScanRoot(r.Data); err != nil {
		return nil, err
	}
	var out []File
	var profileErr error
	add := func(rel string) error {
		p := filepath.Join(r.Data, filepath.FromSlash(rel))
		fi, err := os.Lstat(p)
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
				info, err := os.Lstat(doc)
				if os.IsNotExist(err) {
					continue
				}
				if err != nil || !info.Mode().IsRegular() || versionOf(nil, doc, info) != idle.files[profilePath].Version {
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
		err := filepath.WalkDir(root, func(p string, e fs.DirEntry, err error) error {
			if err != nil {
				if p == root && os.IsNotExist(err) {
					return nil
				}
				return err
			}
			rel, err := filepath.Rel(r.Data, p)
			if err != nil {
				return err
			}
			if e.IsDir() && d == "agent/attachments" {
				key := filepath.ToSlash(rel) + "/"
				if p == root || key == blobs || strings.HasPrefix(key, blobs) && shardName.MatchString(strings.TrimSuffix(strings.TrimPrefix(key, blobs), "/")) {
					return nil
				}
				return filepath.SkipDir
			}
			if e.IsDir() && p != root && (strings.HasPrefix(e.Name(), ".") || d == "agent/bot" && !strings.HasPrefix(filepath.ToSlash(rel), "agent/bot/memory")) {
				return filepath.SkipDir
			}
			if e.Type().IsRegular() && dataAllowed(filepath.ToSlash(rel)) {
				return add(filepath.ToSlash(rel))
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
func writeFile(dst string, mod time.Time, fill func(f *os.File) error) error {
	if err := os.MkdirAll(filepath.Dir(dst), 0o755); err != nil {
		return err
	}
	f, err := os.CreateTemp(filepath.Dir(dst), "."+filepath.Base(dst)+".sync-*")
	if err != nil {
		return err
	}
	tmp := f.Name()
	defer os.Remove(tmp)
	info, err := f.Stat()
	if err == nil {
		err = fill(f)
	}
	checkStage := func() error {
		current, e := os.Lstat(tmp)
		if e != nil {
			return e
		}
		if !current.Mode().IsRegular() || !os.SameFile(info, current) {
			return errors.New("同步暂存文件已变化，已中止写入")
		}
		return nil
	}
	if err == nil && !mod.IsZero() {
		if err = checkStage(); err == nil {
			err = os.Chtimes(tmp, mod, mod)
		}
	}
	if err == nil {
		err = f.Sync()
	}
	if err = errors.Join(err, f.Close()); err != nil {
		return err
	}
	return writableOperation(dst, func() error {
		if err := checkStage(); err != nil {
			return err
		}
		return os.Rename(tmp, dst)
	})
}

// Retain directory identity across a sync round: an unmounted or replaced root
// must not be recreated or mistaken for the library that was scanned.
func (r Roots) retainIdentity() (func() error, error) {
	roots := []string{r.Library, r.Data}
	infos := make([]os.FileInfo, len(roots))
	for i, root := range roots {
		// Capture the identity through an open handle so Windows cannot
		// resolve the original identity lazily after the path is replaced.
		dir, err := os.Open(root)
		if err != nil {
			return nil, err
		}
		info, err := dir.Stat()
		dir.Close()
		if err != nil {
			return nil, err
		}
		if !info.IsDir() {
			return nil, fmt.Errorf("同步根目录不是目录：%s", root)
		}
		infos[i] = info
	}
	return func() error {
		for i, root := range roots {
			current, err := os.Stat(root)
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
func writableOperation(dst string, commit func() error) error {
	err := commit()
	if err == nil || runtime.GOOS != "windows" {
		return err
	}
	info, statErr := os.Lstat(dst)
	if statErr != nil || !info.Mode().IsRegular() || info.Mode().Perm()&0200 != 0 {
		return err
	}
	if os.Chmod(dst, info.Mode().Perm()|0200) != nil {
		return err
	}
	if err = commit(); err != nil {
		err = errors.Join(err, os.Chmod(dst, info.Mode().Perm()))
	}
	return err
}
func removeWorkingFile(dst, base string) error {
	rel, err := filepath.Rel(base, dst)
	if err != nil || !filepath.IsLocal(rel) || rel == "." {
		return fs.ErrInvalid
	}
	if err = safeWorkingPath(dst, base); err != nil {
		return err
	}
	if err = writableOperation(dst, func() error { return os.Remove(dst) }); err != nil && !os.IsNotExist(err) {
		return err
	}
	root, openErr := os.OpenRoot(base)
	if openErr == nil {
		defer root.Close()
		for dir := path.Dir(filepath.ToSlash(rel)); dir != "." && dir != "spaces"; dir = path.Dir(dir) {
			if !vault.PruneEmpty(root, dir) {
				break
			}
		}
	}
	return err
}
