// Package library maps the SQLite index onto a human- and AI-readable folder
// tree. Files are the source of truth; Reindex rebuilds the database from them.
package library

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
	"io/fs"
	"log"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"sync"
	"syscall"
	"time"
	"unicode/utf8"

	"github.com/walkerkiller/coursive/daemon/internal/filecommit"
	"github.com/walkerkiller/coursive/daemon/internal/media"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

type Templates struct {
	Course  string `json:"course"`  // vars: {title} {teacher} {term} {id}
	Lecture string `json:"lecture"` // vars: {date} {title} {sub_id} {lecturer}
}

var DefaultTemplates = Templates{Course: "{title}", Lecture: "{date} {title}"}

type Library struct {
	PublishInk func(string, []pluginfabric.InkSummary)
	Media      media.MediaProvider
	PDF        PDFProvider
	Root       string
	Store      *store.Store
	mu         sync.Mutex
	tpl        Templates

	// mirrorMu serializes mirrored writes, recovery and Reindex (mirror.go).
	mirrorMu             sync.Mutex
	pendingCourseBatches map[string]courseFileReceipt // protected by mirrorMu
	artifactDownloads    map[string]struct{}          // reserved destinations, protected by mirrorMu

	// exportMu keeps publication and ownership checks in local exports ordered.
	exportMu sync.Mutex

	reviewMu        sync.Mutex
	studyMu         sync.Mutex
	materialMu      sync.Mutex
	enrolledCourses map[string]bool
	materialParses  sync.Map
	materialKeysMu  sync.Mutex
	materialKeys    map[string]materialKeyEntry

	// cardCache holds card text for search, by canvas id. Guarded by studyMu.
	cardCache map[string]canvasCards
}

func Open(root string, st *store.Store) (*Library, error) {
	if err := os.MkdirAll(filepath.Join(root, "courses"), 0o755); err != nil {
		return nil, err
	}
	l := &Library{Root: root, Store: st, tpl: DefaultTemplates}
	l.writeReadme()
	l.mirrorMu.Lock()
	if err := l.recoverMirrors(context.Background()); err != nil {
		log.Printf("library: %v", err)
	} else {
		if err := l.pruneOrphanMirrorCommits(context.Background()); err != nil {
			log.Printf("prune mirror commits: %v", err)
		}
		if dir, err := os.OpenRoot(root); err == nil {
			if err := pruneCourseReceipts(dir, time.Now()); err != nil {
				log.Printf("expire course receipts: %v", err)
			}
			dir.Close()
		}
	}
	l.mirrorMu.Unlock()
	if n, err := l.RepairTranscripts(context.Background()); err != nil {
		log.Printf("library: repair transcripts: %v", err)
	} else if n > 0 {
		log.Printf("library: re-read %d transcripts with misplaced cue times", n)
	}
	return l, nil
}

func (l *Library) SetTemplates(t Templates) {
	l.mu.Lock()
	defer l.mu.Unlock()
	if t.Course != "" {
		l.tpl.Course = t.Course
	}
	if t.Lecture != "" {
		l.tpl.Lecture = t.Lecture
	}
}

func (l *Library) Abs(rel string) string { return filepath.Join(l.Root, filepath.FromSlash(rel)) }

// Rel converts an absolute path inside the library to a slash path.
func (l *Library) Rel(abs string) string {
	r, err := filepath.Rel(l.Root, abs)
	if err != nil {
		return abs
	}
	return filepath.ToSlash(r)
}

// checkedLibraryDir verifies every component before using a library directory.
func checkedLibraryDir(root *os.Root, rel string, create bool) error {
	if rel == "" || path.Clean(rel) != rel || strings.HasPrefix(rel, "/") || strings.Contains(rel, "\\") {
		return ErrStudyInvalid
	}
	parts := strings.Split(rel, "/")
	for i := range parts {
		if parts[i] == ".." || parts[i] == "." || parts[i] == "" {
			return ErrStudyInvalid
		}
		p := strings.Join(parts[:i+1], "/")
		st, e := root.Lstat(p)
		if os.IsNotExist(e) && create {
			e = root.Mkdir(p, 0700)
			if e == nil || os.IsExist(e) {
				st, e = root.Lstat(p)
			}
		}
		if e != nil {
			return e
		}
		if !st.IsDir() || st.Mode()&os.ModeSymlink != 0 {
			return ErrStudyInvalid
		}
	}
	return nil
}

