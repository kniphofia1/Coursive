package vault

import (
	"errors"
	"os"
	"testing"
)

func TestCommitRequiresVerifiedPostimage(t *testing.T) {
	r, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	if err := Publish(r, "note.md", []byte("new")); err != nil {
		t.Fatal(err)
	}
	hash := "stale"
	j := Journal{Phase: Prepared, Entries: []Entry{{Path: "note.md", AfterHash: &hash}}}
	called := false
	save := func(Journal) error { called = true; return errors.New("interrupted") }
	if j.Advance(r, FilesCommitted, save) == nil || called || j.Phase != Prepared {
		t.Fatal("accepted stale image")
	}
	j.Entries = nil
	if j.Advance(r, FilesCommitted, save) == nil || !called || j.Phase != Prepared {
		t.Fatal("accepted failed publication")
	}
	if Publish(r, "../escape", nil) == nil {
		t.Fatal("accepted escaping path")
	}
	if err := r.Symlink(".", "alias"); err == nil {
		if Publish(r, "alias/note.md", nil) == nil {
			t.Fatal("followed directory alias")
		}
	}
}
