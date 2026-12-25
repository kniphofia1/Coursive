package library

import (
	"context"
	"crypto/rand"
	"errors"
	"io"
	"os"
	"reflect"
	"strings"
	"testing"

	boardpkg "github.com/walkerkiller/coursive/daemon/internal/canvas"
)

func TestPersonalIsWritableWithoutCourses(t *testing.T) {
	l, _ := openLib(t)
	ctx := context.Background()
	s, err := l.Spaces(ctx, nil, "", boardpkg.SpaceAction{})
	if err != nil || len(s) != 1 || s[0].ID != l.PersonalSpace() {
		t.Fatal(s, err)
	}
	if _, err = l.UploadFolderMaterial(ctx, l.PersonalSpace(), "notes.pdf", strings.NewReader("content")); err != nil {
		t.Fatal(err)
	}
	items, err := l.CanvasFolder(ctx, l.PersonalSpace(), "")
	if err != nil || len(items.Items) != 1 || items.Items[0].Size != 7 {
		t.Fatal(items, err)
	}
}

func TestSpaceProjectionSurvivesInterruptedMigration(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	nb, err := l.CreateCanvas(ctx, "legacy", nil)
	if err != nil {
		t.Fatal(err)
	}
	linked, err := l.CreateCanvas(ctx, "linked", []string{"os"})
	if err != nil {
		t.Fatal(err)
	}
	sessions := map[string]boardpkg.SessionOwner{"s": {Canvas: nb.ID}, "course": {Course: "os"}}
	query := func(id, action, canvas string) *boardpkg.Space {
		t.Helper()
		spaces, err := l.Spaces(ctx, sessions, id, boardpkg.SpaceAction{Action: action, Canvas: canvas, Confirm: true})
		if err != nil {
			t.Fatal(err)
		}
		return spaces[0]
	}
	owner, _ := l.Native.Snapshot().Course("os")
	course := owner.ID
	if p := query(l.PersonalSpace(), "", ""); len(p.Canvases) != 1 || p.Canvases[0] != nb.ID {
		t.Fatal(p)
	}
	query(l.PersonalSpace(), "moveCanvas", linked.ID)
	first := query(course, "moveCanvas", nb.ID)
	if len(first.References) != 1 || len(first.Materials) == 0 || len(first.Conversations) != 2 {
		t.Fatal(first)
	}
	if err := os.WriteFile(l.Abs("spaces/.publish-"+rand.Text()+".tmp"), []byte("{"), 0600); err != nil {
		t.Fatal(err)
	}
	l, err = Open(l.Root, l.Store)
	if err != nil {
		t.Fatal(err)
	}
	if next := query(course, "", ""); !reflect.DeepEqual(first, next) {
		t.Fatal(next)
	}
	if next := query(course, "moveCanvas", nb.ID); !reflect.DeepEqual(first, next) {
		t.Fatal(next)
	}
	if _, err := l.Spaces(ctx, nil, course, boardpkg.SpaceAction{Action: "trash"}); err == nil {
		t.Fatal("missing confirmation")
	}
	for _, action := range []string{"trash", "restore", "archive", "restore", "dissolve"} {
		query(course, action, "")
	}
	if p := query(l.PersonalSpace(), "", ""); len(p.Canvases) != 2 || len(p.Roots) != 2 || len(p.Conversations) != 2 || len(p.Materials) == 0 {
		t.Fatal(p)
	}
	if restored := query(course, "restore", ""); !reflect.DeepEqual(first, restored) {
		t.Fatal(restored)
	}
	if _, err = l.CanvasSummaryOf(ctx, nb.ID); err != nil {
		t.Fatal(err)
	}
}

func TestRejectUnknownCanvasAndDamagedOwnership(t *testing.T) {
	l, _ := openLib(t)
	if _, e := l.Spaces(t.Context(), nil, l.PersonalSpace(), boardpkg.SpaceAction{Action: "moveCanvas", Canvas: "nb:absent"}); !errors.Is(e, boardpkg.ErrStudyInvalid) {
		t.Fatal(e)
	}
	path := l.Abs(l.Native.Snapshot().Personal().Dir() + "/space.json")
	for _, raw := range []string{"{", `{"state":"oops"}`} {
		if e := os.WriteFile(path, []byte(raw), 0600); e != nil {
			t.Fatal(e)
		}
		if _, e := Open(l.Root, l.Store); e == nil {
			t.Fatal(e)
		}
		if b, e := os.ReadFile(path); e != nil || string(b) != raw {
			t.Fatal("damaged record overwritten")
		}
	}
}

