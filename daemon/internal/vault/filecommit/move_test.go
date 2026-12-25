package filecommit

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
)

func TestMoveNewDoesNotReplaceAnOccupiedPath(t *testing.T) {
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	if err := root.Mkdir("source", 0700); err != nil {
		t.Fatal(err)
	}
	const from, to = "source/课件.pdf", "讲义.pdf"
	for name, data := range map[string]string{from: "uploaded", to: "existing"} {
		if err := root.WriteFile(name, []byte(data), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if err := MoveNew(root, from, to); !errors.Is(err, os.ErrExist) {
		t.Fatalf("move to occupied path = %v", err)
	}
	for name, want := range map[string]string{from: "uploaded", to: "existing"} {
		if data, err := root.ReadFile(name); err != nil || string(data) != want {
			t.Fatalf("%s = %q, %v", name, data, err)
		}
	}
	if err := root.Remove(to); err != nil {
		t.Fatal(err)
	}
	if err := MoveNew(root, from, to); err != nil {
		t.Fatal(err)
	}
	if data, err := root.ReadFile(to); err != nil || string(data) != "uploaded" {
		t.Fatalf("moved bytes = %q, %v", data, err)
	}
	if _, err := root.Lstat(from); !os.IsNotExist(err) {
		t.Fatalf("source remained after successful move: %v", err)
	}
}

func TestMoveNewCompetingPublishersPreserveLoser(t *testing.T) {
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	start := make(chan struct{})
	type result struct {
		name string
		err  error
	}
	results := make(chan result, 2)
	for _, name := range []string{"first", "second"} {
		if err := root.WriteFile(name, []byte(name), 0600); err != nil {
			t.Fatal(err)
		}
		go func() {
			<-start
			results <- result{name, MoveNew(root, name, "winner")}
		}()
	}
	close(start)
	successes := 0
	for range 2 {
		r := <-results
		if r.err == nil {
			successes++
			if data, err := root.ReadFile("winner"); err != nil || string(data) != r.name {
				t.Errorf("winner = %q, %v, want %q", data, err, r.name)
			}
			continue
		}
		if !errors.Is(r.err, os.ErrExist) {
			t.Errorf("move %s: %v", r.name, r.err)
		}
		if data, err := root.ReadFile(r.name); err != nil || string(data) != r.name {
			t.Errorf("losing input = %q, %v", data, err)
		}
	}
	if successes != 1 {
		t.Fatalf("published %d times", successes)
	}
}

func TestMoveNewCannotFollowParentOutsideRoot(t *testing.T) {
	outside := t.TempDir()
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	if err := root.WriteFile("source", []byte("original"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := MoveNew(root, "source", filepath.Join(outside, "target")); err == nil {
		t.Fatal("accepted an absolute destination")
	}
	if err := MoveNew(root, "source", ".."); err == nil {
		t.Fatal("accepted a parent as a leaf destination")
	}
	if err := root.Symlink(outside, "outside"); err != nil {
		t.Skipf("system could not create the symlink fixture: %v", err)
	}
	if err := MoveNew(root, "source", "outside/target"); err == nil {
		t.Fatal("moved through a parent outside root")
	}
	if _, err := os.Stat(filepath.Join(outside, "target")); !os.IsNotExist(err) {
		t.Fatalf("outside destination was changed: %v", err)
	}
	if data, err := root.ReadFile("source"); err != nil || string(data) != "original" {
		t.Fatalf("source = %q, %v", data, err)
	}
}

func TestMoveNewBetweenRetainsBothRoots(t *testing.T) {
	from, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer from.Close()
	to, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer to.Close()
	if err := from.WriteFile("source", []byte("weights"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := to.WriteFile("other", []byte("keep"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := MoveNewBetween(from, "source", to, "../escape"); !errors.Is(err, os.ErrInvalid) {
		t.Fatalf("outside root: %v", err)
	}
	if err := MoveNewBetween(from, "source", to, "other"); !errors.Is(err, os.ErrExist) {
		t.Fatalf("collision: %v", err)
	}
	if b, e := to.ReadFile("other"); e != nil || string(b) != "keep" {
		t.Fatal("replaced existing data", e)
	}
	if err := MoveNewBetween(from, "source", to, "moved"); err != nil {
		t.Fatal(err)
	}
	if b, e := to.ReadFile("moved"); e != nil || string(b) != "weights" {
		t.Fatal("incorrect bytes", e)
	}
	if _, e := from.Lstat("source"); !os.IsNotExist(e) {
		t.Fatal("source still present", e)
	}
}
