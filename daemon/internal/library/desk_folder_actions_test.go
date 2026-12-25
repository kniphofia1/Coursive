package library

import (
	"context"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"

	boardpkg "github.com/walkerkiller/coursive/daemon/internal/canvas"
)

func deskFile(t *testing.T, dir, name, body string) string {
	t.Helper()
	dir, e := filepath.EvalSymlinks(dir)
	if e != nil {
		t.Fatal(e)
	}
	p := filepath.Join(dir, name)
	if e = os.WriteFile(p, []byte(body), 0600); e != nil {
		t.Fatal(e)
	}
	return p
}

func TestDeskImportsRecheckIdentityAndStreamLimits(t *testing.T) {
	ctx := t.Context()
	dir := t.TempDir()
	src := deskFile(t, dir, "a.md", "source")
	private := t.TempDir()
	key := deskFile(t, private, "secret.md", "private")
	alias := filepath.Join(filepath.Dir(src), "alias.md")
	if e := os.Symlink(src, alias); e == nil {
		if _, e = boardpkg.PlanDeskImport(ctx, []string{alias}, nil); e == nil {
			t.Fatal("symlink accepted")
		}
	}
	for _, p := range []string{dir, key, "/private/etc/settings.md", "/etc/config.md"} {
		if _, e := boardpkg.PlanDeskImport(ctx, []string{p}, []string{filepath.Dir(key)}); e == nil {
			t.Fatal("restricted input accepted")
		}
	}
	home, e := os.UserHomeDir()
	if e != nil {
		t.Fatal(e)
	}
	for _, p := range []string{".ssh", ".aws", ".kube", ".gnupg", ".local/share/coursive", "Library/Keychains", "AppData/Roaming/Microsoft/Credentials"} {
		if boardpkg.AllowedDeskSource(filepath.Join(home, p, "private.md"), nil) {
			t.Fatal(p)
		}
	}
	if _, e := boardpkg.BoundedDeskCopy(ctx, io.Discard, strings.NewReader("overshoot"), 4); e == nil {
		t.Fatal("streamed extra bytes")
	}
	if _, e := boardpkg.PlanDeskImport(ctx, make([]string, 33), nil); !errors.Is(e, boardpkg.ErrStudyLimit) {
		t.Fatal(e)
	}
	var big []string
	for _, name := range []string{"a.bin.md", "b.bin.md", "c.bin.md"} {
		p := deskFile(t, dir, name, "")
		if e := os.Truncate(p, boardpkg.DeskFileLimit); e != nil {
			t.Fatal(e)
		}
		big = append(big, p)
	}
	if _, e := boardpkg.PlanDeskImport(ctx, big, nil); !errors.Is(e, boardpkg.ErrStudyLimit) {
		t.Fatal("batch size", e)
	}
	if e := os.Truncate(big[0], boardpkg.DeskFileLimit+1); e != nil {
		t.Fatal(e)
	}
	if _, e := boardpkg.PlanDeskImport(ctx, big[:1], nil); !errors.Is(e, boardpkg.ErrStudyLimit) {
		t.Fatal("file size", e)
	}
	l, _ := newTestLibrary(t)
	c, e := l.CreateCanvas(ctx, "imports", nil)
	if e != nil {
		t.Fatal(e)
	}
	plan, e := boardpkg.PlanDeskImport(ctx, []string{src}, nil)
	if e != nil {
		t.Fatal(e)
	}
	if e = os.Rename(src, src+".old"); e != nil {
		t.Fatal(e)
	}
	deskFile(t, dir, "a.md", "source")
	if _, e = l.ApplyDeskFolder(ctx, c.ID, "0123456789abcdef", "", plan, nil, nil); !errors.Is(e, boardpkg.ErrStudyConflict) {
		t.Fatal("replaced source", e)
	}
	list, e := l.BrowseDeskFolder(ctx, c.ID, "", "")
	if e != nil || len(list.Items) != 0 {
		t.Fatal(list, e)
	}
}

