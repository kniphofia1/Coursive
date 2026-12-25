package library

import (
	"errors"
	"os"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/courses"
)

func TestReindexRepairsIndividualConflictsForOneBatch(t *testing.T) {
	l, _ := openLib(t)
	ctx := t.Context()
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	const dir = "courses/c/courseware/"
	if err := root.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	batch := canvas.NewID()
	conflicts := make(map[string]string)
	for _, tag := range []string{"first", "second"} {
		original, moved := dir+tag+".pdf", dir+tag+"-moved.pdf"
		if err := root.WriteFile(original, []byte(tag), 0600); err != nil {
			t.Fatal(err)
		}
		mirror := l.BeginMirror()
		mirror.J.BatchID = batch
		if err := mirror.Move(root, original, moved); err != nil {
			t.Fatal(err)
		}
		if err := root.WriteFile(original, []byte("peer edit"), 0600); err != nil {
			t.Fatal(err)
		}
		if err := l.RecoverMirrors(ctx); err != nil {
			t.Fatal(err)
		}
		name := courses.JournalDir + "/" + batch + "." + mirror.Token() + ".conflict"
		if _, err := root.Stat(name); err != nil {
			t.Fatal(err)
		}
		conflicts[tag] = name
	}
	if got := journals(t, l); got != 2 {
		t.Fatalf("retained journals = %d", got)
	}
	if err := root.Rename(dir+"first.pdf", dir+"first-peer.pdf"); err != nil {
		t.Fatal(err)
	}
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	if _, err := root.Stat(conflicts["first"]); err != nil {
		t.Fatal("background reindex settled a retained journal", err)
	}
	var pending *courses.MirrorRepairPending
	if _, err := l.RepairAndReindex(ctx); !errors.As(err, &pending) ||
		!strings.Contains(pending.Error(), "second-moved.pdf") || strings.Contains(pending.Error(), "first.pdf") {
		t.Fatalf("repair result: %v", err)
	}
	if _, err := l.CourseFileBatchState(ctx, batch); !errors.Is(err, canvas.ErrStudyConflict) {
		t.Fatalf("batch allowed during retained conflict: %v", err)
	}
	if err := root.Rename(conflicts["second"], courses.JournalDir+"/"+batch+".conflict"); err != nil {
		t.Fatal(err)
	}
	if err := root.Rename(dir+"second.pdf", dir+"second-peer.pdf"); err != nil {
		t.Fatal(err)
	}
	if _, err := l.RepairAndReindex(ctx); err != nil {
		t.Fatal(err)
	}
	if got := journals(t, l); got != 0 {
		t.Fatalf("retained journals after repair = %d", got)
	}
	if state, err := l.CourseFileBatchState(ctx, batch); err != nil || state != "missing" {
		t.Fatalf("repaired batch state: %q, %v", state, err)
	}
	for _, tag := range []string{"first", "second"} {
		for name, want := range map[string]string{tag + ".pdf": tag, tag + "-peer.pdf": "peer edit"} {
			if data, err := root.ReadFile(dir + name); err != nil || string(data) != want {
				t.Fatalf("%s: %q, %v", name, data, err)
			}
		}
	}
}

func TestReindexRepairsChangedMirrorAfterFileIsMovedAside(t *testing.T) {
	l, _ := openLib(t)
	ctx := t.Context()
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	const name = "spaces/.outline.md"
	const alreadyRestored = "spaces/.inventory.md"
	for _, rel := range []string{name, alreadyRestored} {
		if err := root.WriteFile(rel, []byte("before"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	mirror := l.BeginMirror()
	for _, rel := range []string{name, alreadyRestored} {
		if err := mirror.ReplaceRooted(root, rel, []byte("before"), []byte("uncommitted")); err != nil {
			t.Fatal(err)
		}
	}
	if err := root.WriteFile(name, []byte("peer edit"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := l.RecoverMirrors(ctx); err != nil {
		t.Fatal(err)
	}
	for rel, want := range map[string]string{name: "peer edit", alreadyRestored: "before"} {
		if data, err := root.ReadFile(rel); err != nil || string(data) != want {
			t.Fatalf("%s after rollback: %q, %v", rel, data, err)
		}
	}
	if err := root.WriteFile(name, []byte("uncommitted"), 0600); err != nil {
		t.Fatal(err)
	}
	var pending *courses.MirrorRepairPending
	if _, err := l.RepairAndReindex(ctx); !errors.As(err, &pending) {
		t.Fatalf("repair used an occupied path: %v", err)
	}
	if data, err := root.ReadFile(name); err != nil || string(data) != "uncommitted" {
		t.Fatalf("repair changed an occupied file: %q, %v", data, err)
	}
	if err := root.WriteFile(name, []byte("peer edit"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := root.WriteFile(alreadyRestored, []byte("later edit"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := root.Rename(name, "spaces/.outline-peer.md"); err != nil {
		t.Fatal(err)
	}
	if _, err := l.RepairAndReindex(ctx); err != nil {
		t.Fatal(err)
	}
	for rel, want := range map[string]string{name: "before", alreadyRestored: "later edit", "spaces/.outline-peer.md": "peer edit"} {
		if data, err := root.ReadFile(rel); err != nil || string(data) != want {
			t.Fatalf("%s after repair: %q, %v", rel, data, err)
		}
	}
}
