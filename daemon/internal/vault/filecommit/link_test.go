package filecommit

import (
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

func TestLinkNewUsesRetainedRootsAndDoesNotReplace(t *testing.T) {
	base := t.TempDir()
	sourcePath, destPath := filepath.Join(base, "source"), filepath.Join(base, "destination")
	for _, dir := range []string{sourcePath, destPath} {
		if err := os.Mkdir(dir, 0o700); err != nil {
			t.Fatal(err)
		}
	}
	source, err := os.OpenRoot(sourcePath)
	if err != nil {
		t.Fatal(err)
	}
	defer source.Close()
	dest, err := os.OpenRoot(destPath)
	if err != nil {
		t.Fatal(err)
	}
	defer dest.Close()
	if err := source.WriteFile("original", []byte("original bytes"), 0o600); err != nil {
		t.Fatal(err)
	}
	// The export retains a reader for its streaming fallback while linking.
	reader, err := source.Open("original")
	if err != nil {
		t.Fatal(err)
	}
	defer reader.Close()

	publishedPath := destPath
	if runtime.GOOS == "darwin" || runtime.GOOS == "linux" {
		// Keep the original directory handles while unrelated directories take
		// their former pathnames.
		for _, dir := range []string{sourcePath, destPath} {
			if err := os.Rename(dir, dir+"-held"); err != nil {
				t.Fatal(err)
			}
			if err := os.Mkdir(dir, 0o700); err != nil {
				t.Fatal(err)
			}
		}
		if err := os.WriteFile(filepath.Join(sourcePath, "original"), []byte("unrelated"), 0o600); err != nil {
			t.Fatal(err)
		}
		publishedPath = destPath + "-held"
	}
	if err := LinkNew(source, "original", dest, "linked"); errors.Is(err, errors.ErrUnsupported) {
		t.Skipf("hard links unavailable on the test volume: %v", err)
	} else if err != nil {
		t.Fatal(err)
	}
	if b, err := os.ReadFile(filepath.Join(publishedPath, "linked")); err != nil || string(b) != "original bytes" {
		t.Fatalf("unexpected link contents %q: %v", b, err)
	}
	if publishedPath != destPath {
		if _, err := os.Stat(filepath.Join(destPath, "linked")); !errors.Is(err, os.ErrNotExist) {
			t.Fatalf("link appeared in replacement directory: %v", err)
		}
	}
	original, err := reader.Stat()
	if err != nil {
		t.Fatal(err)
	}
	linked, err := dest.Stat("linked")
	if err != nil || !os.SameFile(original, linked) {
		t.Fatalf("destination is not a hard link to the original: %v", err)
	}
	if err := LinkNew(source, "original", dest, "linked"); !errors.Is(err, os.ErrExist) {
		t.Fatalf("existing link was not refused: %v", err)
	}
}
