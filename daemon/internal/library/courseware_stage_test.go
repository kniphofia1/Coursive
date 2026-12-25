package library

import (
	"bufio"
	"errors"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

const coursewareChildRoot = "COURSIVE_TEST_COURSEWARE_EXIT_ROOT"

const coursewareChildExitCode = 37

func TestCoursewareStageSurvivesLiveReopenAndCleansAfterProcessExit(t *testing.T) {
	if dir := os.Getenv(coursewareChildRoot); dir != "" {
		st, err := store.Open(filepath.Join(dir, "library.db"))
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { st.Close() })
		l, err := Open(dir, st)
		if err != nil {
			t.Fatal(err)
		}
		assets, err := l.Courseware(t.Context(), "one")
		if err != nil || len(assets) != 1 {
			t.Fatalf("child courseware = %v, %v", assets, err)
		}
		_, err = l.GenerateCourseware(t.Context(), assets[0], 1024, func(_, output string) (int, string, error) {
			if _, _, err := writeCoursewareFixture(output, originalParseText); err != nil {
				return 0, "", err
			}
			return 0, "", exitDuringCoursewareStage()
		})
		t.Fatalf("child parser returned: %v", err)
	}
	l, _ := reviewFixture(t)
	a, err := l.ImportCourseware(t.Context(), "one", "讲义.pdf", strings.NewReader("original input"), 1024)
	if err != nil {
		t.Fatal(err)
	}
	untracked := filepath.Join(filepath.Dir(l.Abs(a.Path)), ".parse-19990101-0123456789ab.tmp")
	if err := os.Mkdir(untracked, 0o700); err != nil {
		t.Fatal(err)
	}

	stop := startCoursewareStageChild(t, l.Root)
	peer, err := Open(l.Root, l.Store)
	if err != nil {
		t.Fatal(err)
	}
	matches, err := filepath.Glob(filepath.Join(filepath.Dir(l.Abs(a.Path)), ".parse-*.tmp", "output", "full.md"))
	if err != nil || len(matches) != 1 {
		t.Fatalf("live stage was consumed by recovery: %v, %v", matches, err)
	}
	if count := journals(t, l); count != 1 {
		t.Fatalf("live stage has %d journals, want 1", count)
	}
	changed, err := peer.GenerateCourseware(t.Context(), a, 1024, func(_, _ string) (int, string, error) {
		t.Fatal("a second parser reached the input while the first held its lease")
		return 0, "", nil
	})
	if changed || !errors.Is(err, canvas.ErrStudyConflict) {
		t.Fatalf("second parse = %t, %v", changed, err)
	}
	stop()
	stage := filepath.Dir(filepath.Dir(matches[0]))
	if _, err := os.Stat(stage); err != nil {
		t.Fatal("exit should leave a stage before reopening", err)
	}
	reopened, err := Open(l.Root, l.Store)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(stage); !os.IsNotExist(err) || journals(t, reopened) != 0 {
		t.Fatalf("abandoned stage or journal remains: %v", err)
	}
	if _, err := os.Stat(untracked); err != nil {
		t.Fatal("unregistered directory was touched", err)
	}
	if b, err := os.ReadFile(l.Abs(a.Path)); err != nil || string(b) != "original input" {
		t.Fatalf("original = %q, %v", b, err)
	}
	if pending, err := reopened.CoursewareNeedingParse(t.Context(), "one"); err != nil || len(pending) != 1 {
		t.Fatalf("retry candidates = %v, %v", pending, err)
	}
	changed, err = reopened.GenerateCourseware(t.Context(), a, 1024, func(_, output string) (int, string, error) {
		return writeCoursewareFixture(output, originalParseText)
	})
	if err != nil || !changed || journals(t, reopened) != 0 {
		t.Fatalf("retry publish = %t, %v", changed, err)
	}
}

func exitDuringCoursewareStage() error {
	fmt.Println("staged")
	if _, err := io.Copy(io.Discard, os.Stdin); err != nil {
		return err
	}
	os.Exit(coursewareChildExitCode)
	return nil
}

func startCoursewareStageChild(t *testing.T, root string) func() {
	t.Helper()
	exe, err := os.Executable()
	if err != nil {
		t.Fatal(err)
	}
	cmd := exec.CommandContext(t.Context(), exe, "-test.run=^"+t.Name()+"$", "-test.timeout=20s")
	cmd.Env = append(os.Environ(), coursewareChildRoot+"="+root)
	cmd.Stderr = os.Stderr
	stdin, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() {
		stdin.Close()
		if cmd.ProcessState == nil {
			cmd.Process.Kill()
			cmd.Wait()
		}
	})
	scan := bufio.NewScanner(stdout)
	if !scan.Scan() || scan.Text() != "staged" {
		t.Fatalf("child did not finish staging: %q %v", scan.Text(), scan.Err())
	}
	return func() {
		t.Helper()
		if err := stdin.Close(); err != nil {
			t.Fatal(err)
		}
		err := cmd.Wait()
		var exit *exec.ExitError
		if !errors.As(err, &exit) || exit.ExitCode() != coursewareChildExitCode {
			t.Fatalf("child exit = %v", err)
		}
	}
}

