package datasync

import (
	"errors"
	"io"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestSyncPublicationFailureLeavesOnlyPriorBytes(t *testing.T) {
	for _, failure := range []string{"short", "interrupt", "metadata", "rename"} {
		t.Run(failure, func(t *testing.T) {
			dir := t.TempDir()
			dst := filepath.Join(dir, "state")
			if err := os.WriteFile(dst, []byte("prior"), 0600); err != nil {
				t.Fatal(err)
			}
			err := writeFile(dir, dst, time.Now(), func(f *os.File) error {
				if _, err := f.WriteString("part"); err != nil {
					return err
				}
				switch failure {
				case "short":
					return io.ErrShortWrite
				case "interrupt":
					return io.ErrUnexpectedEOF
				case "metadata":
					// Replacing the staging path must never redirect a metadata write.
					if err := os.Remove(f.Name()); err != nil {
						return err
					}
					return os.Symlink(dst, f.Name())
				case "rename":
					return os.Remove(f.Name())
				}
				return nil
			})
			if err == nil {
				t.Error("incomplete publication reported success")
			}
			if failure == "short" && !errors.Is(err, io.ErrShortWrite) {
				t.Fatal(err)
			}
			info, statErr := os.Lstat(dst)
			b, readErr := os.ReadFile(dst)
			if statErr != nil || !info.Mode().IsRegular() || readErr != nil || string(b) != "prior" {
				t.Errorf("original was replaced: %v %v", statErr, readErr)
			}
			if entries, e := os.ReadDir(dir); e != nil || len(entries) != 1 {
				t.Fatalf("leaked stage: %v %v", entries, e)
			}
		})
	}
}