// openRootedDirectory retains the checked directory and rejects a link
// even if its target is inside the parent root.
func openRootedDirectory(root *os.Root, rel string) (*os.Root, error) {
	before, err := root.Lstat(rel)
	if err != nil {
		return nil, err
	}
	if !before.IsDir() || before.Mode()&os.ModeSymlink != 0 {
		return nil, ErrStudyInvalid
	}
	dir, err := root.OpenRoot(rel)
	if errors.Is(err, os.ErrNotExist) {
		return nil, fileChanged(rel)
	}
	if err != nil {
		return nil, err
	}
	actual, err := dir.Stat(".")
	if err != nil || !os.SameFile(before, actual) {
		dir.Close()
		return nil, fileChanged(rel)
	}
	return dir, nil
}

// openExportPath creates and pins each directory under the user's chosen
// export root. The returned handle belongs to the caller.
func openExportPath(root *os.Root, rel string) (*os.Root, error) {
	if !fs.ValidPath(rel) || rel == "." || strings.Contains(rel, "\\") {
		return nil, ErrStudyInvalid
	}
	dir, err := root.OpenRoot(".")
	if err != nil {
		return nil, err
	}
	for _, part := range strings.Split(rel, "/") {
		if err := dir.Mkdir(part, 0o755); err != nil && !errors.Is(err, fs.ErrExist) {
			dir.Close()
			return nil, err
		}
		next, err := openRootedDirectory(dir, part)
		dir.Close()
		if errors.Is(err, os.ErrNotExist) {
			return nil, fileChanged(rel)
		}
		if err != nil {
			return nil, err
		}
		dir = next
	}
	return dir, nil
}

// openRootedRegularFile verifies that the opened handle matches the checked leaf.
// The caller enforces any narrower directory policy.
func openRootedRegularFile(root *os.Root, rel string) (*os.File, error) {
	st, err := root.Lstat(rel)
	if err != nil {
		return nil, err
	}
	if !st.Mode().IsRegular() {
		return nil, ErrStudyInvalid
	}
	f, err := root.OpenFile(rel, os.O_RDONLY|syscall.O_NONBLOCK, 0)
	if errors.Is(err, os.ErrNotExist) {
		return nil, fileChanged(rel)
	}
	if err != nil {
		return nil, err
	}
	current, err := f.Stat()
	if err != nil || !current.Mode().IsRegular() || !os.SameFile(st, current) {
		f.Close()
		return nil, fileChanged(rel)
	}
	return f, nil
}

// Read one regular JSON file from the retained library root. A zero limit
// retains the full-file behavior of snapshots that have no format size cap.
func readLibraryJSON(ctx context.Context, root *os.Root, rel string, maxBytes int64, view any) ([]byte, error) {
	if !fs.ValidPath(rel) || strings.Contains(rel, "\\") {
		return nil, ErrStudyInvalid
	}
	if dir := path.Dir(rel); dir != "." {
		if err := checkedLibraryDir(root, dir, false); err != nil {
			return nil, err
		}
	}
	f, err := openRootedRegularFile(root, rel)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	before, err := f.Stat()
	if err != nil {
		return nil, err
	}
	raw, err := readMaterialBytes(ctx, f, maxBytes)
	if err != nil {
		return nil, err
	}
	current, err := root.Lstat(rel)
	if err != nil || !os.SameFile(before, current) || before.Size() != current.Size() || !before.ModTime().Equal(current.ModTime()) {
		return nil, fileChanged(rel)
	}
	if err := json.Unmarshal(raw, view); err != nil {
		return nil, ErrStudyInvalid
	}
	return raw, nil
}

var badChars = regexp.MustCompile(`[\\/:*?"<>|\x00-\x1f]`)
var spaces = regexp.MustCompile(`\s+`)

// Sanitize keeps CJK text readable while making it a safe path component.
func Sanitize(s, fallback string) string {
	s = badChars.ReplaceAllString(strings.TrimSpace(s), "_")
	s = strings.Trim(spaces.ReplaceAllString(s, " "), " ._")
	for utf8.RuneCountInString(s) > 80 {
		r := []rune(s)
		s = strings.TrimRight(string(r[:80]), " ._")
	}
	if s == "" {
		return fallback
	}
	return s
}