func TestMovePersonalOriginalToActiveCourse(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	owner, _ := l.Native.Snapshot().Course("os")
	course := owner.ID
	move := func(dest, name string) error {
		_, err := l.Spaces(ctx, nil, dest, boardpkg.SpaceAction{Action: "moveMaterial", Path: name})
		return err
	}
	upload := func(root, name, body string) {
		t.Helper()
		if _, err := l.UploadFolderMaterial(ctx, root, name, strings.NewReader(body)); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := l.CreateMaterialDirectory(ctx, l.PersonalSpace(), "papers"); err != nil {
		t.Fatal(err)
	}
	upload(l.PersonalSpace(), "papers/one.pdf", "original")
	for _, test := range [][2]string{{course, "../one.pdf"}, {course, "papers"}, {l.PersonalSpace(), "papers/one.pdf"}, {"course:missing", "papers/one.pdf"}} {
		if err := move(test[0], test[1]); err == nil {
			t.Fatal("unexpected move", test)
		}
	}
	if err := move(course, "papers/one.pdf"); err != nil {
		t.Fatal(err)
	}
	if _, err := l.OpenFolderMaterial(ctx, l.PersonalSpace(), "papers/one.pdf"); !errors.Is(err, os.ErrNotExist) {
		t.Fatal(err)
	}
	if _, err := os.Stat(l.Abs("spaces/ownership.json")); !errors.Is(err, os.ErrNotExist) {
		t.Fatal(err)
	}
	upload(l.PersonalSpace(), "one.pdf", "keep")
	if err := move(course, "one.pdf"); !errors.Is(err, boardpkg.ErrStudyConflict) {
		t.Fatal(err)
	}
	for root, want := range map[string]string{course: "original", l.PersonalSpace(): "keep"} {
		f, err := l.OpenFolderMaterial(ctx, root, "one.pdf")
		if err != nil {
			t.Fatal(err)
		}
		b, err := io.ReadAll(f)
		f.Close()
		if err != nil || string(b) != want {
			t.Fatal(root, string(b), err)
		}
	}
	if _, err := l.Spaces(ctx, nil, course, boardpkg.SpaceAction{Action: "archive"}); err != nil {
		t.Fatal(err)
	}
	upload(l.PersonalSpace(), "two.pdf", "keep")
	if err := move(course, "two.pdf"); !errors.Is(err, boardpkg.ErrStudyInvalid) {
		t.Fatal(err)
	}
}

func TestShelfSearchFollowsMovesWithoutExpandingScopedSearch(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	if _, err := l.UploadFolderMaterial(ctx, l.PersonalSpace(), "Methods.pdf", strings.NewReader("a")); err != nil {
		t.Fatal(err)
	}
	check := func(pack string) {
		t.Helper()
		hits, err := l.ShelfSearch(ctx, "method", 40)
		if err != nil || len(hits) != 1 || hits[0].Title != "Methods.pdf" || hits[0].PackID != pack {
			t.Fatal(hits, err)
		}
		if hits, err = l.UnifiedSearch(ctx, "method", "", "os", 40); err != nil || len(hits) != 0 {
			t.Fatal(hits, err)
		}
	}
	check("")
	owner, _ := l.Native.Snapshot().Course("os")
	course := owner.ID
	if _, err := l.Spaces(ctx, nil, course, boardpkg.SpaceAction{Action: "moveMaterial", Path: "Methods.pdf"}); err != nil {
		t.Fatal(err)
	}
	check("os")
}

func TestMoveCanvasRebasesSharedMaterials(t *testing.T) {
	l, _ := openLib(t)
	ctx := t.Context()
	course, e := l.CreateLocalCourse(ctx, "New", "")
	if e != nil {
		t.Fatal(e)
	}
	dest, _ := l.Native.Snapshot().Course(course.ID)
	book, e := l.CreateCanvas(ctx, "Move", nil)
	if e != nil {
		t.Fatal(e)
	}
	if _, e = l.UploadFolderMaterial(ctx, book.ID, "outline.md", strings.NewReader("shared text")); e != nil {
		t.Fatal(e)
	}
	imported, e := l.PlaceFolderMaterial(ctx, book.ID, "outline.md")
	if e != nil {
		t.Fatal(e)
	}
	doc, e := l.NotebookCanvas(ctx, book.ID, nil)
	if e != nil {
		t.Fatal(e)
	}
	doc.Objects = imported.Objects
	if _, e = l.NotebookCanvas(ctx, book.ID, &doc); e != nil {
		t.Fatal(e)
	}
	if _, e = l.Spaces(ctx, nil, dest.ID, boardpkg.SpaceAction{Action: "moveCanvas", Canvas: book.ID}); e != nil {
		t.Fatal(e)
	}
	if _, e = l.Reindex(ctx); e != nil {
		t.Fatal(e)
	}
	d, e := l.NotebookCanvas(ctx, book.ID, nil)
	if e != nil || len(d.Objects) != 1 || d.Objects[0].ID != imported.Objects[0].ID {
		t.Fatal(d, e)
	}
	g := l.Native.Snapshot()
	if len(g.Personal().Materials) != 1 || len(g.Spaces[dest.ID].Materials) != 1 {
		t.Fatal("lost original or duplicate copy")
	}
	for _, s := range []string{g.Personal().ID, dest.ID} {
		owner := g.Spaces[s]
		f := owner.Materials[0]
		body, e := os.ReadFile(l.Abs(owner.Dir() + "/" + f.Path))
		if e != nil || string(body) != "shared text" {
			t.Fatal(e)
		}
	}
	if _, e = l.NotebookCanvas(ctx, book.ID, &d); e != nil {
		t.Fatal("moved card no longer writable", e, d.Objects[0].Path, d.Objects[0].Source, g.Spaces[dest.ID].Materials[0].Path)
	}
}
