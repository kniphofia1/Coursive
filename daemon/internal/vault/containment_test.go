package vault

import (
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

func TestExternalSelections(t *testing.T) {
	base := t.TempDir()
	dir := filepath.Join(base, "outside library", "资料")
	root, err := CreateRoot(dir, 0755)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	for _, existing := range []string{base, dir} {
		again, err := CreateRoot(existing, 0700)
		if err != nil {
			t.Fatal(err)
		}
		again.Close()
	}
	if err := At(root).WriteFile("slides.pdf", []byte("pdf"), 0600); err != nil {
		t.Fatal(err)
	}
	b, err := ReadExternalFile(filepath.Join(dir, "slides.pdf"))
	if err != nil || string(b) != "pdf" {
		t.Fatalf("external bytes %q: %v", b, err)
	}
	for _, raw := range []string{"", ".", "..", "a/b", "a\\b", "a\x00b", "C:foo"} {
		if ValidSegment(raw) {
			t.Errorf("accepted segment %q", raw)
		}
	}
	for _, rel := range []string{"../slides.pdf", "..\\slides.pdf", "x/../slides.pdf", "a\x00b"} {
		if ValidRelative(rel) {
			t.Errorf("accepted relative path %q", rel)
		}
		raw := dir + "/" + rel
		if f, err := OpenExternalFile(raw); err == nil {
			f.Close()
			t.Errorf("opened %q", raw)
		}
		if d, err := CreateRoot(raw, 0700); err == nil {
			d.Close()
			t.Errorf("created %q", raw)
		}
	}
	for _, name := range []string{"notes...pdf", "a..b", "..hidden"} {
		if !ValidSegment(name) || !ValidRelative("week/"+name) {
			t.Errorf("refused the ordinary name %q", name)
		}
	}
	if _, err := ExternalPath(""); err == nil {
		t.Error("empty selection resolved to current directory")
	}
}

// A home or a course disk is often reached through a link. The selection may
// be; what the library or a package names below it may not.
func TestContainmentStartsAtTheSelection(t *testing.T) {
	base, outside := t.TempDir(), t.TempDir()
	victim := filepath.Join(outside, "notes")
	if err := os.WriteFile(victim, []byte("keep"), 0600); err != nil {
		t.Fatal(err)
	}
	sub := filepath.Join(base, "sub")
	if err := os.Symlink(outside, sub); err != nil {
		t.Skip(err)
	}
	if b, err := ReadExternalFile(filepath.Join(sub, "notes")); err != nil || string(b) != "keep" {
		t.Fatalf("a file behind a linked folder: %q %v", b, err)
	}
	library, err := CreateRoot(filepath.Join(sub, "library"), 0700)
	if err != nil {
		t.Fatal(err)
	}
	defer library.Close()
	real, err := filepath.EvalSymlinks(filepath.Join(outside, "library"))
	if err != nil {
		t.Fatal(err)
	}
	if got, err := RootPath(library); err != nil || got != real {
		t.Fatalf("real location %q %v, want %q", got, err, real)
	}
	root, err := OpenExternalRoot(base)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	if _, err := OpenFile(root, "sub/notes"); err == nil {
		t.Fatal("read through a link below the root")
	}
	if _, err := OpenSelected(root, "sub/notes"); err == nil {
		t.Fatal("a chosen folder led outside itself")
	}
	if err := Publish(root, "sub/notes", []byte("changed")); err == nil {
		t.Fatal("published through symlink")
	}
	if err := At(root).Remove("sub/notes"); err == nil {
		t.Fatal("removed through symlink")
	}
	b, err := os.ReadFile(victim)
	if err != nil || string(b) != "keep" {
		t.Fatalf("outside file changed: %q %v", b, err)
	}
}

// Android refuses to open the folders above the app's own.
func TestExternalRootNeedsNoAccessToItsAncestors(t *testing.T) {
	if runtime.GOOS == "windows" || os.Geteuid() == 0 {
		t.Skip("needs Unix permissions")
	}
	closed := filepath.Join(t.TempDir(), "data")
	dir := filepath.Join(closed, "app")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Chmod(closed, 0100); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { os.Chmod(closed, 0700) })
	if err := PublishExternal(filepath.Join(dir, "state.json"), []byte("{}")); err != nil {
		t.Fatal(err)
	}
	root, err := OpenExternalRoot(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	if _, err := RootPath(root); err != nil {
		t.Fatal(err)
	}
}