func expand(tpl string, vars map[string]string) string {
	out := tpl
	for k, v := range vars {
		out = strings.ReplaceAll(out, "{"+k+"}", v)
	}
	return out
}

func (l *Library) courseDirName(c store.Course) string {
	l.mu.Lock()
	tpl := l.tpl.Course
	l.mu.Unlock()
	title := c.Title
	if c.Alias != "" {
		title = c.Alias
	}
	return Sanitize(expand(tpl, map[string]string{"title": title, "teacher": c.Teacher, "term": c.Term, "id": c.ID}), "课程-"+c.ID)
}

func (l *Library) lectureDirName(x store.Lecture) string {
	l.mu.Lock()
	tpl := l.tpl.Lecture
	l.mu.Unlock()
	date := x.Date
	if date != "" && strings.HasPrefix(x.Title, date) {
		date = "" // titles like "2026-09-14第3-4节" already carry the date
	}
	name := expand(tpl, map[string]string{"date": date, "title": x.Title, "sub_id": x.ID, "lecturer": x.Lecturer})
	return Sanitize(name, "节次-"+x.ID)
}

// EnsureLecture assigns stable folders for a lecture and writes metadata.
func (l *Library) EnsureLecture(ctx context.Context, lectureID string) (store.Course, store.Lecture, string, error) {
	l.mirrorMu.Lock()
	defer l.mirrorMu.Unlock()
	return l.ensureLectureLocked(ctx, lectureID)
}

func (l *Library) ensureLectureLocked(ctx context.Context, lectureID string) (store.Course, store.Lecture, string, error) {
	lec, err := l.Store.Lecture(ctx, lectureID)
	if err != nil {
		return store.Course{}, store.Lecture{}, "", fmt.Errorf("lecture %s not indexed: %w", lectureID, err)
	}
	c, err := l.Store.Course(ctx, lec.CourseID)
	if err != nil {
		return store.Course{}, store.Lecture{}, "", err
	}
	if c.Dir == "" {
		c.Dir = l.unique("courses/"+l.courseDirName(c), c.ID, "course.json")
		if err := l.Store.SetCourseDir(ctx, c.ID, c.Dir); err != nil {
			return c, lec, "", err
		}
	}
	if lec.Dir == "" {
		lec.Dir = l.unique(c.Dir+"/"+l.lectureDirName(lec), lec.ID, "lecture.json")
		if err := l.Store.SetLectureDir(ctx, lec.ID, lec.Dir); err != nil {
			return c, lec, "", err
		}
	}
	if err := os.MkdirAll(l.Abs(lec.Dir), 0o755); err != nil {
		return c, lec, "", err
	}
	l.writeCourseJSON(c)
	return c, lec, lec.Dir, nil
}

// EnsureCourse assigns a course its folder and returns it (relative).
func (l *Library) EnsureCourse(ctx context.Context, courseID string) (string, error) {
	l.mirrorMu.Lock()
	defer l.mirrorMu.Unlock()
	return l.ensureCourseLocked(ctx, courseID)
}

func (l *Library) ensureCourseLocked(ctx context.Context, courseID string) (string, error) {
	c, err := l.Store.Course(ctx, courseID)
	if err != nil {
		return "", err
	}
	if c.Dir == "" {
		c.Dir = l.unique("courses/"+l.courseDirName(c), c.ID, "course.json")
		if err := l.Store.SetCourseDir(ctx, c.ID, c.Dir); err != nil {
			return "", err
		}
	}
	if err := os.MkdirAll(l.Abs(c.Dir), 0o755); err != nil {
		return "", err
	}
	l.writeCourseJSON(c)
	return c.Dir, nil
}

// unique returns rel, or rel + " (id)" when another entity already owns it.
func (l *Library) unique(rel, id, metaFile string) string {
	b, err := os.ReadFile(filepath.Join(l.Abs(rel), metaFile))
	if err != nil {
		return rel
	}
	var m struct {
		ID string `json:"id"`
	}
	if json.Unmarshal(b, &m) == nil && m.ID != "" && m.ID != id {
		return rel + " (" + id + ")"
	}
	return rel
}

func writeJSON(path string, v any) error {
	dir, err := os.OpenRoot(filepath.Dir(path))
	if err != nil {
		return err
	}
	defer dir.Close()
	return writeRootedJSON(dir, filepath.Base(path), v)
}

