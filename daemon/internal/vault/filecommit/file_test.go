package filecommit

import (
	"bytes"
	"errors"
	"io"
	"os"
	"strings"
	"testing"
	"testing/iotest"
)

func TestOverlappingPublicationsLeaveOneCompleteFile(t *testing.T) {
	dir := t.TempDir()
	root, err := os.OpenRoot(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	start := make(chan struct{})
	results := make(chan error, 16)
	for i := range 16 {
		go func() {
			<-start
			content := bytes.Repeat([]byte{byte(i)}, 4096+i)
			results <- PrivateBytes(root, "state", content)
		}()
	}
	close(start)
	for range 16 {
		if err := <-results; err != nil {
			t.Error(err)
		}
	}
	data, err := root.ReadFile("state")
	if err != nil || len(data) == 0 || data[0] >= 16 || len(data) != 4096+int(data[0]) || !bytes.Equal(data, bytes.Repeat(data[:1], len(data))) {
		t.Fatalf("incomplete publication, length=%d, err=%v", len(data), err)
	}
	failure := errors.New("stream stopped")
	src := io.MultiReader(strings.NewReader("partial"), iotest.ErrReader(failure))
	if err := Replace(root, "state", src, 0600); !errors.Is(err, failure) {
		t.Fatalf("expected stream error, got %v", err)
	}
	current, err := root.ReadFile("state")
	if err != nil || !bytes.Equal(current, data) {
		t.Fatal("failed stream changed the published file", err)
	}
	files, err := os.ReadDir(dir)
	if err != nil || len(files) != 1 || files[0].Name() != "state" {
		t.Fatalf("unexpected remaining files: %v, %v", files, err)
	}
}

func TestReadersSeeOldFileWhileReplacementIsBeingWritten(t *testing.T) {
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	if err := PrivateBytes(root, "note", []byte("old")); err != nil {
		t.Fatal(err)
	}
	reader, writer := io.Pipe()
	defer reader.Close()
	defer writer.Close()
	done := make(chan error, 1)
	go func() {
		defer reader.Close()
		done <- Replace(root, "note", reader, 0600)
	}()
	if _, err := io.WriteString(writer, "new"); err != nil {
		t.Fatal(err)
	}
	before, err := root.ReadFile("note")
	if err != nil || string(before) != "old" {
		t.Fatalf("read during publication: %q, %v", before, err)
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
	after, err := root.ReadFile("note")
	if err != nil || string(after) != "new" {
		t.Fatalf("read after publication: %q, %v", after, err)
	}
}

func TestCreatePreservesFileThatArrivesDuringPublication(t *testing.T) {
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	reader, writer := io.Pipe()
	defer writer.Close()
	done := make(chan error, 1)
	go func() {
		defer reader.Close()
		done <- Create(root, "note", reader, 0600)
	}()
	if _, err := io.WriteString(writer, "restored"); err != nil {
		t.Fatal(err)
	}
	if err := root.WriteFile("note", []byte("independent edit"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := writer.Close(); err != nil {
		t.Fatal(err)
	}
	if err := <-done; !errors.Is(err, os.ErrExist) {
		t.Fatalf("create reported %v", err)
	}
	if data, err := root.ReadFile("note"); err != nil || string(data) != "independent edit" {
		t.Fatalf("created over an independent edit: %q, %v", data, err)
	}
}
