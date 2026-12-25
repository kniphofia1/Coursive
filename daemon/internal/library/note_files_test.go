package library

import (
	"bytes"
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestLectureNotePathsPreserveIndependentManifestData(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	must(l.Store.UpsertLectures(ctx, []store.Lecture{{ID: "two", CourseID: "os", Title: "第二节"}}))
	_, _, source, err := l.EnsureLecture(ctx, "one")
	must(err)
	_, _, target, err := l.EnsureLecture(ctx, "two")
	must(err)
	const remoteNote = "notes/shared.md"
	const rawManifest = `{"id":"LECTURE","course_id":"os","files":[{"kind":"video","path":"recording.mp4","future":42}],"timeline":"timeline.txt","notes":["notes/shared.md"],"extension":{"number":9007199254740993}}`
	for id, dir := range map[string]string{"one": source, "two": target} {
		must(os.WriteFile(l.Abs(dir+"/lecture.json"), []byte(strings.Replace(rawManifest, "LECTURE", id, 1)), 0600))
	}
	assertManifest := func(dir string, want ...string) {
		t.Helper()
		data, err := os.ReadFile(l.Abs(dir + "/lecture.json"))
		must(err)
		var fields map[string]json.RawMessage
		must(json.Unmarshal(data, &fields))
		var notes []string
		must(json.Unmarshal(fields["notes"], &notes))
		if !slices.Equal(notes, want) {
			t.Fatalf("%s note paths = %v, want %v", dir, notes, want)
		}
		for field, expected := range map[string]string{
			"files":     `[{"kind":"video","path":"recording.mp4","future":42}]`,
			"timeline":  `"timeline.txt"`,
			"extension": `{"number":9007199254740993}`,
		} {
			var value bytes.Buffer
			must(json.Compact(&value, fields[field]))
			if value.String() != expected {
				t.Errorf("%s changed %s to %s", dir, field, value.String())
			}
		}
	}
	note, err := l.SaveNote(ctx, store.Note{LectureID: "one", Title: "Summary", Body: "first"})
	must(err)
	assertManifest(source, remoteNote, strings.TrimPrefix(note.Path, source+"/"))

	manifestPath := l.Abs(source + "/lecture.json")
	stamp := time.Unix(1_600_000_000, 0)
	must(os.Chtimes(manifestPath, stamp, stamp))
	note.Body = "updated content"
	note, err = l.SaveNote(ctx, note)
	must(err)
	info, err := os.Stat(manifestPath)
	must(err)
	if !info.ModTime().Equal(stamp) {
		t.Fatal("content edit rewrote the unchanged lecture manifest")
	}

	note.Title = "Renamed summary"
	note, err = l.SaveNote(ctx, note)
	must(err)
	assertManifest(source, remoteNote, strings.TrimPrefix(note.Path, source+"/"))

	note.LectureID = "two"
	note, err = l.SaveNote(ctx, note)
	must(err)
	assertManifest(source, remoteNote)
	assertManifest(target, remoteNote, strings.TrimPrefix(note.Path, target+"/"))
	must(l.DeleteNote(ctx, note.ID))
	assertManifest(target, remoteNote)
}

func TestLectureNoteEditsSurviveAnUnreadableManifest(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	_, _, dir, err := l.EnsureLecture(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	manifest := l.Abs(dir + "/lecture.json")
	if err := os.Remove(manifest); err != nil {
		t.Fatal(err)
	}
	note, err := l.SaveNote(ctx, store.Note{LectureID: "one", Title: "New note", Body: "my text"})
	if err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(manifest)
	var created courses.LectureManifest
	if err != nil || json.Unmarshal(data, &created) != nil || created.ID != "one" ||
		created.Schema != courses.LectureManifestSchema || !slices.Equal(created.Notes, []string{strings.TrimPrefix(note.Path, dir+"/")}) {
		t.Fatalf("first note did not initialize a portable manifest: %s, %v", data, err)
	}
	const damaged = `{"partial"`
	if err := os.WriteFile(manifest, []byte(damaged), 0600); err != nil {
		t.Fatal(err)
	}
	note.Title, note.Body = "Renamed", "keep this edit"
	note, err = l.SaveNote(ctx, note)
	if err != nil {
		t.Fatal(err)
	}
	if raw, err := os.ReadFile(l.Abs(note.Path)); err != nil || !strings.Contains(string(raw), "keep this edit") {
		t.Fatalf("edit missing from Markdown: %q, %v", raw, err)
	}
	if err := os.Remove(manifest); err != nil {
		t.Fatal(err)
	}
	note.Body = "keep another edit"
	note, err = l.SaveNote(ctx, note)
	if err != nil {
		t.Fatal(err)
	}
	data, err = os.ReadFile(manifest)
	if err != nil || json.Unmarshal(data, &created) != nil ||
		!slices.Equal(created.Notes, []string{strings.TrimPrefix(note.Path, dir+"/")}) {
		t.Fatalf("editing an existing note failed to restore its missing manifest: %s, %v", data, err)
	}
	if err := os.WriteFile(manifest, []byte(damaged), 0600); err != nil {
		t.Fatal(err)
	}
	if err := l.DeleteNote(ctx, note.ID); err != nil {
		t.Fatal(err)
	}
	if raw, err := os.ReadFile(manifest); err != nil || string(raw) != damaged {
		t.Fatalf("note edit or deletion replaced the unreadable manifest: %q, %v", raw, err)
	}
}

func TestNoteCommitFailureKeepsDiskAndIndex(t *testing.T) {
	for _, operation := range []string{"create", "edit", "rename", "delete"} {
		t.Run(operation, func(t *testing.T) {
			l, st := openLib(t)
			ctx := context.Background()
			n := store.Note{ID: "n1", Title: "old", Body: "before"}
			var before []byte
			if operation != "create" {
				var err error
				n, err = l.SaveNote(ctx, n)
				if err != nil {
					t.Fatal(err)
				}
				before, err = os.ReadFile(l.Abs(n.Path))
				if err != nil {
					t.Fatal(err)
				}
			}
			event := map[string]string{"create": "INSERT", "edit": "UPDATE", "rename": "UPDATE", "delete": "DELETE"}[operation]
			allowCommit := rejectMirrorCommit(t, st.DB, event+" ON notes")
			var err error
			n.Body = "after"
			if operation == "rename" {
				n.Title = "new"
			}
			if operation == "delete" {
				err = l.DeleteNote(ctx, n.ID)
			} else {
				_, err = l.SaveNote(ctx, n)
			}
			requireMirrorCommitFailure(t, err)
			got, err := st.Note(ctx, n.ID)
			files, globErr := filepath.Glob(l.Abs(l.Native.Snapshot().Personal().Dir() + "/materials/notes/*.md"))
			if globErr != nil {
				t.Fatal(globErr)
			}
			if operation == "create" {
				if !errors.Is(err, sql.ErrNoRows) || len(files) != 0 {
					t.Fatalf("orphan note after failed create: %v %v", files, err)
				}
			} else {
				if err != nil || got.Title != "old" || got.Body != "before" || len(files) != 1 || files[0] != l.Abs(n.Path) {
					t.Fatalf("after failed %s: %+v, %v, files %v", operation, got, err, files)
				}
				raw, err := os.ReadFile(files[0])
				if err != nil || !bytes.Equal(before, raw) {
					t.Fatalf("original Markdown changed: %q, %v", raw, err)
				}
			}
			allowCommit()
			if operation == "delete" {
				err = l.DeleteNote(ctx, n.ID)
			} else {
				_, err = l.SaveNote(ctx, n)
			}
			if err != nil || journals(t, l) != 0 {
				t.Fatalf("retry failed: %v", err)
			}
			if _, err := l.Reindex(ctx); err != nil {
				t.Fatal(err)
			}
			got, err = st.Note(ctx, n.ID)
			if operation == "delete" {
				if !errors.Is(err, sql.ErrNoRows) {
					t.Fatalf("deleted note returned after reindex: %+v, %v", got, err)
				}
			} else if err != nil || got.Title != n.Title || got.Body != n.Body {
				t.Fatalf("saved note changed during reindex: %+v, %v", got, err)
			}
		})
	}
}

func TestDeleteNoteKeepsIndexWhenPathIsADirectory(t *testing.T) {
	l, st := openLib(t)
	ctx := context.Background()
	n, err := l.SaveNote(ctx, store.Note{Title: "draft", Body: "user text"})
	if err != nil {
		t.Fatal(err)
	}
	if err = os.Remove(l.Abs(n.Path)); err != nil {
		t.Fatal(err)
	}
	if err = os.Mkdir(l.Abs(n.Path), 0700); err != nil {
		t.Fatal(err)
	}
	if err = l.DeleteNote(ctx, n.ID); err == nil {
		t.Fatal("removed a directory in place of a note")
	}
	if _, err = st.Note(ctx, n.ID); err != nil {
		t.Fatal(err)
	}
}

func TestReindexedNestedNoteCanBeMovedAndDeleted(t *testing.T) {
	l, st := openLib(t)
	ctx := context.Background()
	n, err := l.SaveNote(ctx, store.Note{Title: "old", Body: "before"})
	if err != nil {
		t.Fatal(err)
	}
	nested := l.Native.Snapshot().Personal().Dir() + "/materials/notes/user-folder/old.md"
	if err := os.MkdirAll(filepath.Dir(l.Abs(nested)), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(l.Abs(n.Path), l.Abs(nested)); err != nil {
		t.Fatal(err)
	}
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	indexed, err := st.Note(ctx, n.ID)
	if err != nil || indexed.Path != nested {
		t.Fatalf("reindex read %+v, %v", indexed, err)
	}
	n.BaseBody, n.Body, n.Title = &indexed.Body, "after", "new"
	renamed, err := l.SaveNote(ctx, n)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(l.Abs(nested)); !os.IsNotExist(err) {
		t.Fatalf("the old file survived: %v", err)
	}
	if err := l.DeleteNote(ctx, renamed.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(l.Abs(renamed.Path)); !os.IsNotExist(err) {
		t.Fatalf("the renamed file survived delete: %v", err)
	}
}
