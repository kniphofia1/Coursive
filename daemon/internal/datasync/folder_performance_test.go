package datasync

import (
	"fmt"
	"os"
	"path/filepath"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
)

const smallEditSize = 5 * 1024

// Warm through normal publication, including a real device manifest, the
// bootstrap election and 10,001 distinct content-addressed objects.
func warmFolder10000(t testing.TB) (*Service, string) {
	t.Helper()
	s := &Service{Roots: Roots{Library: t.TempDir(), Data: t.TempDir()}}
	root, err := os.OpenRoot(s.Roots.Library)
	if err != nil {
		t.Fatal(err)
	}
	_, err = spaces.InitializeWithID(root, testLineage)
	root.Close()
	if err != nil {
		t.Fatal(err)
	}
	dir := filepath.Join(s.Roots.Library, testContent)
	if err = os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	for i := range 10000 {
		p := filepath.Join(dir, fmt.Sprintf("%05d.md", i))
		if err = os.WriteFile(p, []byte(fmt.Sprintf("synthetic document %05d", i)), 0600); err != nil {
			t.Fatal(err)
		}
	}
	if _, err = s.Configure(t.Context(), Settings{Kind: "folder", LocalFolder: t.TempDir(), Auto: true}); err != nil {
		t.Fatal(err)
	}
	if got, err := s.Sync(t.Context()); err != nil || got.Partial || got.Uploaded != 10001 || s.idle == nil {
		t.Fatalf("warmup: %+v, %v", got, err)
	}
	s.folderIO = &folderIO{}
	return s, filepath.Join(dir, "05000.md")
}

func editSmallFile(t testing.TB, p string, i int) {
	t.Helper()
	if err := os.WriteFile(p, []byte(fmt.Sprintf("%0*d", smallEditSize, i)), 0600); err != nil {
		t.Fatal(err)
	}
}

func checkIncrement(t testing.TB, s *Service) {
	t.Helper()
	*s.folderIO = folderIO{}
	r, err := s.Sync(t.Context())
	// The only exchange body read is the final read-back of the new upload.
	want := folderIO{localBytes: smallEditSize, copies: 1, directories: 1, objectBytes: smallEditSize}
	if err != nil || r.Partial || r.Uploaded != 1 || r.Bytes != smallEditSize || *s.folderIO != want {
		t.Fatalf("single edit %+v, I/O %+v, error %v", r, *s.folderIO, err)
	}
}

func TestFolderIncremental10000Files(t *testing.T) {
	s, p := warmFolder10000(t)
	editSmallFile(t, p, 1)
	checkIncrement(t, s)
	restarted := &Service{Roots: s.Roots, folderIO: &folderIO{}}
	editSmallFile(t, p, 2)
	checkIncrement(t, restarted)
	*restarted.folderIO = folderIO{}
	if r := runFolderTest(t, restarted); r.Partial || r.Uploaded != 0 || *restarted.folderIO != (folderIO{}) {
		t.Fatalf("unchanged manual round %+v %+v", r, *restarted.folderIO)
	}
}

func BenchmarkFolderIdlePoll10000Files(b *testing.B)        { benchmarkFolder(b, false) }
func BenchmarkFolderIncrementalSync10000Files(b *testing.B) { benchmarkFolder(b, true) }

func benchmarkFolder(b *testing.B, edit bool) {
	s, p := warmFolder10000(b)
	last := s.Status().Last
	var uploads int
	b.ReportAllocs()
	for b.Loop() {
		if edit {
			b.StopTimer()
			editSmallFile(b, p, uploads+1)
			b.StartTimer()
			r, err := s.Sync(b.Context())
			if err != nil || r.Partial || r.Uploaded != 1 {
				b.Fatal(r, err)
			}
			uploads += r.Uploaded
		} else if s.runAutomaticSync(b.Context(), nil) || s.Status().Last != last {
			b.Fatal("idle poll started a round")
		}
	}
	n := float64(b.N)
	b.ReportMetric(float64(s.folderIO.localBytes)/n, "local_hash_bytes/op")
	b.ReportMetric(float64(s.folderIO.copies)/n, "snapshot_copy_files/op")
	b.ReportMetric(float64(s.folderIO.objectBytes)/n, "object_verify_bytes/op")
	b.ReportMetric(float64(uploads)/n, "uploads/op")
}
