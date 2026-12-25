package courses

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
)

func TestLibraryGuidePreservesLocalEdits(t *testing.T) {
	l := &Service{Boards: &canvas.Service{Root: t.TempDir()}}
	l.writeReadme()
	p := filepath.Join(l.Root, "README.md")
	if data, err := os.ReadFile(p); err != nil || string(data) != readme {
		t.Fatal("missing generated guide", err)
	}
	if err := os.WriteFile(p, []byte("personal notes"), 0600); err != nil {
		t.Fatal(err)
	}
	l.writeReadme()
	if data, err := os.ReadFile(p); err != nil || string(data) != "personal notes" {
		t.Fatal("overwrote a local document", err)
	}
}
