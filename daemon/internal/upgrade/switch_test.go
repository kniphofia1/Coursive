package upgrade

import (
	"bytes"
	"context"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
)

func TestActivationProcessExit(t *testing.T) {
	if step := os.Getenv("COURSIVE_TEST_SWITCH_AT"); step != "" {
		// Requiring the child's private sentinel prevents an accidental run
		// against a non-fixture directory.
		if raw, err := os.ReadFile("test-only"); err != nil || string(raw) != "synthetic test" {
			t.Fatal("no test sentinel")
		}
		_, err := Activate(context.Background(), "library", "library", func(stage string, _, _ int) {
			if stage == step {
				os.Exit(73)
			}
		})
		t.Fatal("did not exit", err)
	}
	for _, step := range []string{"prepared", "retained", "published"} {
		t.Run(step, func(t *testing.T) {
			src, shadow, _ := stageFixture(t)
			work := t.TempDir()
			active := filepath.Join(work, "library")
			if err := os.WriteFile(filepath.Join(work, "test-only"), []byte("synthetic test"), 0600); err != nil {
				t.Fatal(err)
			}
			if err := os.Rename(src, active); err != nil {
				t.Fatal(err)
			}
			if err := os.Rename(shadow, active+".migrating"); err != nil {
				t.Fatal(err)
			}
			child := exec.CommandContext(t.Context(), os.Args[0], "-test.run=^TestActivationProcessExit$")
			child.Dir = work
			child.Env = append(os.Environ(), "COURSIVE_TEST_SWITCH_AT="+step)
			output, err := child.CombinedOutput()
			var stopped *exec.ExitError
			if !errors.As(err, &stopped) || stopped.ExitCode() != 73 {
				t.Fatal(err, string(output))
			}
			if err = Recover(active); err != nil {
				t.Fatal(err)
			}
			if err = Recover(active); err != nil {
				t.Fatal(err)
			}
			if step != "published" {
				if _, err := os.Stat(filepath.Join(active, "courses/c/course.json")); err != nil {
					t.Fatal(err)
				}
				if _, err = Activate(t.Context(), active, active, nil); err != nil {
					t.Fatal(err)
				}
			}
			if _, err = os.Stat(filepath.Join(active, spaces.Marker)); err != nil {
				t.Fatal(err)
			}
			original, err := os.ReadFile(filepath.Join(active+".v4.bak", "courses/c/course.json"))
			if err != nil || !bytes.Contains(original, []byte("Course C")) {
				t.Fatal("lost rollback", err)
			}
			if _, err = Activate(t.Context(), active, active, nil); err == nil {
				t.Fatal("overwrite permitted")
			}
		})
	}
}
