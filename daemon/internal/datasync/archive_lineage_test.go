package datasync

import (
	"archive/zip"
	"bytes"
	"errors"
	"os"
	"path/filepath"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
)

// beta.8 omitted libraryId. A newly created device used to install another
// library's personal space, fail reindex and then fail every subsequent boot.
func TestPortableLibraryForeignBackupCannotBreakStartup(t *testing.T) {
	d := newDevice(t)
	const note = "library/" + testContent + "notes/protected.md"
	d.write(t, note, "local", 0)
	var b bytes.Buffer
	zw := zip.NewWriter(&b)
	appendFile := func(name, contents string) {
		w, err := zw.Create(name)
		if err != nil {
			t.Fatal(err)
		}
		if _, err = w.Write([]byte(contents)); err != nil {
			t.Fatal(err)
		}
	}
	appendFile(manifestName, `{"format":"coursive-backup","version":1}`)
	appendFile(note, "would replace local")
	foreign := spaces.Format{Version: spaces.Version, LibraryID: "different-owner"}.NewSpace("personal", "个人空间")
	appendFile("library/"+foreign.Dir()+"/space.json", `{"spaceId":"`+foreign.ID+`","spaceKey":"`+foreign.Key+`","state":"active"}`)
	if err := zw.Close(); err != nil {
		t.Fatal(err)
	}
	if _, err := d.Receive(t.Context(), bytes.NewReader(b.Bytes())); !errors.Is(err, ErrNotBackup) {
		t.Errorf("preview admitted a foreign backup: %v", err)
	}
	// Simulate a preview from an earlier build surviving an application upgrade.
	p, _ := d.importPath("123")
	if err := os.WriteFile(p, b.Bytes(), 0600); err != nil {
		t.Fatal(err)
	}
	if result, err := d.Restore(t.Context(), "123", "overwrite"); !errors.Is(err, ErrNotBackup) || result.Written != 0 {
		t.Errorf("foreign writes: %+v, %v", result, err)
	}
	if d.read(note) != "local" {
		t.Fatal("overwrote a local note before failing")
	}
	if _, err := os.Stat(filepath.Join(d.Roots.Library, foreign.Dir())); !os.IsNotExist(err) {
		t.Fatal("created a second personal space")
	}
	root, err := os.OpenRoot(d.Roots.Library)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	if _, err = spaces.Open(root); err != nil {
		t.Fatal("restart", err)
	}
}

func TestPortableLibraryBackupMarkerRecheckedAfterPreview(t *testing.T) {
	sender, d := newDevice(t), newDevice(t)
	const note = "library/" + testContent + "notes/new.md"
	sender.write(t, note, "restored", 0)
	var buf bytes.Buffer
	if err := sender.Export(t.Context(), &buf, false); err != nil {
		t.Fatal(err)
	}
	preview, err := d.Receive(t.Context(), &buf)
	if err != nil {
		t.Fatal(err)
	}
	p, _ := d.importPath(preview.ID)
	z, m, err := openBackup(p)
	if err != nil {
		t.Fatal(err)
	}
	z.Close()
	if m.LibraryID != testLineage {
		t.Fatal("portable manifest omitted lineage")
	}
	original := d.Roots.Library
	d.Roots.Library = t.TempDir()
	root, err := os.OpenRoot(d.Roots.Library)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	if _, err = spaces.Initialize(root); err != nil {
		t.Fatal(err)
	}
	if _, err = d.Restore(t.Context(), preview.ID, "merge"); !errors.Is(err, ErrNotBackup) {
		t.Fatal("changed destination", err)
	}
	if d.read(note) != "<missing>" {
		t.Fatal("wrote before confirming the destination")
	}
	d.Roots.Library = original
	if _, err = d.Restore(t.Context(), preview.ID, "merge"); err != nil || d.read(note) != "restored" {
		t.Fatal("same library", err)
	}
}
