package library

import (
	"bytes"
	"os"
	"path/filepath"
	"reflect"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestApplyIndexChangesMatchesDisposableRebuild(t *testing.T) {
	ctx := t.Context()
	l := reopenIndex(t, upgradedFixture(t))
	a, err := l.SaveNote(ctx, store.Note{Title: "Change", Body: "body before", Pinned: true, LectureID: "L"})
	if err != nil {
		t.Fatal(err)
	}
	b, err := l.SaveNote(ctx, store.Note{Title: "Delete", Body: "gone", LectureID: "L"})
	if err != nil {
		t.Fatal(err)
	}
	board, err := l.CreateCanvas(ctx, "Finish", nil)
	if err != nil {
		t.Fatal(err)
	}
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	raw, err := root.ReadFile(a.Path)
	if err != nil || !bytes.Contains(raw, []byte(a.Body)) {
		t.Fatal(err)
	}
	if err = root.WriteFile(a.Path, bytes.ReplaceAll(raw, []byte(a.Body), []byte("after change")), 0600); err != nil {
		t.Fatal(err)
	}
	if err = root.Remove(b.Path); err != nil {
		t.Fatal(err)
	}
	g := l.Native.Snapshot()
	c := g.Canvases[board.ID]
	s := g.Spaces[c.SpaceID]
	c.Title = "Remote title"
	canvasFile := c.Dir(s) + "/canvas.json"
	if err = spaces.Write(root, canvasFile, c); err != nil {
		t.Fatal(err)
	}
	conv := spaces.Conversation{ID: "discussion", Kind: "canvas", SpaceID: s.ID, CanvasID: c.ID}
	chatFile := conv.Dir(g.Format, s) + "/conversation.json"
	if err = spaces.Write(root, chatFile, conv); err != nil {
		t.Fatal(err)
	}
	files := spaces.FileChanges{a.Path: false, b.Path: true, canvasFile: false, chatFile: false, s.Dir() + "/space.json": false}
	for i := 0; i < 2; i++ {
		changes, err := l.Courses.ApplyIndexChanges(ctx, files)
		if err != nil || !changes.Canvases[c.ID] || !changes.Spaces[s.ID] || !changes.Conversations[conv.ID] {
			t.Fatal(err, changes)
		}
	}
	if got, err := l.Store.Note(ctx, a.ID); err != nil || got.Body != "after change" || !got.Pinned {
		t.Fatal(got, err)
	}
	if _, err := l.Store.Note(ctx, b.ID); err == nil {
		t.Fatal("stale deleted note")
	}
	before := domainSnapshot(t, l)
	graph := l.Native.Snapshot()
	discardIndex(t, l)
	fresh := reopenIndex(t, l.Root)
	after := domainSnapshot(t, fresh)
	for name, rows := range before {
		if !reflect.DeepEqual(rows, after[name]) {
			t.Errorf("%s: %s != %s", name, rows, after[name])
		}
	}
	if len(before) != len(after) || !reflect.DeepEqual(graph, fresh.Native.Snapshot()) {
		t.Fatal("incremental graph or tables differ", filepath.Base(l.Root))
	}
}