func TestDeskFolderRetryAndReversibleReceipts(t *testing.T) {
	ctx := context.Background()
	l, _ := newTestLibrary(t)
	c, e := l.CreateCanvas(ctx, "desk", nil)
	if e != nil {
		t.Fatal(e)
	}
	dir := t.TempDir()
	first := deskFile(t, dir, "notes.md", "source")
	second := deskFile(t, dir, "copy.md", "source")
	plan, e := boardpkg.PlanDeskImport(ctx, []string{first, second}, nil)
	if e != nil {
		t.Fatal(e)
	}
	id := "0123456789abcdef"
	var wg sync.WaitGroup
	for range 4 {
		wg.Go(func() {
			r, e := l.ApplyDeskFolder(ctx, c.ID, id, "", plan, nil, nil)
			if e != nil || !r.Complete || len(r.Changes) != 2 || r.Changes[1].State != "duplicate" {
				t.Errorf("receipt %+v %v", r, e)
			}
		})
	}
	wg.Wait()
	if t.Failed() {
		return
	}
	org := "abcdef0123456789"
	ops := []boardpkg.DeskFolderOp{{Op: "mkdir", Path: "unit"}, {Op: "move", Path: "notes.md", To: "unit/notes.md"}, {Op: "rename", Path: "unit/notes.md", To: "unit/lesson.md"}}
	if _, e = l.ApplyDeskFolder(ctx, c.ID, org, "", nil, ops, nil); e != nil {
		t.Fatal(e)
	}
	reopened := reopenNative(t, l)
	r, e := reopened.UndoDeskFolder(ctx, org)
	if e != nil || r.Changes[0].State != "undone" {
		t.Fatalf("undo org %+v %v", r, e)
	}
	r, e = reopened.UndoDeskFolder(ctx, id)
	if e != nil || r.Changes[0].State != "undone" {
		t.Fatalf("undo import %+v %v", r, e)
	}
	unchanged, e := os.ReadFile(first)
	if e != nil || string(unchanged) != "source" {
		t.Fatal("source modified")
	}
	listing, e := l.BrowseDeskFolder(ctx, c.ID, "", "")
	if e != nil || len(listing.Items) != 0 {
		t.Fatal(listing, e)
	}
	recovered, e := os.ReadFile(filepath.Join(l.Root, filepath.FromSlash(listing.LibraryDir), ".desk-recovery", id, "undone-0"))
	if e != nil || string(recovered) != "source" {
		t.Fatal("recovery", e)
	}
	r, e = l.ApplyDeskFolder(ctx, c.ID, "fedcba9876543210", "", plan, nil, nil)
	if e != nil {
		t.Fatal(e)
	}
	f, e := l.OpenFolderMaterial(ctx, c.ID, "notes.md")
	if e != nil {
		t.Fatal(e)
	}
	name := f.Name()
	f.Close()
	if e = os.WriteFile(name, []byte("learner edit"), 0600); e != nil {
		t.Fatal(e)
	}
	r, e = l.UndoDeskFolder(ctx, r.ID)
	if e != nil || r.Changes[0].State != "retained" {
		t.Fatal(r, e)
	}
	if _, e = l.ApplyDeskFolder(ctx, c.ID, "fedcba9876543211", "", plan, nil, nil); !errors.Is(e, boardpkg.ErrStudyConflict) {
		t.Fatal("collision", e)
	}
	b, _ := os.ReadFile(name)
	if string(b) != "learner edit" {
		t.Fatal("overwrote learner file")
	}
}

