package v4

import (
	"crypto/sha256"
	"io/fs"
	"os"
	"path/filepath"
	"reflect"
	"strings"
	"testing"
)

func TestIdenticalTrees(t *testing.T) {
	snapshot := func() map[string][32]byte {
		root := os.DirFS(Build(t))
		files := map[string][32]byte{}
		heads := 0
		err := fs.WalkDir(root, ".", func(p string, d fs.DirEntry, err error) error {
			if err != nil || d.IsDir() {
				return err
			}
			if strings.Contains(p, "/changes/") {
				heads++
			}
			b, err := fs.ReadFile(root, p)
			files[p] = sha256.Sum256(b)
			return err
		})
		if err != nil || heads != 2 || len(files) < 30 {
			t.Fatalf("incomplete tree: %d files, %d revisions, %v", len(files), heads, err)
		}
		if files[filepath.ToSlash(Lecture+"/video.mp4")] != files["courses/c/materials/录像/Lecture.mp4"] {
			t.Fatal("missing published duplicate")
		}
		return files
	}
	if !reflect.DeepEqual(snapshot(), snapshot()) {
		t.Fatal("different fixture roots changed history")
	}
}
