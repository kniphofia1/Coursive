package courses

import (
	"context"
	"encoding/json"
	"errors"
	"io/fs"
	"os"
	"path"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

type sourceSelection struct{ spaces, lectures map[string]bool }

func selectSources(g *spaces.Graph, c spaces.ChangeSet) *sourceSelection {
	selected := &sourceSelection{map[string]bool{}, map[string]bool{}}
	dirs := map[string]bool{}
	for p := range c.Files {
		for d := path.Dir(p); d != "." && d != "/"; d = path.Dir(d) {
			dirs[d] = true
		}
	}
	for id, s := range g.Spaces {
		for _, src := range s.Sources {
			if c.Spaces[id] {
				selected.spaces[id] = true
			}
			if src.LectureID == "" {
				continue
			}
			dir := g.Canvases[src.CanvasID].SourceDir(s)
			include := c.Spaces[id] || dirs[dir]
			if !include {
				var meta LectureManifest
				if json.Unmarshal(src.Metadata, &meta) == nil {
					for _, file := range meta.Files {
						if _, ok := c.Files[sourceAssetPath(dir, file.Path)]; ok {
							include = true
							break
						}
					}
				}
			}
			if include {
				selected.spaces[id] = true
				selected.lectures[src.LectureID] = true
			}
		}
	}
	return selected
}

// ApplyIndexChanges consumes only confirmed publications. A retry always
// consults the current local files, including edits made since the receipt.
func (l *Service) ApplyIndexChanges(ctx context.Context, files spaces.FileChanges) (spaces.ChangeSet, error) {
	var c spaces.ChangeSet
	if err := ctx.Err(); err != nil {
		return c, err
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		return c, err
	}
	defer root.Close()
	c, err = l.Native.RefreshChanges(root, files)
	if err != nil {
		return c, err
	}
	if err = l.ReconcileSummaries(ctx, false, &c); err != nil {
		return c, err
	}
	g := l.Native.Snapshot()
	notes, activity := false, false
	for p := range files {
		if canvas.IsNotePath(p) {
			notes = true
		}
		if strings.HasPrefix(p, l.ActivityDir()+"/") || p == l.ActivityDir()+".json" {
			activity = true
		}
	}
	selected := selectSources(g, c)
	if len(selected.spaces) > 0 {
		if _, err = l.reindexLectures(ctx, selected); err != nil {
			return c, err
		}
		if err = l.Store.RestoreProviderCatalog(ctx); err != nil {
			return c, err
		}
		if err = l.Store.RestorePreferences(ctx); err != nil {
			return c, err
		}
		if _, err = l.reindexLectureText(ctx, selected); err != nil {
			return c, err
		}
	}
	// Serialize the small mutable mirrors against their local publishers.
	// No network reads or media hashes are performed inside this section.
	if !notes && !activity && len(c.Spaces) == 0 {
		hasQuiz := false
		for p := range files {
			if path.Base(path.Dir(p)) == quizDir {
				hasQuiz = true
				break
			}
		}
		if !hasQuiz {
			return c, ctx.Err()
		}
	}
	l.Commits.Lock()
	defer l.Commits.Unlock()
	if l.Native.Snapshot() != g {
		return c, spaces.ErrChanged
	}
	if err = l.RecoverMirrors(ctx); err != nil {
		return c, err
	}
	if notes {
		if err = l.applyNotes(ctx, root, files); err != nil {
			return c, err
		}
	}
	if len(c.Spaces) > 0 {
		var schedule []store.ScheduleItem
		for _, s := range g.Spaces {
			for _, b := range s.Schedule {
				var row store.ScheduleItem
				if json.Unmarshal(b, &row) == nil && row.ID != "" && row.DueDate != "" {
					schedule = append(schedule, row)
				}
			}
		}
		if err = l.Store.ProjectSchedule(ctx, schedule); err != nil {
			return c, err
		}
	}
	if activity {
		l.reindexActivity(ctx)
	}
	for p, deleted := range files {
		if strings.Count(p, "/") != 3 || path.Base(path.Dir(p)) != quizDir {
			continue
		}
		id, ok := strings.CutSuffix(path.Base(p), ".json")
		if !ok || id == "" {
			continue
		}
		if _, e := root.Lstat(p); deleted && errors.Is(e, fs.ErrNotExist) {
			if err = l.Store.DeleteQuiz(ctx, id); err != nil {
				return c, err
			}
		} else if e != nil {
			return c, e
		} else if err = l.restoreQuizFile(ctx, root, p, id); err != nil && !errors.Is(err, canvas.ErrStudyInvalid) {
			return c, err
		}
	}
	return c, ctx.Err()
}

func (l *Service) applyNotes(ctx context.Context, root *os.Root, files spaces.FileChanges) error {
	prior, err := l.Store.Notes(ctx, "", "")
	if err != nil {
		return err
	}
	known := map[string]store.Note{}
	for _, n := range prior {
		known[n.ID] = n
	}
	incoming := map[string]store.Note{}
	for p := range files {
		if !canvas.IsNotePath(p) {
			continue
		}
		b, e := indexedNoteBytes(root, p)
		if e != nil {
			return e
		}
		n, ok := ParseNoteText(string(b))
		if !ok {
			continue
		}
		if old, ok := known[n.ID]; ok {
			if _, touched := files[old.Path]; !touched && old.Path != "" && old.Path != p {
				continue
			}
			n.Pinned = old.Pinned
		}
		n.Path = p
		if x, ok := incoming[n.ID]; !ok || x.Path > p {
			incoming[n.ID] = n
		}
	}
	for id, n := range known {
		if _, touched := files[n.Path]; touched && incoming[id].ID == "" {
			if err = l.Store.DeleteNote(ctx, id); err != nil {
				return err
			}
		}
	}
	for _, n := range incoming {
		if err = l.Store.PutNote(ctx, n); err != nil {
			return err
		}
	}
	return nil
}
