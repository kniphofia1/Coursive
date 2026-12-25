package localasr

import (
	"errors"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestRelocationChecksCanInspectManager(t *testing.T) {
	m := &Manager{Dir: t.TempDir()}
	dir := t.TempDir()
	done := make(chan error, 1)
	go func() {
		done <- m.Relocate(dir, false, func() bool {
			m.Status()
			return true
		})
	}()
	select {
	case err := <-done:
		if !errors.Is(err, ErrInUse) {
			t.Errorf("got %v", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("manager deadlocked in usage callback")
	}
	if err := m.Relocate(dir, false, nil); err != nil {
		t.Fatalf("reservation not released: %v", err)
	}
}

func TestRelocationScratchAndDestinationAreExclusive(t *testing.T) {
	dir := t.TempDir()
	src, dst := filepath.Join(dir, "a"), filepath.Join(dir, "b")
	put(t, src, "source")
	put(t, dst+".moving", "other")
	tr := &moveTracker{m: &Manager{Dir: dir}, total: 6, start: time.Now()}
	if err := copyFile(src, dst, 0600, tr); err != nil {
		t.Fatal(err)
	}
	if b, err := os.ReadFile(dst + ".moving"); err != nil || string(b) != "other" {
		t.Errorf("overwrote other file: %v", err)
	}
	put(t, src, "conflict")
	if err := copyFile(src, dst, 0600, tr); !errors.Is(err, os.ErrExist) {
		t.Errorf("lost conflict: %v", err)
	}
	if b, err := os.ReadFile(dst); err != nil || string(b) != "source" {
		t.Errorf("overwrote destination: %v", err)
	}
}
