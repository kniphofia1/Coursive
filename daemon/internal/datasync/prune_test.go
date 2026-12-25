package datasync

import (
	"os"
	"path/filepath"
	"testing"
)

func TestPruneStopsAtRootAndSibling(t *testing.T) {
	base := t.TempDir()
	dir := filepath.Join(base, "spaces", "s", "canvases", "a")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	sibling := filepath.Join(base, "spaces", "s", "space.json")
	file := filepath.Join(dir, "canvas.json")
	for _, p := range []string{sibling, file} {
		if err := os.WriteFile(p, nil, 0600); err != nil {
			t.Fatal(err)
		}
	}
	if err := removeWorkingFile(file, base); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Dir(dir)); !os.IsNotExist(err) {
		t.Fatal(err)
	}
	if err := removeWorkingFile(sibling, dir); err == nil {
		t.Fatal("escaped")
	}
	if err := removeWorkingFile(sibling, base); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Join(base, "spaces")); err != nil {
		t.Fatal(err)
	}
}
