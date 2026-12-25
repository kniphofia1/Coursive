package export

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestObsidianPlaces(t *testing.T) {
	n := markdownNames{courses: map[string]string{"c": "物化"}, lectures: map[string]string{"l": "2026-10-16第3-4节"}, roots: map[string]string{"spaces/key/canvases/board": "物化/笔记/2026-10-16第3-4节"}}
	for _, c := range []struct{ got, want string }{
		{n.note(store.Note{CourseID: "c", LectureID: "l"}), "物化/笔记/2026-10-16第3-4节"},
		{n.note(store.Note{CourseID: "c"}), "物化/笔记/课程笔记"},
		{n.note(store.Note{}), "未归类笔记"},
		{n.place("spaces/key/canvases/board/slides/0001.jpg"), "物化/笔记/2026-10-16第3-4节/附件/slides/0001.jpg"},
		{n.place("spaces/key/canvases/board/courseware/讲义.pdf.parsed/images/a.jpg"), "物化/笔记/2026-10-16第3-4节/附件/courseware/讲义.pdf.parsed/images/a.jpg"},
	} {
		if c.got != c.want {
			t.Errorf("got %q, want %q", c.got, c.want)
		}
	}
}

// A folder replaced by a symbolic link after the checks (a sync tool, another
// process) still cannot take writes or deletions out of the export folder:
// they go through the os.Root handle, not through re-resolved paths.
func TestObsidianWritesStayInsideAfterSwap(t *testing.T) {
	vault, elsewhere := canonicalExportVault(t), t.TempDir()
	out := filepath.Join(vault, ObsidianFolder)
	victim := filepath.Join(elsewhere, "keep.md")
	if err := os.WriteFile(victim, []byte("outside"), 0o644); err != nil {
		t.Fatal(err)
	}
	dir, err := openExportRoot(vault, out)
	if err != nil {
		t.Fatal(err)
	}
	defer dir.Close()
	// The swap: what was checked as a folder is now a link out of the export.
	if err := os.Symlink(elsewhere, filepath.Join(out, "笔记")); err != nil {
		t.Fatal(err)
	}
	if err := writeAtomic(dir, filepath.Join("笔记", "keep.md"), strings.NewReader("x")); err == nil {
		t.Error("write followed a swapped-in symlink")
	}
	if err := writeAtomic(dir, filepath.Join("笔记", "new.md"), strings.NewReader("x")); err == nil {
		t.Error("create followed a swapped-in symlink")
	}
	if err := dir.Remove(filepath.Join("笔记", "keep.md")); err == nil {
		t.Error("remove followed a swapped-in symlink")
	}
	if got, err := os.ReadFile(victim); err != nil || string(got) != "outside" {
		t.Fatalf("file outside the export changed: %q", got)
	}
	if ents, _ := os.ReadDir(elsewhere); len(ents) != 1 {
		t.Fatalf("files created outside the export: %v", ents)
	}
}

// The export folder itself replaced by a link between the check and the
// export is refused.
func TestOpenExportRootRefusesSwappedFolder(t *testing.T) {
	base := canonicalExportVault(t)
	real := filepath.Join(base, "real")
	if err := os.Mkdir(real, 0o755); err != nil {
		t.Fatal(err)
	}
	link := filepath.Join(base, "Coursive")
	if err := os.Symlink(real, link); err != nil {
		t.Fatal(err)
	}
	if dir, err := openExportRoot(base, link); err == nil {
		dir.Close()
		t.Fatal("opened an export folder that is a symbolic link")
	}
}

// A parent of a not-yet-existing export folder swapped for a link out of the
// vault after the check: creating the folder must not follow it.
func TestOpenExportRootCreatesInsideVault(t *testing.T) {
	vault, elsewhere := t.TempDir(), t.TempDir()
	lib := &Service{Courses: &courses.Service{Boards: &canvas.Service{Root: t.TempDir()}}}
	root, err := lib.ObsidianRoot(vault, "课程/Coursive")
	if err != nil {
		t.Fatal(err)
	}
	// The swap, after ObsidianRoot and before the export creates the folder.
	if err := os.Symlink(elsewhere, filepath.Join(vault, "课程")); err != nil {
		t.Fatal(err)
	}
	if dir, err := openExportRoot(vault, root); err == nil {
		dir.Close()
		t.Fatal("created the export folder through a swapped-in symlink")
	}
	if ents, _ := os.ReadDir(elsewhere); len(ents) != 0 {
		t.Fatalf("folder created outside the vault: %v", ents)
	}
}

// Audit of #18: with the library inside the vault, a component swapped for a
// link to the library (still inside the vault) must not get a folder
// created in the library.
func TestOpenExportRootNoCreateInLibraryInsideVault(t *testing.T) {
	vault := canonicalExportVault(t)
	library := filepath.Join(vault, "library")
	if err := os.Mkdir(library, 0o755); err != nil {
		t.Fatal(err)
	}
	root := filepath.Join(vault, "export", "new") // as checked, before the swap
	if err := os.Symlink("library", filepath.Join(vault, "export")); err != nil {
		t.Fatal(err)
	}
	if dir, err := openExportRoot(vault, root); err == nil {
		dir.Close()
		t.Fatal("opened an export folder through a link into the library")
	}
	if ents, _ := os.ReadDir(library); len(ents) != 0 {
		t.Fatalf("created in the library: %v", ents)
	}
}

// Match ObsidianRoot's canonical path contract even when macOS /var is a link.
// Otherwise rejection fixtures can pass before reaching the swapped component.
func canonicalExportVault(t *testing.T) string {
	t.Helper()
	dir, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	return dir
}

// A file in the library that is a symbolic link to something outside it is
// not copied into the vault.