func TestImportCreatesOwnedDirectoriesAndUndoesOnlyUnchangedContents(t *testing.T) {
	ctx := t.Context()
	l, _ := newTestLibrary(t)
	canvas, e := l.CreateCanvas(ctx, "Folder", nil)
	if e != nil {
		t.Fatal(e)
	}
	src := deskFile(t, t.TempDir(), "lecture.md", "original")
	plan, e := boardpkg.PlanDeskImport(ctx, []string{src}, nil)
	if e != nil {
		t.Fatal(e)
	}
	id := "0123456789abcdef"
	folder := "NLP全量资料/第一周"
	r, e := l.ApplyDeskFolder(ctx, canvas.ID, id, folder, plan, nil, nil)
	if e != nil || len(r.Changes) != 3 || r.Changes[2].To != folder+"/lecture.md" {
		t.Fatal(r, e)
	}
	top, _, e := l.OpenCanvasFolderRoot(ctx, canvas.ID, false)
	if e != nil {
		t.Fatal(e)
	}
	defer top.Close()
	for _, path := range []string{"NLP全量资料", folder} {
		if _, e := top.Stat(path + "/" + boardpkg.MaterialDirectoryMarker); e != nil {
			t.Fatal(e)
		}
	}
	again, e := l.ApplyDeskFolder(ctx, canvas.ID, id, folder, plan, nil, nil)
	if e != nil || len(again.Changes) != 3 {
		t.Fatal(again, e)
	}
	items, e := l.DeskFolderHistory(ctx, canvas.ID)
	if e != nil || len(items) != 1 || items[0].ID != id {
		t.Fatal(items, e)
	}
	if r, e = l.UndoDeskFolder(ctx, id); e != nil || r.Changes[0].State != "undone" {
		t.Fatal(r, e)
	}
	if _, e = top.Stat("NLP全量资料"); !errors.Is(e, os.ErrNotExist) {
		t.Fatal(e)
	}
	if content, e := os.ReadFile(src); e != nil || string(content) != "original" {
		t.Fatal(e)
	}
	if _, e = l.ApplyDeskFolder(ctx, canvas.ID, "abcdef0123456789", "../escape", plan, nil, nil); e == nil {
		t.Fatal("accepted parent")
	}
	outside := t.TempDir()
	if e := os.Symlink(outside, filepath.Join(top.Name(), "alias")); e == nil {
		if _, e = l.ApplyDeskFolder(ctx, canvas.ID, "abcdef0123456789", "alias/child", plan, nil, nil); e == nil {
			t.Fatal("accepted symlink")
		}
		if v, e := os.ReadDir(outside); e != nil || len(v) > 0 {
			t.Fatal(v, e)
		}
	}
	id = "feedface01234567"
	if _, e = l.ApplyDeskFolder(ctx, canvas.ID, id, folder, plan, nil, nil); e != nil {
		t.Fatal(e)
	}
	if e = top.WriteFile(folder+"/learner.md", []byte("edit"), 0600); e != nil {
		t.Fatal(e)
	}
	r, e = l.UndoDeskFolder(ctx, id)
	if e != nil || r.Changes[1].State != "retained" || r.Changes[0].State != "retained" {
		t.Fatal(r, e)
	}
}

func TestImportDirectoryPrefixDoesNotSkipExplicitOperations(t *testing.T) {
	l, _ := newTestLibrary(t)
	ctx := t.Context()
	canvas, e := l.CreateCanvas(ctx, "Course", nil)
	if e != nil {
		t.Fatal(e)
	}
	src := deskFile(t, t.TempDir(), "file.md", "contents")
	sources, e := boardpkg.PlanDeskImport(ctx, []string{src}, nil)
	if e != nil {
		t.Fatal(e)
	}
	ops := []boardpkg.DeskFolderOp{{Op: "mkdir", Path: "sorted"}, {Op: "move", Path: "new/notes/file.md", To: "sorted/file.md"}}
	receipt, e := l.ApplyDeskFolder(ctx, canvas.ID, "request1234567890", "new/notes", sources, ops, nil)
	if e != nil || !receipt.Complete || len(receipt.Changes) != 5 {
		t.Fatal(receipt, e)
	}
	f, e := l.OpenFolderMaterial(ctx, canvas.ID, "sorted/file.md")
	if e != nil {
		t.Fatal(e)
	}
	f.Close()
}
