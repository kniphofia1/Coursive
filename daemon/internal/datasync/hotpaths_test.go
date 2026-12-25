package datasync

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"
)

func BenchmarkScanLibrary(b *testing.B) {
	r := Roots{Library: b.TempDir()}
	for _, branch := range []string{"materials", "cache"} {
		dir := filepath.Join(r.Library, "spaces", "course-0123456789ab", branch)
		if err := os.MkdirAll(dir, 0700); err != nil {
			b.Fatal(err)
		}
		for i := range 256 {
			if err := os.WriteFile(filepath.Join(dir, fmt.Sprintf("page-%03d.txt", i)), []byte("notes"), 0600); err != nil {
				b.Fatal(err)
			}
		}
	}
	for b.Loop() {
		files, err := r.ScanLibrary(true)
		if err != nil || len(files) != 256 {
			b.Fatalf("%d: %v", len(files), err)
		}
	}
}

func BenchmarkSyncDiff(b *testing.B) {
	var base, remote [256]folderEntry
	for i := range base {
		base[i] = folderEntry{Entry: Entry{Hash: "v1", MTime: 1}, Clock: map[string]uint64{"device": 1}}
		remote[i] = folderEntry{Entry: Entry{Hash: "v2", MTime: 2}, Clock: map[string]uint64{"device": 2}}
	}
	for b.Loop() {
		for i := range base {
			if combine(base[i], remote[i]).Hash != "v2" {
				b.Fatal("newer edit lost")
			}
		}
	}
}
