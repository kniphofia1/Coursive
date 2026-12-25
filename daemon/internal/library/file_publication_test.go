package library

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

func TestWriteJSONPreservesSiblingTemporaryFile(t *testing.T) {
	dir := t.TempDir()
	dest := filepath.Join(dir, "course.json")
	sibling := dest + ".tmp"
	if err := os.WriteFile(sibling, []byte("another writer"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := vault.WriteJSON(dest, map[string]int{"revision": 2}); err != nil {
		t.Fatal(err)
	}
	data, err := os.ReadFile(sibling)
	if err != nil || string(data) != "another writer" {
		t.Fatalf("sibling after publication: %q, %v", data, err)
	}
}
