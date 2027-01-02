package canvas

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

type unsafePageRenderer struct{}

func (unsafePageRenderer) Render(_ context.Context, _, output string, _ int) error {
	data := []byte("{\"file\":\"../other.png\",\"width\":10,\"height\":10,\"count\":1}")
	return os.WriteFile(filepath.Join(output, "page.json"), data, 0600)
}

func TestImportContainment(t *testing.T) {
	base, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	file := filepath.Join(base, "reading.md")
	if err := os.WriteFile(file, []byte("external"), 0600); err != nil {
		t.Fatal(err)
	}
	plan, err := PlanDeskImport(t.Context(), []string{file}, nil)
	if err != nil || len(plan) != 1 || plan[0].Size != 8 {
		t.Fatalf("valid selection: %v %v", plan, err)
	}
	if err := os.Mkdir(filepath.Join(base, "sub"), 0700); err != nil {
		t.Fatal(err)
	}
	raw := base + "/sub/../reading.md"
	if _, err := PlanDeskImport(t.Context(), []string{raw}, nil); !errors.Is(err, ErrStudyInvalid) {
		t.Fatalf("traversal accepted: %v", err)
	}
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	s := Service{PDF: unsafePageRenderer{}}
	const board = "spaces/test/canvases/board"
	f, err := os.Open(file)
	if err != nil {
		t.Fatal(err)
	}
	defer f.Close()
	result, err := s.importStudyAssetAt(t.Context(), root, board, "reading.md", f, false, nil)
	if err != nil || len(result.Objects) != 1 || result.Objects[0].Text != "external" {
		t.Fatalf("valid import: %v %v", result, err)
	}
	result, err = s.importStudyAssetAt(t.Context(), root, board, "Week 1: notes...md", strings.NewReader("x"), false, nil)
	if err != nil || len(result.Objects) != 1 {
		t.Fatalf("an ordinary file name: %v %v", result, err)
	}
	for _, name := range []string{"../reading.md", "..\\reading.pdf", "unsafe-page.pdf"} {
		_, err := s.importStudyAssetAt(t.Context(), root, board, name, strings.NewReader("x"), true, nil)
		if !errors.Is(err, ErrStudyInvalid) {
			t.Errorf("import %q: %v", name, err)
		}
	}
}