type interruptedUploadReader struct{}

func (interruptedUploadReader) Read([]byte) (int, error) {
	return 0, exitDuringCoursewareStage()
}

func TestCoursewareUploadStageRecoveryUsesItsOwnLease(t *testing.T) {
	ctx := t.Context()
	if dir := os.Getenv(coursewareChildRoot); dir != "" {
		st, err := store.Open(filepath.Join(dir, "library.db"))
		if err != nil {
			t.Fatal(err)
		}
		defer st.Close()
		l, err := Open(dir, st)
		if err != nil {
			t.Fatal(err)
		}
		body := io.MultiReader(strings.NewReader("partial upload"), interruptedUploadReader{})
		_, err = l.ImportCourseware(ctx, "one", "待上传.pdf", body, 1024)
		t.Fatalf("child upload returned: %v", err)
	}
	l, _ := reviewFixture(t)
	original, err := l.ImportCourseware(ctx, "one", "已存在.pdf", strings.NewReader("original input"), 1024)
	if err != nil {
		t.Fatal(err)
	}
	stop := startCoursewareStageChild(t, l.Root)
	peer, err := Open(l.Root, l.Store)
	if err != nil {
		t.Fatal(err)
	}
	// Parse and settle while the other process still owns the upload.
	if changed, err := peer.GenerateCourseware(ctx, original, 1024, func(_, output string) (int, string, error) {
		return writeCoursewareFixture(output, originalParseText)
	}); err != nil || !changed {
		t.Fatalf("parse during upload = %t, %v", changed, err)
	}
	parent := filepath.Dir(l.Abs(original.Path))
	parts, err := filepath.Glob(filepath.Join(parent, ".upload-*.tmp", "output"))
	if err != nil || len(parts) != 1 || journals(t, l) != 1 {
		t.Fatalf("parse recovery touched the active upload: %v, %v", parts, err)
	}
	stop()
	reopened, err := Open(l.Root, l.Store)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(filepath.Dir(parts[0])); !os.IsNotExist(err) || journals(t, reopened) != 0 {
		t.Fatalf("reopening retained the abandoned upload: %v", err)
	}
	if _, err := os.Stat(filepath.Join(parent, "待上传.pdf")); !os.IsNotExist(err) {
		t.Fatalf("incomplete upload was published: %v", err)
	}
}

func TestInterruptedCoursewareMoveIsSettledBeforeDiscardingStage(t *testing.T) {
	for _, scenario := range []string{"roll back move", "already discarded", "keep committed output"} {
		t.Run(scenario, func(t *testing.T) {
			l, _ := reviewFixture(t)
			ctx := t.Context()
			a, err := l.ImportCourseware(ctx, "one", "讲义.pdf", strings.NewReader("original input"), 1024)
			if err != nil {
				t.Fatal(err)
			}
			root, err := os.OpenRoot(l.Root)
			if err != nil {
				t.Fatal(err)
			}
			defer root.Close()
			m := l.BeginMirror()
			m.J.CoursewareStage = courses.ParseCoursewareStage.StagePath(filepath.ToSlash(filepath.Dir(a.Path)), m.Token())
			staged := m.J.CoursewareStage + "/output"
			if _, _, err := writeCoursewareFixture(l.Abs(staged), originalParseText); err != nil {
				t.Fatal(err)
			}
			if err := root.Mkdir(canvas.ParsedDir(a.Path), 0o700); err != nil {
				t.Fatal(err)
			}
			to := canvas.ParsedDir(a.Path) + "/" + m.Token()
			if err := m.Move(root, staged, to); err != nil {
				t.Fatal(err)
			}
			if scenario == "roll back move" {
				file := l.journalPath(m.Token())
				raw, err := os.ReadFile(file)
				if err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(file, []byte(strings.Replace(string(raw), `"courseware_stage"`, `"parse_stage"`, 1)), 0o600); err != nil {
					t.Fatal(err)
				}
			}
			if scenario == "already discarded" {
				if err := root.RemoveAll(to); err != nil {
					t.Fatal(err)
				}
				if err := root.RemoveAll(m.J.CoursewareStage); err != nil {
					t.Fatal(err)
				}
			}
			committed := scenario == "keep committed output"
			if committed {
				if _, err := l.Store.DB.ExecContext(ctx, "INSERT INTO mirror_commits(token, at) VALUES(?, ?)", m.Token(), time.Now().Unix()); err != nil {
					t.Fatal(err)
				}
			}
			reopened, err := Open(l.Root, l.Store)
			if err != nil {
				t.Fatal(err)
			}
			if _, err := root.Stat(m.J.CoursewareStage); !os.IsNotExist(err) || journals(t, reopened) != 0 {
				t.Fatalf("stage or journal remains: %v", err)
			}
			if committed {
				if b, err := root.ReadFile(to + "/full.md"); err != nil || !strings.Contains(string(b), originalParseText) {
					t.Fatalf("committed output = %q, %v", b, err)
				}
			} else if _, err := root.Stat(to); !os.IsNotExist(err) {
				t.Fatalf("uncommitted output remains: %v", err)
			}
		})
	}
}
