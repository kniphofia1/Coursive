package library

import (
	"context"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

func TestReindexDiscoversLibraryAtLiteralPath(t *testing.T) {
	root := filepath.Join(t.TempDir(), "library [archive]")
	lib := portableReindexFixture(t, root)
	if _, err := lib.Reindex(t.Context()); err != nil {
		t.Fatal(err)
	}
	if lecture, err := lib.Store.Lecture(t.Context(), "lesson"); err != nil || lecture.Dir != sourceDir(t, lib, "lesson") {
		t.Fatalf("lecture at literal path: %+v, %v", lecture, err)
	}
}

func TestReindexAdoptsRealFoldersBeforeLinkedCopies(t *testing.T) {
	lib := portableReindexFixture(t, t.TempDir())
	link := func(target, name string) {
		t.Helper()
		if err := os.Symlink(lib.Abs(target), lib.Abs(name)); err != nil {
			if runtime.GOOS == "windows" {
				t.Skipf("creating a symbolic link is unavailable: %v", err)
			}
			t.Fatal(err)
		}
	}
	owner, _ := lib.Native.Snapshot().Course("course")
	link(owner.Dir(), "spaces/redirected")
	if _, err := lib.Reindex(t.Context()); err == nil {
		t.Fatal("accepted a linked space")
	}
	if err := os.Remove(lib.Abs("spaces/redirected")); err != nil {
		t.Fatal(err)
	}
	lesson := boardDir(t, lib, lectureBoard(t, lib, "lesson"))
	link(lesson, owner.Dir()+"/canvases/redirected")
	if _, err := lib.Reindex(t.Context()); err == nil {
		t.Fatal("accepted a linked canvas")
	}
	if err := os.Remove(lib.Abs(owner.Dir() + "/canvases/redirected")); err != nil {
		t.Fatal(err)
	}
	if _, err := lib.Reindex(t.Context()); err != nil {
		t.Fatal(err)
	}
	if course, err := lib.Store.Course(t.Context(), "course"); err != nil || course.Dir != owner.Dir() {
		t.Fatalf("course claimed by linked copy: %+v, %v", course, err)
	}
	if lecture, err := lib.Store.Lecture(t.Context(), "lesson"); err != nil || lecture.Dir != sourceDir(t, lib, "lesson") {
		t.Fatalf("lecture claimed by linked copy: %+v, %v", lecture, err)
	}
}

func TestReindexCoursewareRequiresRealLocalEntries(t *testing.T) {
	lib := portableReindexFixture(t, t.TempDir())
	lecture := sourceDir(t, lib, "lesson")
	const real = "courseware/week..1.pdf"
	if err := os.Mkdir(lib.Abs(lecture+"/courseware"), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(lib.Abs(lecture+"/"+real), []byte("handout"), 0600); err != nil {
		t.Fatal(err)
	}
	links := map[string]string{"courseware/alias.pdf": real, "linked-courseware": "courseware"}
	for name, target := range links {
		if err := os.Symlink(lib.Abs(lecture+"/"+target), lib.Abs(lecture+"/"+name)); err != nil {
			if runtime.GOOS == "windows" {
				t.Skipf("creating a symbolic link is unavailable: %v", err)
			}
			t.Fatal(err)
		}
	}
	if err := vault.WriteJSON(lib.Abs(lecture+"/lecture.json"), courses.LectureManifest{
		ID: "lesson", CourseID: "course", Title: "Lesson",
		Files: []courses.LectureManifestFile{
			{Path: real, Kind: "courseware", Bytes: 100},
			{Path: "courseware/alias.pdf", Kind: "courseware"},
			{Path: "linked-courseware", Kind: "courseware"},
			{Path: "linked-courseware/week..1.pdf", Kind: "courseware"},
			{Path: "courseware", Kind: "material", Bytes: 81},
		},
	}); err != nil {
		t.Fatal(err)
	}
	if _, err := lib.Reindex(t.Context()); err != nil {
		t.Fatal(err)
	}
	assets, err := lib.Store.Assets(t.Context(), "lesson")
	if err != nil {
		t.Fatal(err)
	}
	sizes := make(map[string]int64)
	for _, asset := range assets {
		sizes[asset.Path] = asset.Bytes
	}
	if len(sizes) != 2 || sizes[lecture+"/"+real] != 7 || sizes[lecture+"/courseware"] != 81 {
		t.Fatalf("indexed assets: %+v", assets)
	}
}

func portableReindexFixture(t *testing.T, root string) *Library {
	t.Helper()
	st, err := store.Open(filepath.Join(t.TempDir(), "library.db"))
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { st.Close() })
	lib, err := Open(root, st)
	if err != nil {
		t.Fatal(err)
	}
	ctx := t.Context()
	if err = st.UpsertCourse(ctx, store.Course{ID: "course", Title: "Course"}); err != nil {
		t.Fatal(err)
	}
	if err = st.UpsertLectures(ctx, []store.Lecture{{ID: "lesson", Title: "Lesson", CourseID: "course"}}); err != nil {
		t.Fatal(err)
	}
	if _, _, _, err = lib.EnsureLecture(ctx, "lesson"); err != nil {
		t.Fatal(err)
	}
	if _, err = st.DB.Exec("DELETE FROM lectures"); err != nil {
		t.Fatal(err)
	}
	if _, err = st.DB.Exec("DELETE FROM courses"); err != nil {
		t.Fatal(err)
	}
	return lib
}

// A rebuilt index must keep notes that belong to no course (top-level notes/).
func TestReindexKeepsLooseNotes(t *testing.T) {
	ctx := context.Background()
	root := t.TempDir()
	st, err := store.Open(filepath.Join(root, "library.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	lib, err := Open(root, st)
	if err != nil {
		t.Fatal(err)
	}
	n, err := lib.SaveNote(ctx, store.Note{Title: "随手记", Body: "不属于任何课程"})
	if err != nil {
		t.Fatal(err)
	}

	// Fresh index over the same files, as after deleting library.db.
	st2, err := store.Open(filepath.Join(t.TempDir(), "library.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer st2.Close()
	lib2, err := Open(root, st2)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := lib2.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	got, err := st2.Note(ctx, n.ID)
	if err != nil {
		t.Fatalf("loose note lost after reindex: %v", err)
	}
	if got.Path != n.Path || got.Body != "不属于任何课程" {
		t.Fatalf("reindexed note = %+v, want path %s", got, n.Path)
	}
}

// A library copied to another device shows its lectures as downloaded.
func TestReindexAdoptsCopiedLectures(t *testing.T) {
	ctx := context.Background()
	root := t.TempDir()
	st, err := store.Open(filepath.Join(root, "library.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	lib, err := Open(root, st)
	if err != nil {
		t.Fatal(err)
	}
	must := func(err error) {
		t.Helper()
		if err != nil {
			t.Fatal(err)
		}
	}
	must(st.UpsertCourse(ctx, store.Course{ID: "C1", Title: "海洋声学"}))
	must(st.UpsertLectures(ctx, []store.Lecture{{ID: "L1", CourseID: "C1", Title: "第一讲", Date: "2026-09-14"}}))
	must(lib.SaveTranscript(ctx, "L1", []store.Segment{{StartMs: 0, EndMs: 1000, Text: "声速剖面"}}, "test"))
	chapters, err := lib.SaveTimeline(ctx, "L1", []store.Chapter{{Title: "第一讲大纲"}})
	must(err)
	lec, _ := st.Lecture(ctx, "L1")
	must(os.MkdirAll(lib.Abs(lec.Dir+"/slides"), 0o755))
	must(os.WriteFile(lib.Abs(lec.Dir+"/slides/0001_t00-00-05.jpg"), []byte("jpg"), 0o644))
	must(os.WriteFile(lib.Abs(lec.Dir+"/slides/index.json"),
		[]byte(`{"items":[{"idx":1,"t_sec":5,"file":"0001_t00-00-05.jpg","is_key":true}]}`), 0o644))
	must(st.PutAsset(ctx, store.Asset{LectureID: "L1", Kind: "slides", Path: lec.Dir + "/slides", Bytes: 3}))
	must(lib.WriteLectureJSON(ctx, "L1"))

	st2, err := store.Open(filepath.Join(t.TempDir(), "library.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer st2.Close()
	lib2, err := Open(root, st2)
	must(err)
	_, err = lib2.Reindex(ctx)
	must(err)
	got, err := st2.Lecture(ctx, "L1")
	must(err)
	if got.Dir != lec.Dir || len(got.Assets) != 2 || got.Segments != 1 {
		t.Fatalf("adopted lecture = %+v, want dir %s with 2 kinds and 1 segment", got, lec.Dir)
	}
	if restored, err := st2.Timeline(ctx, "L1"); err != nil || !slices.Equal(restored, chapters) {
		t.Fatalf("restored timeline = %+v, %v", restored, err)
	}
	slides, _ := st2.Slides(ctx, "L1")
	if len(slides) != 1 || slides[0].TSec != 5 || slides[0].Path != lec.Dir+"/slides/0001_t00-00-05.jpg" {
		t.Fatalf("slides = %+v", slides)
	}
	if c, _ := st2.Course(ctx, "C1"); c.Title != "海洋声学" || c.Dir == "" {
		t.Fatalf("course = %+v", c)
	}
}

func TestReindexDoesNotAttachOldRemoteURLToARetimedSlide(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	lec, err := l.Store.Lecture(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	initial := []courses.SlideDownload{
		{Name: "old.jpg", TSec: 2, RemoteURL: "https://example.test/old-time"},
		{Name: "still-remote.jpg", TSec: 5, RemoteURL: "https://example.test/keep"},
		{Name: "older-canvas-source.jpg", TSec: 7},
	}
	if err := l.DownloadSlides(ctx, lec.ID, initial, func(targets []courses.SlideDownloadTarget) error {
		for _, target := range targets {
			if err := os.WriteFile(target.Destination, []byte("old local frame"), 0600); err != nil {
				return err
			}
		}
		return nil
	}); err != nil {
		t.Fatal(err)
	}
	dir := lec.Dir + "/slides"
	if err := os.WriteFile(l.Abs(dir+"/retimed.jpg"), []byte("new local frame"), 0600); err != nil {
		t.Fatal(err)
	}
	index := l.Abs(dir + "/index.json")
	retimedSec, missingSec := int64(13), int64(5)
	frame, missing := courses.SlideInventoryItem{Idx: 1, TSec: &retimedSec, File: "retimed.jpg", IsKey: true},
		courses.SlideInventoryItem{Idx: 2, TSec: &missingSec, File: "missing.jpg"}
	if err := vault.WriteJSON(index, courses.SlideInventory{LectureID: lec.ID, Items: []courses.SlideInventoryItem{frame, missing}}); err != nil {
		t.Fatal(err)
	}
	want := []store.Slide{
		{Idx: 1, TSec: 13, IsKey: true, Path: dir + "/retimed.jpg"},
		{Idx: 2, TSec: 5, RemoteURL: initial[1].RemoteURL},
	}
	check := func() {
		t.Helper()
		if _, err := l.Reindex(ctx); err != nil {
			t.Fatal(err)
		}
		if got, err := l.Store.Slides(ctx, lec.ID); err != nil || !slices.Equal(got, want) {
			t.Fatalf("slide index after reindex = %+v, %v", got, err)
		}
	}
	check()
	check()
	if _, err := os.Stat(l.Abs(dir + "/older-canvas-source.jpg")); err != nil {
		t.Fatalf("reindex removed a frame that might still be referenced: %v", err)
	}
	frame.File = "old.jpg"
	if err := vault.WriteJSON(index, courses.SlideInventory{LectureID: lec.ID, Items: []courses.SlideInventoryItem{frame, frame}}); err != nil {
		t.Fatal(err)
	}
	check()
	frame.TSec = nil
	if err := vault.WriteJSON(index, courses.SlideInventory{LectureID: lec.ID, Items: []courses.SlideInventoryItem{frame}}); err != nil {
		t.Fatal(err)
	}
	check()
}

// A note whose file was deleted on another device leaves the index.
func TestReindexDropsDeletedNotes(t *testing.T) {
	ctx := context.Background()
	root := t.TempDir()
	st, err := store.Open(filepath.Join(root, "library.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	lib, err := Open(root, st)
	if err != nil {
		t.Fatal(err)
	}
	n, err := lib.SaveNote(ctx, store.Note{Title: "要删的", Body: "x"})
	if err != nil {
		t.Fatal(err)
	}
	os.Remove(lib.Abs(n.Path))
	if _, err := lib.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	if _, err := st.Note(ctx, n.ID); err == nil {
		t.Fatal("note without a file stayed in the index")
	}
}

func TestReindexReadsLectureTextOnlyFromItsIndexedDirectory(t *testing.T) {
	lib, original := reviewFixture(t)
	ctx := context.Background()
	lec, err := lib.Store.Lecture(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	timeline, err := lib.SaveTimeline(ctx, lec.ID, []store.Chapter{{Title: "当前章节"}})
	if err != nil {
		t.Fatal(err)
	}
	// A stale copy can arrive through a file sync while the original remains.
	other := lib.Abs(filepath.Join(filepath.Dir(lec.Dir), ".stale-copy"))
	if err := os.Mkdir(other, 0700); err != nil {
		t.Fatal(err)
	}
	manifest, err := os.ReadFile(lib.Abs(lec.Dir + "/lecture.json"))
	if err != nil {
		t.Fatal(err)
	}
	for name, contents := range map[string][]byte{
		"lecture.json":   manifest,
		"transcript.srt": []byte("1\n00:00:00,000 --> 00:00:02,000\n过期副本\n"),
		"timeline.txt":   []byte("00:00-00:02：过期大纲\n"),
	} {
		if err := os.WriteFile(filepath.Join(other, name), contents, 0600); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := lib.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	if got, err := lib.Store.Segments(ctx, lec.ID, 0, 0); err != nil || !slices.Equal(got, original) {
		t.Errorf("a different directory overwrote the transcript: %+v, %v", got, err)
	}
	if got, err := lib.Store.Timeline(ctx, lec.ID); err != nil || !slices.Equal(got, timeline) {
		t.Errorf("a different directory overwrote the timeline: %+v, %v", got, err)
	}
	if got, err := lib.Store.Lecture(ctx, lec.ID); err != nil || got.Dir != lec.Dir {
		t.Errorf("lecture directory changed: %+v, %v", got, err)
	}
}

func TestReindexKeepsRegisteredNoteWhenADuplicateArrives(t *testing.T) {
	l, st := openLib(t)
	ctx := context.Background()
	current, err := l.SaveNote(ctx, store.Note{Title: "A", Body: "indexed text", Pinned: true})
	if err != nil {
		t.Fatal(err)
	}
	original, err := os.ReadFile(l.Abs(current.Path))
	if err != nil {
		t.Fatal(err)
	}
	previous := strings.Replace(string(original), "indexed text", "stale duplicate", 1)
	duplicate := l.Native.Snapshot().Personal().Dir() + "/materials/notes/zz-duplicate.md"
	if err := os.WriteFile(l.Abs(duplicate), []byte(previous), 0600); err != nil {
		t.Fatal(err)
	}
	now := strings.Replace(string(original), "indexed text", "current disk edit", 1)
	if err := os.WriteFile(l.Abs(current.Path), []byte(now), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	got, err := st.Note(ctx, current.ID)
	if err != nil || got.Path != current.Path || got.Body != "current disk edit" || !got.Pinned {
		t.Fatalf("reindex replaced the current note: %+v, %v", got, err)
	}
	if kept, err := os.ReadFile(l.Abs(duplicate)); err != nil || string(kept) != previous {
		t.Fatalf("reindex touched the duplicate: %q, %v", kept, err)
	}
}

func TestReindexPreservesIndexedFieldsWhenNoteMoves(t *testing.T) {
	l, st := openLib(t)
	ctx := context.Background()
	current, err := l.SaveNote(ctx, store.Note{Title: "笔记", Body: "正文", Pinned: true})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := st.DB.Exec("UPDATE notes SET created_at=120 WHERE id=?", current.ID); err != nil {
		t.Fatal(err)
	}
	moved := l.Native.Snapshot().Personal().Dir() + "/materials/notes/nested/moved.md"
	if err := os.MkdirAll(filepath.Dir(l.Abs(moved)), 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(l.Abs(current.Path), l.Abs(moved)); err != nil {
		t.Fatal(err)
	}
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	got, err := st.Note(ctx, current.ID)
	if err != nil || got.Path != moved || got.Body != current.Body || !got.Pinned || got.CreatedAt != 120 {
		t.Fatalf("reindex lost metadata on a moved note: %+v, %v", got, err)
	}
}

func TestReindexColdDuplicatePrecedenceAndNextRefresh(t *testing.T) {
	l, st := openLib(t)
	ctx := context.Background()
	n, err := l.SaveNote(ctx, store.Note{Title: "A", Body: "first"})
	if err != nil {
		t.Fatal(err)
	}
	raw, err := os.ReadFile(l.Abs(n.Path))
	if err != nil {
		t.Fatal(err)
	}
	last := l.Native.Snapshot().Personal().Dir() + "/materials/notes/z/duplicate.md"
	if err := os.MkdirAll(filepath.Dir(l.Abs(last)), 0700); err != nil {
		t.Fatal(err)
	}
	other := []byte(strings.Replace(string(raw), "first", "last", 1))
	if err := os.WriteFile(l.Abs(last), other, 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := st.DB.Exec("DELETE FROM notes"); err != nil {
		t.Fatal(err)
	}
	for range 2 {
		if indexed, err := l.Reindex(ctx); err != nil || indexed != 1 {
			t.Fatalf("import indexed %d rows: %v", indexed, err)
		}
		got, err := st.Note(ctx, n.ID)
		if err != nil || got.Path != last || got.Body != "last" {
			t.Fatalf("import precedence changed: %+v, %v", got, err)
		}
	}
	for rel, want := range map[string][]byte{n.Path: raw, last: other} {
		if got, err := os.ReadFile(l.Abs(rel)); err != nil || !slices.Equal(got, want) {
			t.Fatalf("reindex modified %q: %q, %v", rel, got, err)
		}
	}
}

func TestReindexDoesNotRecordAnUnchangedNoteAsEdited(t *testing.T) {
	l, st := openLib(t)
	ctx := context.Background()
	n, err := l.SaveNote(ctx, store.Note{Title: "笔记", Body: "旧的搜索内容"})
	if err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	past := now.AddDate(0, 0, -2).Unix()
	if _, err := st.DB.Exec("UPDATE notes SET created_at=?,updated_at=? WHERE id=?", past, past, n.ID); err != nil {
		t.Fatal(err)
	}
	if _, err := st.DB.Exec(`CREATE TABLE note_updates(n INTEGER NOT NULL);
INSERT INTO note_updates VALUES(0);
CREATE TRIGGER count_note_updates AFTER UPDATE ON notes BEGIN UPDATE note_updates SET n=n+1; END;`); err != nil {
		t.Fatal(err)
	}
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	var writes int
	if err := st.DB.QueryRow("SELECT n FROM note_updates").Scan(&writes); err != nil || writes != 0 {
		t.Errorf("an unchanged note caused %d updates: %v", writes, err)
	}
	day := now.Format("2006-01-02")
	days, err := st.ActivityDays(ctx, day, day, "")
	if err != nil || len(days) != 1 || days[0].NotesEdited != 0 {
		t.Errorf("reindex counted as a note edit: %+v, %v", days, err)
	}
	read, err := os.ReadFile(l.Abs(n.Path))
	if err != nil {
		t.Fatal(err)
	}
	changed := strings.Replace(string(read), "旧的搜索内容", "新学到的内容", 1)
	if err := os.WriteFile(l.Abs(n.Path), []byte(changed), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	if hits, err := st.Search(ctx, "新学到", "", 8); err != nil || len(hits) != 1 || hits[0].NoteID != n.ID {
		t.Errorf("changed note did not update search: %+v, %v", hits, err)
	}
	days, err = st.ActivityDays(ctx, day, day, "")
	if err != nil || len(days) != 1 || days[0].NotesEdited != 1 {
		t.Errorf("a real disk edit was not recorded: %+v, %v", days, err)
	}
}

func sourceDir(t *testing.T, l *Library, lecture string) string {
	t.Helper()
	g := l.Native.Snapshot()
	board, ok := g.Lecture(lecture)
	if !ok {
		t.Fatal("no source", lecture)
	}
	return board.SourceDir(g.Spaces[board.SpaceID])
}