func writeRootedJSON(dir *os.Root, name string, v any) error {
	b, err := json.MarshalIndent(v, "", "  ")
	if err != nil {
		return err
	}
	return filecommit.Replace(dir, name, bytes.NewReader(append(b, '\n')), 0644)
}

func (l *Library) writeCourseJSON(c store.Course) error {
	return writeJSON(filepath.Join(l.Abs(c.Dir), "course.json"), map[string]any{
		"schema": "coursive/course@1", "id": c.ID, "title": c.Title, "alias": c.Alias, "teacher": c.Teacher,
		"teachers": c.Teachers, "college": c.College, "term": c.Term,
		"description": c.Description, "source": c.Source, "source_url": c.URL,
	})
}

func timelineFile(dir string) string {
	if _, err := os.Stat(filepath.Join(dir, "timeline.txt")); err == nil {
		return "timeline.txt"
	}
	return ""
}

func unixISO(t int64) string {
	if t <= 0 {
		return ""
	}
	return time.Unix(t, 0).Format(time.RFC3339)
}

func fmtClock(ms int64) string {
	s := ms / 1000
	if s >= 3600 {
		return fmt.Sprintf("%d:%02d:%02d", s/3600, s%3600/60, s%60)
	}
	return fmt.Sprintf("%02d:%02d", s/60, s%60)
}

func NewID() string {
	var b [6]byte
	rand.Read(b[:])
	return time.Now().Format("20060102") + "-" + hex.EncodeToString(b[:])
}

func orDefault(s, d string) string {
	if s == "" {
		return d
	}
	return s
}

// ---- reindex ----

// Reindex rebuilds lectures copied from another device, transcript segments
// and notes from files on disk, so the database can always be deleted and
// regenerated.
func (l *Library) Reindex(ctx context.Context) (int, error) {
	return l.reindex(ctx, false)
}

// RepairAndReindex retries retained rollbacks before importing files.
func (l *Library) RepairAndReindex(ctx context.Context) (int, error) {
	return l.reindex(ctx, true)
}

func (l *Library) reindex(ctx context.Context, repair bool) (int, error) {
	l.mirrorMu.Lock()
	defer l.mirrorMu.Unlock()
	if err := l.recoverMirrors(ctx); err != nil {
		return 0, err
	}
	if repair {
		if err := l.repairMirrorConflicts(ctx); err != nil {
			return 0, err
		}
	}
	count, err := l.reindexLectures(ctx)
	if err != nil {
		return count, err
	}
	textCount, err := l.reindexLectureText(ctx)
	count += textCount
	if err != nil {
		return count, err
	}
	noteCount, err := l.reindexNotes(ctx)
	count += noteCount
	if err != nil {
		return count, err
	}
	// The tail phases report a zero count instead of an error when the context
	// is already dead, so a deadline landing here must still fail the reindex.
	count += l.reindexSchedule(ctx) + l.reindexActivity(ctx) + l.reindexQuizzes(ctx)
	if err := ctx.Err(); err != nil {
		return count, err
	}
	return count, nil
}

// RemoveAsset deletes the local files of one artifact kind for a lecture and
// forgets them in the index. Returns the bytes freed.
func (l *Library) RemoveAsset(ctx context.Context, lectureID, kind string) (int64, error) {
	switch kind {
	case "transcript":
		return l.removeTranscript(ctx, lectureID)
	case "courseware", "parse":
		return l.removeCourseware(ctx, lectureID, "", kind == "parse")
	case "video", "slides":
		return l.removeLectureMedia(ctx, lectureID, kind)
	default:
		return 0, ErrStudyInvalid
	}
}

// DiskUsage walks a lecture folder (for the storage screen).
func (l *Library) DiskUsage(rel string) int64 {
	var total int64
	filepath.WalkDir(l.Abs(rel), func(_ string, d os.DirEntry, err error) error {
		if err == nil && !d.IsDir() {
			if fi, err := d.Info(); err == nil {
				total += fi.Size()
			}
		}
		return nil
	})
	return total
}

// SortedKinds is a stable order for asset chips.
func SortedKinds(k []string) []string {
	order := map[string]int{"video": 0, "slides": 1, "courseware": 2, "transcript": 3, "audio": 4, "material": 5}
	sort.Slice(k, func(i, j int) bool { return order[k[i]] < order[k[j]] })
	return k
}
