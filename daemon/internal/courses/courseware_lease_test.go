package courses

import (
	"os"
	"testing"
)

func TestLeaseContentionReleasesDescriptors(t *testing.T) {
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	const name = ".test.lock"
	held, err := AcquireLibraryLease(root, name)
	if err != nil || held == nil {
		t.Fatalf("initial lease: %v", err)
	}
	defer held.Close()
	before, err := os.ReadDir("/dev/fd")
	if err != nil {
		t.Skip("descriptor inventory unavailable")
	}
	for range 128 {
		f, err := AcquireLibraryLease(root, name)
		if err != nil || f != nil {
			t.Fatalf("conflicting lease: %v", err)
		}
	}
	after, err := os.ReadDir("/dev/fd")
	if err != nil || len(after) > len(before)+2 {
		t.Fatalf("fd count %d -> %d, %v", len(before), len(after), err)
	}
}
