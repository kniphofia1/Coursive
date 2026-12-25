package library

import (
	"bytes"
	"errors"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"testing/iotest"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

func TestCoursewareUploadRollbackAndRetryUseSameName(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	lec, err := l.Store.Lecture(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	manifest := l.Abs(lec.Dir + "/lecture.json")
	before, err := os.ReadFile(manifest)
	if err != nil {
		t.Fatal(err)
	}
	rel := lec.Dir + "/courseware/讲义.pdf"
	upload := func() error {
		_, err := l.ImportCourseware(ctx, "one", "讲义.pdf", strings.NewReader("uploaded courseware"), 1024)
		return err
	}
	allow := rejectMirrorCommit(t, l.Store.DB, "INSERT ON assets WHEN NEW.kind = 'courseware'")
	requireMirrorCommitFailure(t, upload())
	if _, err := os.Stat(l.Abs(rel)); !os.IsNotExist(err) {
		t.Fatalf("rejected upload left a visible original: %v", err)
	}
	if after, err := os.ReadFile(manifest); err != nil || !bytes.Equal(before, after) {
		t.Fatalf("rejected upload changed the manifest: %v", err)
	}
	if assets, err := l.Courseware(ctx, "one"); err != nil || len(assets) != 0 {
		t.Fatalf("rejected upload changed the index: %+v, %v", assets, err)
	}
	if left, err := filepath.Glob(filepath.Join(filepath.Dir(l.Abs(rel)), ".upload-*.tmp")); err != nil || len(left) != 0 || journals(t, l) != 0 {
		t.Fatalf("rejected upload left temporary state: %v, %v", left, err)
	}
	allow()
	if err := upload(); err != nil {
		t.Fatal(err)
	}
	asset, err := l.CoursewareAt(ctx, "one", rel)
	if err != nil || !canvas.CoursewareInfo(asset).Uploaded {
		t.Fatalf("retry registration = %+v, %v", asset, err)
	}
	if raw, err := os.ReadFile(l.Abs(rel)); err != nil || string(raw) != "uploaded courseware" {
		t.Fatalf("retry content = %q, %v", raw, err)
	}
}

func TestCoursewareUploadDiscardsRejectedBodiesAndReservesHistoricalNames(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	const name = "讲义.PDF"
	readErr := errors.New("upload connection stopped")
	for _, body := range []io.Reader{
		strings.NewReader(""),
		strings.NewReader("five!"),
		io.MultiReader(strings.NewReader("four"), iotest.ErrReader(readErr)),
	} {
		if _, err := l.ImportCourseware(ctx, "one", name, body, 4); err == nil {
			t.Fatal("published an invalid body")
		}
	}
	first, err := l.ImportCourseware(ctx, "one", name, strings.NewReader("four"), 4)
	if err != nil || !strings.HasSuffix(first.Path, "/讲义.pdf") {
		t.Fatalf("valid upload after failures = %+v, %v", first, err)
	}
	batch, err := l.PreviewCourseFiles(ctx, "os", []courses.CourseFileEdit{{
		Op: "rename", Path: first.Path, Name: "新讲义.pdf", Version: vault.MaterialHash([]byte("four")),
	}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := l.CommitCourseFileBatch(ctx, batch.ID, false); err != nil {
		t.Fatal(err)
	}
	second, err := l.ImportCourseware(ctx, "one", name, strings.NewReader("next"), 4)
	if err != nil || !strings.HasSuffix(second.Path, "/讲义 (2).pdf") {
		t.Fatalf("upload reused a historical path: %+v, %v", second, err)
	}
	if err := os.Remove(l.Abs(second.Path)); err != nil {
		t.Fatal(err)
	}
	third, err := l.ImportCourseware(ctx, "one", name, strings.NewReader("more"), 4)
	if err != nil || !strings.HasSuffix(third.Path, "/讲义 (3).pdf") {
		t.Fatalf("upload reused an indexed path whose bytes are missing: %+v, %v", third, err)
	}
}

func TestCoursewareUploadRecoveryKeepsAnIndependentlyChangedOriginal(t *testing.T) {
	for _, scenario := range []string{"rollback", "conflict"} {
		t.Run(scenario, func(t *testing.T) {
			l, _ := reviewFixture(t)
			ctx := t.Context()
			lec, err := l.Store.Lecture(ctx, "one")
			if err != nil {
				t.Fatal(err)
			}
			parent := lec.Dir + "/courseware"
			root, err := os.OpenRoot(l.Root)
			if err != nil {
				t.Fatal(err)
			}
			defer root.Close()
			if err := root.Mkdir(parent, 0o755); err != nil {
				t.Fatal(err)
			}
			mirror, lease, err := l.BeginCoursewareStage(ctx, root, parent, courses.UploadCoursewareStage)
			if err != nil {
				t.Fatal(err)
			}
			defer lease.Close()
			from, to := mirror.J.CoursewareStage+"/output", parent+"/讲义.pdf"
			if err := root.WriteFile(from, []byte("uploaded"), 0o644); err != nil {
				t.Fatal(err)
			}
			digest := vault.MaterialHash([]byte("uploaded"))
			if err := mirror.MoveWithRollbackHash(root, from, to, &digest); err != nil {
				t.Fatal(err)
			}
			if scenario == "conflict" {
				if err := root.WriteFile(to, []byte("new edit"), 0o644); err != nil {
					t.Fatal(err)
				}
			}
			if err := lease.Close(); err != nil {
				t.Fatal(err)
			}
			if _, err := Open(l.Root, l.Store); err != nil {
				t.Fatal(err)
			}
			if scenario == "rollback" {
				if _, err := root.Stat(to); !os.IsNotExist(err) {
					t.Fatalf("uncommitted original remained: %v", err)
				}
				if _, err := root.Stat(mirror.J.CoursewareStage); !os.IsNotExist(err) || journals(t, l) != 0 {
					t.Fatalf("rollback did not settle the stage: %v", err)
				}
				return
			}
			if b, err := root.ReadFile(to); err != nil || string(b) != "new edit" {
				t.Fatalf("recovery discarded the independent edit: %q, %v", b, err)
			}
			if _, err := root.Stat(courses.JournalDir + "/" + mirror.Token() + ".conflict"); err != nil {
				t.Fatal("no recovery conflict was kept", err)
			}
		})
	}
}

func TestCoursewareUploadDoesNotBlockOtherCommits(t *testing.T) {
	lib, _ := reviewFixture(t)
	reader, writer := io.Pipe()
	defer reader.Close()
	defer writer.Close()
	done := make(chan error, 1)
	go func() {
		_, err := lib.ImportCourseware(t.Context(), "one", "slow.pdf", reader, 4096)
		done <- err
	}()
	if _, err := writer.Write([]byte("first")); err != nil {
		t.Fatal(err)
	}
	acquired := make(chan struct{})
	go func() {
		lib.Commits.Lock()
		lib.Commits.Unlock()
		close(acquired)
	}()
	select {
	case <-acquired:
	case <-time.After(time.Second):
		t.Fatal("upload retained vault commit lock")
	}
	writer.Close()
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}
