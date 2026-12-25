package server

import (
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

func TestMediaToolsReportsPartialInstallation(t *testing.T) {
	dir := t.TempDir()
	t.Setenv("PATH", dir)
	// Exercise an installation with no bundled helper even when this
	// suite itself runs alongside the signed renderer.
	exe := filepath.Join(dir, "daemon")
	for name, found := range mediaToolsAt(exe) {
		if found {
			t.Fatalf("empty PATH directory reports %s available", name)
		}
	}
	suffix := ""
	if runtime.GOOS == "windows" {
		suffix = ".exe"
		t.Setenv("PATHEXT", ".EXE")
	}
	for _, name := range []string{"ffmpeg", "pdfinfo", "pdftoppm"} {
		if err := os.WriteFile(filepath.Join(dir, name+suffix), []byte("test fixture"), 0755); err != nil {
			t.Fatal(err)
		}
	}
	tools := mediaToolsAt(exe)
	if !tools["ffmpeg"] || !tools["pdfinfo"] || !tools["pdftoppm"] || tools["ffprobe"] || tools["pdftotext"] {
		t.Fatalf("partial installation: %#v", tools)
	}
	if runtime.GOOS == "darwin" {
		if err := os.WriteFile(filepath.Join(dir, "coursive-study-pdf"), []byte("fixture"), 0755); err != nil {
			t.Fatal(err)
		}
		if !mediaToolsAt(exe)["study_pdf"] {
			t.Fatal("bundled renderer was not found")
		}
	}
}
