package library

import (
	"context"
	"crypto/sha256"
	"errors"
	"fmt"
	"os"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
)

func TestMaterialPassagesReadBoundedTextAndOnlyPreparedPDF(t *testing.T) {
	lib, _ := reviewFixture(t)
	ctx := context.Background()
	n, err := lib.CreateCanvas(ctx, "阅读", nil)
	if err != nil {
		t.Fatal(err)
	}
	for name, text := range map[string]string{"note.md": "甲😀后续", "paper.pdf": "PDF fixture"} {
		if _, err := lib.UploadFolderMaterial(ctx, n.ID, name, strings.NewReader(text)); err != nil {
			t.Fatal(err)
		}
	}
	a, err := lib.MaterialPassage(ctx, n.ID, "note.md", 1, 2, nil)
	if err != nil || a.Text != "😀" || a.NextOffset != 3 {
		t.Fatal(a, err)
	}
	if _, err = lib.MaterialPassage(ctx, n.ID, "note.md", 2, 2, nil); !errors.Is(err, canvas.ErrStudyInvalid) {
		t.Fatal(err)
	}
	b, err := lib.MaterialPassage(ctx, n.ID, "note.md", 1, 2, nil)
	if err != nil || a.Fingerprint != b.Fingerprint {
		t.Fatal(b, err)
	}
	if _, err = lib.MaterialPassage(ctx, n.ID, "missing.pdf", 0, 8, nil); !errors.Is(err, os.ErrNotExist) {
		t.Fatal(err)
	}
	parser := new(fixtureParser)
	if _, err = lib.MaterialPassage(ctx, n.ID, "paper.pdf", 0, 8, parser); !errors.Is(err, canvas.ErrCoursewareUnparsed) || parser.count.Load() != 0 {
		t.Fatal(err)
	}
	if _, err = lib.PrepareFolderPDF(ctx, n.ID, "paper.pdf", parser); err != nil {
		t.Fatal(err)
	}
	b, err = lib.MaterialPassage(ctx, n.ID, "paper.pdf", 0, 8, parser)
	if err != nil || b.Text != "Prepared" || parser.count.Load() != 1 {
		t.Fatal(b, err)
	}
	before := b.Fingerprint
	if len(lib.Keys.Values) != 1 {
		t.Fatalf("expected one cached original, got %d", len(lib.Keys.Values))
	}
	name := lib.Abs(lib.Native.Snapshot().Spaces[n.SpaceID].Dir() + "/materials/paper.pdf")
	st, err := os.Stat(name)
	if err != nil {
		t.Fatal(err)
	}
	if err = os.WriteFile(name, []byte("New fixture"), 0600); err != nil {
		t.Fatal(err)
	}
	if err = os.Chtimes(name, st.ModTime(), st.ModTime()); err != nil {
		t.Fatal(err)
	}
	if _, err = lib.MaterialPassage(ctx, n.ID, "paper.pdf", 0, 8, parser); !errors.Is(err, canvas.ErrCoursewareUnparsed) {
		t.Fatalf("changed original reused its old parse: %v", err)
	}
	if _, err = lib.PrepareFolderPDF(ctx, n.ID, "paper.pdf", parser); err != nil {
		t.Fatal(err)
	}
	b, err = lib.MaterialPassage(ctx, n.ID, "paper.pdf", 0, 8, parser)
	if err != nil || b.Text != "Prepared" || b.Fingerprint == before {
		t.Fatal(b, err)
	}

}

func TestVerifyLongMaterialRangeReturnsCheckedPreview(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	c, err := l.CreateCanvas(ctx, "notes", nil)
	if err != nil {
		t.Fatal(err)
	}
	body := strings.Repeat("甲", 3000) + "😀tail"
	_, err = l.UploadFolderMaterial(ctx, c.ID, "long.md", strings.NewReader(body))
	if err != nil {
		t.Fatal(err)
	}
	hash := fmt.Sprintf("%x", sha256.Sum256([]byte("long.md\x000\x00"+body)))
	got, err := l.VerifyMaterialPassage(ctx, c.ID, "long.md", 0, 3006, nil, hash)
	if err != nil || len([]rune(got.Text)) != 3000 || got.End != 3006 {
		t.Fatal(got.End, err)
	}
	if _, err = l.VerifyMaterialPassage(ctx, c.ID, "long.md", 8000, 10, nil, hash); !errors.Is(err, canvas.ErrMaterialEvidenceStale) {
		t.Fatal(err)
	}
	if _, err = l.VerifyMaterialPassage(ctx, c.ID, "long.md", 0, 3005, nil, hash); !errors.Is(err, canvas.ErrMaterialEvidenceStale) {
		t.Fatal(err)
	}
}
