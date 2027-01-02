package datasync

import (
	"bytes"
	"context"
	"errors"
	"os"
	"path/filepath"
	"testing"
	"testing/synctest"
	"time"
)

func TestSuccessiveRestoresKeepEachLocalRevision(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		source, target := newDevice(t), newDevice(t)
		const note = "library/" + testContent + "notes/shared.md"
		source.write(t, note, "archived", time.Hour)
		var archive bytes.Buffer
		ctx := context.Background()
		if err := source.Export(ctx, &archive, false); err != nil {
			t.Fatal(err)
		}
		copies := make(map[string]string)
		for _, edit := range []string{"first local edit", "second local edit"} {
			target.write(t, note, edit, 0)
			preview, err := target.Receive(ctx, bytes.NewReader(archive.Bytes()))
			if err != nil {
				t.Fatal(err)
			}
			result, err := target.Restore(ctx, preview.ID, "overwrite")
			if err != nil || result.Written != 1 || result.Conflict == "" {
				t.Fatalf("restore = %+v, %v", result, err)
			}
			copies[edit] = filepath.Join(result.Conflict, testContent+"notes", "shared.md")
		}
		for edit, path := range copies {
			if got, err := os.ReadFile(path); err != nil || string(got) != edit {
				t.Errorf("recovery copy for %q = %q, %v", edit, got, err)
			}
		}
	})
}

func TestCopyAsideReportsMissingSource(t *testing.T) {
	dir := t.TempDir()
	if err := copyAside(dir, filepath.Join(dir, "missing"), filepath.Join(dir, "kept")); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("copy of missing source returned %v", err)
	}
}
