package library_test

import (
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/library"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/testfixture/v4"
	"github.com/walkerkiller/coursive/daemon/internal/upgrade"
)

func TestNativeRoundTrip(t *testing.T) {
	source := v4.Build(t)
	active := filepath.Join(t.TempDir(), "library")
	if err := os.Mkdir(active, 0700); err != nil {
		t.Fatal(err)
	}
	ctx := t.Context()
	if _, e := upgrade.Stage(ctx, source, active, "shared", nil); e != nil {
		t.Fatal(e)
	}
	if _, e := upgrade.Activate(ctx, source, active, nil); e != nil {
		t.Fatal(e)
	}
	open := func() *library.Library {
		st, e := store.Open(filepath.Join(active, "library.db"))
		if e != nil {
			t.Fatal(e)
		}
		t.Cleanup(func() { st.Close() })
		lib, e := library.Open(active, st)
		if e != nil {
			t.Fatal(e)
		}
		if _, e = lib.Reindex(ctx); e != nil {
			t.Fatal(e)
		}
		return lib
	}
	lib := open()
	// A migrated database can carry obsolete file bindings in addition to
	// the durable device and learning tables. Reuse it before the empty-index run.
	if err := lib.Store.PutAsset(ctx, store.Asset{LectureID: "L", Kind: "video", Path: "retired/movie.mp4"}); err != nil {
		t.Fatal(err)
	}
	nativeNote, err := lib.SaveNote(ctx, store.Note{Title: "Rebind", Body: "keep", LectureID: "L"})
	if err != nil {
		t.Fatal(err)
	}
	stale := nativeNote
	stale.Path = "retired/notes/note.md"
	stale.Pinned = true
	if err = lib.Store.PutNote(ctx, stale); err != nil {
		t.Fatal(err)
	}
	if _, err = lib.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	bound, err := lib.Store.Note(ctx, nativeNote.ID)
	if err != nil || bound.Path != nativeNote.Path || !bound.Pinned || bound.Body != "keep" {
		t.Fatal("note not rebound", err, bound)
	}
	current, err := lib.Store.Assets(ctx, "L")
	if err != nil || len(current) != 4 {
		t.Fatal("stale asset survived rebuild", len(current), err)
	}
	g := lib.Native.Snapshot()
	root, err := os.OpenRoot(active)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	linked, err := g.Resolve(root, "coursive-app://lecture/L?t=3")
	if err != nil || linked.MaterialID == "" || !strings.Contains(linked.URI, "start_ms=3000") {
		t.Fatal(linked, err)
	}
	canvasLink, err := g.Resolve(root, "coursive://canvas/lec%3AL/card%2Femoji?ink=1")
	if err != nil || canvasLink.CanvasID != "lec:L" || canvasLink.ObjectID != "card/emoji" {
		t.Fatal(canvasLink, err)
	}
	b, ok := g.Lecture("L")
	if !ok || b.ID != "lec:L" {
		t.Fatal("missing lecture canvas")
	}
	d, err := lib.StudyCanvas(ctx, "L")
	if err != nil || len(d.Objects) != 4 || len(d.Strokes) != 1 || len(d.Objects[2].Sources) != 3 {
		t.Fatal("read", err, len(d.Objects))
	}
	a := d.Objects[2].Sources[0]
	if a.WorkspaceID != b.ID || a.ObjectID != "memo" || a.Start != 1 || a.End != 3 || a.Quote != "😀" {
		t.Fatal(a)
	}
	pdf, err := lib.StudySource(ctx, "L", d.Objects[1].Source)
	if err != nil {
		t.Fatal(err)
	}
	pdf.Close()
	d.Objects[2].X = 42
	edited, err := lib.SaveStudyCanvas(ctx, "L", d)
	if err != nil {
		t.Fatal("save", err)
	}
	chat, err := lib.StudyConversation(ctx, "L", "chat", nil)
	if err != nil || len(chat.Turns) != 1 || !strings.Contains(chat.Turns[0].Answer, "coursive://material/") {
		t.Fatal("chat", err)
	}
	chat.Draft = "new draft"
	if _, err = lib.StudyConversation(ctx, "L", "chat", &chat); err != nil {
		t.Fatal("save chat", err)
	}
	const loose = "nb:0123456789abcdef0123456789abcdef"
	note, err := lib.NotebookCanvas(ctx, loose, nil)
	if err != nil || len(note.Objects) != 1 {
		t.Fatal("notebook", err)
	}
	note.Objects[0].Text = "modified"
	if _, err = lib.NotebookCanvas(ctx, loose, &note); err != nil {
		t.Fatal("edit", err)
	}
	lib.Store.Close()
	for _, suffix := range []string{"", "-shm", "-wal"} {
		if e := os.Remove(filepath.Join(active, "library.db"+suffix)); e != nil && !errors.Is(e, os.ErrNotExist) {
			t.Fatal(e)
		}
	}
	again := open()
	saved, err := again.StudyCanvas(ctx, "L")
	if err != nil || saved.BaseHash != edited.BaseHash || saved.Objects[2].X != 42 || saved.Objects[2].Sources[0].ObjectID != "memo" {
		t.Fatal("reload", err)
	}
	restored, err := again.StudyConversation(ctx, "L", "chat", nil)
	if err != nil || restored.Draft != "new draft" {
		t.Fatal("reload chat", err)
	}
	restoredNote, err := again.NotebookCanvas(ctx, loose, nil)
	if err != nil || restoredNote.Objects[0].Text != "modified" {
		t.Fatal("reload loose", err)
	}
	assets, err := again.Store.Assets(ctx, "L")
	if err != nil || len(assets) != 4 {
		for _, asset := range assets {
			t.Log(asset.Kind)
		}
		t.Fatal("assets", len(assets), err)
	}
	segments, err := again.Store.Segments(ctx, "L", 0, 0)
	if err != nil || len(segments) == 0 {
		t.Fatal("segments", err)
	}
	for _, old := range []string{"courses", "notebooks", "spaces/ownership.json"} {
		if _, e := os.Stat(filepath.Join(active, old)); !errors.Is(e, os.ErrNotExist) {
			t.Fatal(old, e)
		}
	}
}
