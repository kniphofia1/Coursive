package library

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
)

func TestManifestFilesMarksOnlyExtraRegularFiles(t *testing.T) {
	dir := t.TempDir()
	root, err := os.OpenRoot(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	for i := range 1024 {
		if err := os.WriteFile(filepath.Join(dir, fmt.Sprintf("%04d.md", i)), nil, 0600); err != nil {
			t.Fatal(err)
		}
	}
	if err := os.Mkdir(filepath.Join(dir, "zzz"), 0700); err != nil {
		t.Fatal(err)
	}
	for _, wantMore := range []bool{false, true} {
		if wantMore {
			if err := os.WriteFile(filepath.Join(dir, "zzz", "extra.md"), nil, 0600); err != nil {
				t.Fatal(err)
			}
		}
		files, more, err := canvas.ManifestFiles(t.Context(), root)
		if err != nil || len(files) != 1024 || more != wantMore {
			t.Fatalf("count=%d more=%t err=%v", len(files), more, err)
		}
	}
}
