package library

import (
	"context"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestCourseDownloadUsesOneOriginal(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	lec, e := l.Store.Lecture(ctx, "one")
	if e != nil {
		t.Fatal(e)
	}
	space, _ := l.Native.Snapshot().Course(lec.CourseID)
	rel := lec.Dir + "/courseware/exam.pdf"
	if e = os.MkdirAll(filepath.Dir(l.Abs(rel)), 0700); e != nil {
		t.Fatal(e)
	}
	if e = os.WriteFile(l.Abs(rel), []byte("version1"), 0600); e != nil {
		t.Fatal(e)
	}
	if e = l.PublishDownloadedMaterial(ctx, lec.ID, rel, false); e != nil {
		t.Fatal(e)
	}
	if e = l.PublishDownloadedMaterial(ctx, lec.ID, rel, false); e != nil {
		t.Fatal(e)
	}
	l = reopenNative(t, l)
	g := l.Native.Snapshot()
	original, e := g.ResolveMaterial(lectureBoard(t, l, lec.ID), strings.TrimPrefix(rel, space.Dir()+"/"))
	if e != nil || len(g.Materials) != 1 || original.Size != 8 {
		t.Fatal(original, e)
	}
	file, e := l.OpenFolderMaterial(ctx, space.ID, strings.TrimPrefix(original.Path, "materials/"))
	if e != nil {
		t.Fatal(e)
	}
	defer file.Close()
	info, e := file.Stat()
	if e != nil {
		t.Fatal(e)
	}
	saved, e := os.Stat(l.Abs(rel))
	if e != nil || !os.SameFile(info, saved) {
		t.Fatal("duplicate publication", e)
	}
	if e = l.PublishPlatformMaterial(ctx, lec.CourseID, "spaces/peer/materials/exam.pdf"); e == nil {
		t.Fatal("published another space's file")
	}
}

func TestEmptyNotebookCleanupPreservesFolderOriginal(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := context.Background()
	nb, err := l.CreateCanvas(ctx, "", nil)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = l.UploadFolderMaterial(ctx, nb.ID, "receipt", strings.NewReader("original")); err != nil {
		t.Fatal(err)
	}
	if err = l.DeleteCanvas(ctx, nb.ID, true); err != nil {
		t.Fatal(err)
	}
	f, err := l.OpenFolderMaterial(ctx, nb.SpaceID, "receipt")
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	if b, err := io.ReadAll(f); err != nil || string(b) != "original" {
		t.Fatalf("original: %q, %v", b, err)
	}
}
