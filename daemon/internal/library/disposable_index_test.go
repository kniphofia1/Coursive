package library

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"math/rand/v2"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	v4 "github.com/walkerkiller/coursive/daemon/internal/testfixture/v4"
	"github.com/walkerkiller/coursive/daemon/internal/upgrade"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

func discardIndex(t *testing.T, l *Library) {
	t.Helper()
	if err := l.Store.Close(); err != nil {
		t.Fatal(err)
	}
	for _, suffix := range []string{"", "-wal", "-shm"} {
		if err := os.Remove(filepath.Join(l.Root, "library.db"+suffix)); err != nil && !errors.Is(err, os.ErrNotExist) {
			t.Fatal(err)
		}
	}
}

func reopenIndex(t *testing.T, dir string) *Library {
	t.Helper()
	st, err := store.Open(filepath.Join(dir, "library.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	l, err := Open(dir, st)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = l.Reindex(t.Context()); err != nil {
		t.Fatal(err)
	}
	return l
}

func TestJournalRecoveryWithoutDB(t *testing.T) {
	for _, phase := range []vault.Phase{vault.Prepared, vault.FilesCommitted, vault.Indexed, vault.Cleaned} {
		t.Run(string(phase), func(t *testing.T) {
			l, _ := openLib(t)
			pending := pendingActivity(t, l, 777)
			root, err := os.OpenRoot(l.Root)
			if err != nil {
				t.Fatal(err)
			}
			defer root.Close()
			dir, err := l.OpenMirrorJournal(false)
			if err != nil {
				t.Fatal(err)
			}
			defer dir.Close()
			for _, next := range []vault.Phase{vault.FilesCommitted, vault.Indexed, vault.Cleaned} {
				if pending.J.Phase == phase {
					break
				}
				err = pending.J.Advance(root, next, func(j courses.Journal) error { return courses.WriteMirrorJournal(dir, j.Token+".json", j) })
				if err != nil {
					t.Fatal(err)
				}
			}
			after, err := root.ReadFile(l.ActivityDir() + ".json")
			if err != nil {
				t.Fatal(err)
			}
			discardIndex(t, l)
			rebuilt := reopenIndex(t, l.Root)
			rows, err := rebuilt.Store.ActivityRows(t.Context())
			if err != nil || journals(t, rebuilt) != 0 {
				t.Fatal(err, "unsettled journal")
			}
			got, err := root.ReadFile(l.ActivityDir() + ".json")
			if phase == vault.Prepared {
				if len(rows) != 0 || !errors.Is(err, os.ErrNotExist) {
					t.Fatal("uncommitted image survived")
				}
			} else if err != nil || !bytes.Equal(after, got) || len(rows) != 1 || rows[0].Seconds != 777 {
				t.Fatalf("lost committed image: %s %v %v", got, rows, err)
			}
		})
	}
}

// Compare every domain column except cache construction and provider poll times.
// FTS and transaction metadata are derived indexes, never a source of truth.
func domainSnapshot(t *testing.T, l *Library) map[string][]string {
	t.Helper()
	out := map[string][]string{}
	for _, table := range []string{"courses", "lectures", "assets", "slides", "segments", "notes", "schedule", "timeline", "activity", "quizzes", "quiz_attempts", "learning.playback", "learning.bookmarks", "learning.canvas_visits", "learning.course_preferences", "device.jobs", "device.settings", "device.desk_viewports", "device.activity_reports", "device.media_bindings", "device.sync_cursors", "device.sync_outbox"} {
		rows, err := l.Store.DB.Query("SELECT * FROM " + table)
		if err != nil {
			t.Fatal(err)
		}
		cols, err := rows.Columns()
		if err != nil {
			t.Fatal(err)
		}
		for rows.Next() {
			values := make([]any, len(cols))
			for i := range values {
				values[i] = new(any)
			}
			if err := rows.Scan(values...); err != nil {
				t.Fatal(err)
			}
			record := map[string]any{}
			for i, c := range cols {
				if c == "synced_at" || table == "assets" && c == "created_at" {
					continue
				}
				record[c] = values[i]
			}
			data, err := json.Marshal(record)
			if err != nil {
				t.Fatal(err)
			}
			out[table] = append(out[table], string(data))
		}
		if err = rows.Err(); err != nil {
			t.Fatal(err)
		}
		rows.Close()
		slices.Sort(out[table])
	}
	return out
}

func TestReindexFromEmptyDB(t *testing.T) {
	l := reopenIndex(t, upgradedFixture(t))
	ctx := t.Context()
	st := l.Store
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	_, seedErr := st.DB.ExecContext(ctx, `INSERT INTO device.media_bindings(library_id,media_id,path,offset_ms) VALUES('lib','lesson','mine.mp4',123);
INSERT INTO device.sync_cursors(library_id,target_id,cursor) VALUES('lib','remote',17);
INSERT INTO device.sync_outbox(library_id,target_id,object_hash) VALUES('lib','remote','pending');`)
	must(seedErr)
	must(st.UpsertCourse(ctx, store.Course{ID: "remote", Source: "fixture", Title: "No downloads"}))
	must(st.UpsertLectures(ctx, []store.Lecture{{ID: "remote-item", CourseID: "remote", Title: "Later"}}))
	must(st.SetLectureMedia(ctx, "remote-item", 42, "fixture-thumb"))
	must(st.SeedRemoteSlides(ctx, "remote-item", []store.Slide{{Idx: 1, TSec: 3, RemoteURL: "https://slides.invalid/1"}}))
	must(st.PutSettings(ctx, map[string]json.RawMessage{"theme": json.RawMessage(`"dark"`)}))
	must(st.SaveDeskViewport(ctx, "opaque:key", store.DeskViewport{1, 2, 3, 4}))
	must(st.PutJob(ctx, store.Job{ID: "queue", State: "queued", Kind: "video", CourseID: "C", LectureID: "L"}))
	must(st.VisitCanvas(ctx, "canvas", "opaque:key", "opaque:key"))
	must(st.SavePlayback(ctx, "L", store.Playback{PositionMs: 1250, DurationMs: 4000, Speed: 1.25}))
	_, err := st.AddBookmark(ctx, store.Bookmark{LectureID: "L", TMs: 1275, Label: "Review"})
	must(err)
	must(st.PatchCourse(ctx, "C", map[string]any{"pinned": true, "alias": "Practice"}))
	_, err = l.SaveNote(ctx, store.Note{Title: "Extra", Body: "前😀后", Pinned: true, LectureID: "L"})
	must(err)
	must(l.AddActivity(ctx, "report", "2026-12-01", "watch", "C", "L", 5, 0))
	assertRebuild(t, l)
}

func assertRebuild(t *testing.T, l *Library) {
	t.Helper()
	before := domainSnapshot(t, l)
	beforeFiles := publishedFiles(t, l)
	for _, table := range []string{"courses", "lectures", "notes", "activity", "segments", "schedule", "quizzes", "device.jobs", "learning.bookmarks"} {
		if len(before[table]) == 0 {
			t.Fatalf("empty %s fixture", table)
		}
	}
	discardIndex(t, l)
	rebuilt := reopenIndex(t, l.Root)
	after := domainSnapshot(t, rebuilt)
	if !slices.Equal(beforeFiles, publishedFiles(t, rebuilt)) {
		t.Error("reindex changed durable files")
	}
	for table, want := range before {
		if !slices.Equal(want, after[table]) {
			t.Errorf("%s: got %s, want %s", table, after[table], want)
		}
		delete(after, table)
	}
	if len(after) > 0 {
		t.Errorf("unexpected rows: %v", after)
	}
}

// Exercise deletes, renames, duplicate identities and retained history with a
// reproducible operation stream. Snapshot the live index before any reindex.
func TestReindexMutationSequence(t *testing.T) {
	l := reopenIndex(t, upgradedFixture(t))
	ctx := t.Context()
	r := rand.New(rand.NewPCG(5, 18))
	live := map[string]bool{}
	var boards [5]string
	for i := range 500 {
		id := fmt.Sprintf("note-%d", r.IntN(12))
		var err error
		switch r.IntN(13) {
		case 10, 11, 12:
			pos := r.IntN(len(boards))
			key := boards[pos]
			if key == "" {
				var v canvas.CanvasSummary
				v, err = l.CreateCanvas(ctx, id, nil)
				boards[pos] = v.ID
			} else {
				switch r.IntN(3) {
				case 0:
					err = l.DeleteCanvas(ctx, key, false)
					boards[pos] = ""
				case 1:
					_, err = l.PatchCanvas(ctx, key, canvas.CanvasPatch{Title: &id})
				case 2:
					var doc canvas.StudyDocument
					if doc, err = l.NotebookCanvas(ctx, key, nil); err == nil {
						doc.Objects = []canvas.StudyObject{{ID: "memo", Type: "text", Layer: "main", W: 200, H: 100, Text: id}}
						_, err = l.NotebookCanvas(ctx, key, &doc)
					}
				}
			}
		case 0, 1:
			if live[id] && r.IntN(3) == 0 {
				err = l.DeleteNote(ctx, id)
				delete(live, id)
			} else {
				_, err = l.SaveNote(ctx, store.Note{ID: id, Title: fmt.Sprintf("Review %d", i), Body: "前😀后", LectureID: "L", Pinned: r.IntN(2) == 0})
				live[id] = true
			}
		case 2:
			err = l.AddActivity(ctx, fmt.Sprint(i), "2026-10-13", "watch", "C", "L", 1, 0)
		case 3:
			_, err = l.AddQuizAttempt(ctx, "q", 0, []int{r.IntN(2)})
		case 4:
			err = l.Store.PatchCourse(ctx, "C", map[string]any{"alias": id, "hidden": r.IntN(2) == 0})
		case 5:
			err = l.Store.SavePlayback(ctx, "L", store.Playback{PositionMs: int64(r.IntN(4000)), DurationMs: 4000, Speed: 1})
		case 6:
			err = l.Store.VisitCanvas(ctx, "canvas", "opaque:"+id, "opaque:"+id)
		case 7:
			var bookmark int64
			bookmark, err = l.Store.AddBookmark(ctx, store.Bookmark{LectureID: "L", Label: id, TMs: int64(i)})
			if err == nil && r.IntN(2) == 0 {
				err = l.Store.DeleteBookmark(ctx, bookmark)
			}
		case 8:
			err = l.Store.PutJob(ctx, store.Job{ID: id, State: "queued", Kind: "slides", CourseID: "C", LectureID: "L"})
		case 9:
			err = l.Store.SaveDeskViewport(ctx, id, store.DeskViewport{float64(i), 2, 500, 600})
		}
		if err != nil {
			t.Fatalf("step %d: %v", i, err)
		}
	}
	if journals(t, l) != 0 {
		t.Fatal("unsettled journals")
	}
	assertRebuild(t, l)
}

func upgradedFixture(t *testing.T) string {
	t.Helper()
	root := v4.Build(t)
	if _, e := upgrade.Stage(t.Context(), root, root, "catalog", nil); e != nil {
		t.Fatal(e)
	}
	if _, e := upgrade.Activate(t.Context(), root, root, nil); e != nil {
		t.Fatal(e)
	}
	t.Cleanup(func() { os.RemoveAll(root + ".v4.bak") })
	return root
}

func publishedFiles(t *testing.T, l *Library) []string {
	t.Helper()
	g := l.Native.Snapshot()
	dirs := map[string]bool{}
	for _, b := range g.Canvases {
		dirs[b.Dir(g.Spaces[b.SpaceID])] = true
	}
	for _, c := range g.Conversations {
		dirs[c.Dir(g.Format, g.Spaces[c.SpaceID])] = true
	}
	root, e := os.OpenRoot(l.Root)
	if e != nil {
		t.Fatal(e)
	}
	defer root.Close()
	var files []string
	media := map[string]string{}
	err := fs.WalkDir(root.FS(), "spaces", func(name string, entry fs.DirEntry, e error) error {
		if e != nil {
			return e
		}
		parts := strings.Split(name, "/")
		if len(parts) >= 4 && (parts[2] == "canvases" || parts[2] == "conversations") && !dirs[strings.Join(parts[:4], "/")] {
			t.Errorf("orphan %s", name)
		}
		if entry.IsDir() {
			return nil
		}
		sum, _, err := vault.Digest(t.Context(), root, name)
		if err != nil {
			return err
		}
		files = append(files, name+" "+sum)
		switch filepath.Ext(name) {
		case ".mp4", ".png", ".pdf":
			key := parts[1] + "/" + sum
			if other := media[key]; other != "" {
				t.Errorf("duplicate media %s %s", other, name)
			}
			media[key] = name
		}
		return nil
	})
	if err != nil {
		t.Fatal(err)
	}
	return files
}
