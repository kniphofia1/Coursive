package courses

import (
	"context"
	"encoding/json"
	"fmt"
	"log"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

type Templates struct {
	Course  string `json:"course"`  // vars: {title} {teacher} {term} {id}
	Lecture string `json:"lecture"` // vars: {date} {title} {sub_id} {lecturer}
}

var DefaultTemplates = Templates{Course: "{title}", Lecture: "{date} {title}"}

func Open(root string, st *store.Store) (*Service, error) {
	dir, err := vault.CreateRoot(root, 0700)
	if err != nil {
		return nil, err
	}
	catalog, err := spaces.Initialize(dir)
	dir.Close()
	if err != nil {
		return nil, err
	}
	l := &Service{}
	l.Boards = canvas.NewService(root, st, catalog, l)
	l.SetTemplates(DefaultTemplates)
	l.writeReadme()
	l.Commits.Lock()
	if err := l.RecoverMirrors(context.Background()); err != nil {
		log.Printf("library: %v", err)
	} else {
		if err := l.pruneOrphanMirrorCommits(context.Background()); err != nil {
			log.Printf("prune mirror commits: %v", err)
		}
		if dir, err := os.OpenRoot(root); err == nil {
			if err := PruneCourseReceipts(dir, time.Now()); err != nil {
				log.Printf("expire course receipts: %v", err)
			}
			dir.Close()
		}
	}
	l.Commits.Unlock()
	if err := l.ReconcileSummaries(context.Background(), false, nil); err != nil {
		return nil, err
	}
	return l, nil
}

func (l *Service) SetTemplates(t Templates) {
	for {
		prior := l.tpl.Load()
		next := DefaultTemplates
		if prior != nil {
			next = *prior
		}
		if t.Course != "" {
			next.Course = t.Course
		}
		if t.Lecture != "" {
			next.Lecture = t.Lecture
		}
		if l.tpl.CompareAndSwap(prior, &next) {
			return
		}
	}
}

func (l *Service) templates() Templates {
	if t := l.tpl.Load(); t != nil {
		return *t
	}
	return DefaultTemplates
}

func expand(tpl string, vars map[string]string) string {
	out := tpl
	for k, v := range vars {
		out = strings.ReplaceAll(out, "{"+k+"}", v)
	}
	return out
}

func (l *Service) courseDirName(c store.Course) string {
	tpl := l.templates().Course
	title := c.Title
	if c.Alias != "" {
		title = c.Alias
	}
	return canvas.Sanitize(expand(tpl, map[string]string{"title": title, "teacher": c.Teacher, "term": c.Term, "id": c.ID}), "课程-"+c.ID)
}

func (l *Service) LectureDirName(x store.Lecture) string {
	tpl := l.templates().Lecture
	date := x.Date
	if date != "" && strings.HasPrefix(x.Title, date) {
		date = "" // titles like "2026-09-14第3-4节" already carry the date
	}
	name := expand(tpl, map[string]string{"date": date, "title": x.Title, "sub_id": x.ID, "lecturer": x.Lecturer})
	return canvas.Sanitize(name, "节次-"+x.ID)
}

// EnsureLecture assigns stable folders for a lecture and writes metadata.
func (l *Service) EnsureLecture(ctx context.Context, lectureID string) (store.Course, store.Lecture, string, error) {
	l.Commits.Lock()
	defer l.Commits.Unlock()
	return l.ensureLectureLocked(ctx, lectureID)
}

func (l *Service) ensureLectureLocked(ctx context.Context, lectureID string) (store.Course, store.Lecture, string, error) {
	lec, err := l.Store.Lecture(ctx, lectureID)
	if err != nil {
		return store.Course{}, store.Lecture{}, "", fmt.Errorf("lecture %s not indexed: %w", lectureID, err)
	}
	c, err := l.Store.Course(ctx, lec.CourseID)
	if err != nil {
		return store.Course{}, store.Lecture{}, "", err
	}
	s, e := l.courseSpace(ctx, c)
	if e != nil {
		return c, lec, "", e
	}
	c.Dir = s.Dir()
	b, e := l.sourceCanvas(ctx, s, c, lec)
	if e != nil {
		return c, lec, "", e
	}
	lec.Dir = b.SourceDir(s)
	return c, lec, lec.Dir, nil
}

// EnsureCourse assigns a course its folder and returns it (relative).
func (l *Service) EnsureCourse(ctx context.Context, courseID string) (string, error) {
	l.Commits.Lock()
	defer l.Commits.Unlock()
	return l.ensureCourseLocked(ctx, courseID)
}

func (l *Service) ensureCourseLocked(ctx context.Context, courseID string) (string, error) {
	c, err := l.Store.Course(ctx, courseID)
	if err != nil {
		return "", err
	}
	space, err := l.courseSpace(ctx, c)
	if err != nil {
		return "", err
	}
	return space.Dir(), nil
}

// unique returns rel, or rel + " (id)" when another entity already owns it.
func (l *Service) unique(rel, id, metaFile string) string {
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

func (l *Service) writeCourseJSON(c store.Course) error {
	return vault.WriteJSON(filepath.Join(l.Abs(c.Dir), "course.json"), map[string]any{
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

// Reindex rebuilds lectures copied from another device, transcript segments
// and notes from files on disk, so the database can always be deleted and
// regenerated.
func (l *Service) Reindex(ctx context.Context) (int, error) {
	return l.reindex(ctx, false)
}

// RepairAndReindex retries retained rollbacks before importing files.
func (l *Service) RepairAndReindex(ctx context.Context) (int, error) {
	return l.reindex(ctx, true)
}

func (l *Service) reindex(ctx context.Context, repair bool) (int, error) {
	count, err := l.rebuildCatalog(ctx, repair)
	if err != nil {
		return count, err
	}
	return count, l.ReconcileSummaries(ctx, repair, nil)
}

func (l *Service) rebuildCatalog(ctx context.Context, repair bool) (int, error) {
	defer l.Commits.Rebuild()()
	if err := l.RecoverMirrors(ctx); err != nil {
		return 0, err
	}
	if repair {
		if err := l.repairMirrorConflicts(ctx); err != nil {
			return 0, err
		}
	}
	count, err := l.reindexLectures(ctx, nil)
	if err != nil {
		return count, err
	}
	if err := l.Store.RestoreProviderCatalog(ctx); err != nil {
		return count, err
	}
	if err := l.Store.RestorePreferences(ctx); err != nil {
		return count, err
	}
	textCount, err := l.reindexLectureText(ctx, nil)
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
func (l *Service) RemoveAsset(ctx context.Context, lectureID, kind string) (int64, error) {
	switch kind {
	case "transcript":
		return l.removeTranscript(ctx, lectureID)
	case "courseware", "parse":
		return l.removeCourseware(ctx, lectureID, "", kind == "parse")
	case "video", "slides":
		return l.removeLectureMedia(ctx, lectureID, kind)
	default:
		return 0, canvas.ErrStudyInvalid
	}
}

// DiskUsage walks a lecture folder (for the storage screen).
func (l *Service) DiskUsage(rel string) int64 {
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
