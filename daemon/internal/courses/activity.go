package courses

import (
	"cmp"
	"context"
	"io/fs"
	"os"
	"regexp"
	"slices"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

// Study activity lives in the index and is mirrored to one file per year,
// activity/<year>.json, like the schedule, so that rebuilding the index from
// files keeps it and a report rewrites only its own year.
func (l *Service) ActivityDir() string { return l.Native.Snapshot().Personal().Dir() + "/activity" }

var activityYearFile = regexp.MustCompile(`^\d{4}\.json$`)

// AddActivity records a report (once per reportID) and rewrites its year's
// file with it: if the file cannot be written the report is not kept, and
// if the index then does not commit the previous file returns (see
// mirror.go).
func (l *Service) AddActivity(ctx context.Context, reportID, day, kind, courseID, lectureID string, seconds, count int64) error {
	l.Commits.Lock()
	defer l.Commits.Unlock()
	if err := l.RecoverMirrors(ctx); err != nil {
		return err
	}
	year := day[:4]
	m := l.BeginMirror()
	err := l.Store.AddActivityMirrored(ctx, m.Token(), reportID, day, kind, courseID, lectureID, seconds, count, func(rows []store.ActivityRow) error {
		return m.PublishJSON(l.ActivityDir()+"/"+year+".json", map[string]any{"schema": "coursive/activity@1", "year": year, "rows": rows})
	})
	m.Finish(ctx, err)
	return err
}

// reindexActivity restores every year file, and activity.json, the single
// file earlier versions wrote. Symlinked files are skipped. Each day keeps
// at most MaxDayBuckets buckets; when a file holds more, the largest are kept
// (then the first in key order), so a rebuild is deterministic.
func (l *Service) reindexActivity(ctx context.Context) int {
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return 0
	}
	defer root.Close()
	activityDir := l.ActivityDir()
	files := []string{activityDir + ".json"}
	if err := canvas.CheckedLibraryDir(root, activityDir, false); err == nil {
		if ents, err := fs.ReadDir(root.FS(), activityDir); err == nil {
			for _, e := range ents {
				if e.Type().IsRegular() && activityYearFile.MatchString(e.Name()) {
					files = append(files, activityDir+"/"+e.Name())
				}
			}
		}
	}
	var rows []store.ActivityRow
	for _, rel := range files {
		if ctx.Err() != nil {
			return 0
		}
		var f struct {
			Rows []store.ActivityRow `json:"rows"`
		}
		if _, err := vault.ReadLibraryJSON(ctx, root, rel, 0, &f); err != nil {
			continue
		}
		for _, r := range f.Rows {
			// Rows that a report could not have produced are skipped.
			if store.CheckActivityRow(r) == nil {
				rows = append(rows, r)
			}
		}
	}
	slices.SortStableFunc(rows, func(a, b store.ActivityRow) int {
		return cmp.Or(cmp.Compare(a.Day, b.Day), cmp.Compare(b.Seconds, a.Seconds), cmp.Compare(b.Count, a.Count),
			cmp.Compare(a.Kind, b.Kind), cmp.Compare(a.CourseID, b.CourseID), cmp.Compare(a.LectureID, b.LectureID))
	})
	n := 0
	for _, r := range rows {
		if ctx.Err() != nil {
			break
		}
		if l.Store.PutActivity(ctx, r) == nil {
			n++
		}
	}
	return n
}
