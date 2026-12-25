package library

import (
	"bufio"
	"context"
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

func TestCancelledStageDoesNotReserveJournal(t *testing.T) {
	l, _ := reviewFixture(t)
	root, err := os.OpenRoot(l.Root)
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	if err := root.MkdirAll("spaces/demo/courseware/files", 0700); err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	_, lease, err := l.BeginCoursewareStage(ctx, root, "spaces/demo/courseware/files", courses.UploadCoursewareStage)
	if lease != nil {
		lease.Close()
	}
	if !errors.Is(err, context.Canceled) || journals(t, l) != 0 {
		t.Fatalf("canceled reservation: %v", err)
	}
}

func TestSlideLeaseAcrossProcessDeath(t *testing.T) {
	const key = "COURSIVE_TEST_SLIDE_WORKER"
	inputs := []courses.SlideDownload{{Name: "frame.jpg", TSec: 3}}
	write := func(targets []courses.SlideDownloadTarget) error {
		return os.WriteFile(targets[0].Destination, []byte("frame"), 0600)
	}
	if dir := os.Getenv(key); dir != "" {
		st, err := store.Open(filepath.Join(dir, "library.db"))
		if err != nil {
			t.Fatal(err)
		}
		defer st.Close()
		l, err := Open(dir, st)
		if err != nil {
			t.Fatal(err)
		}
		err = l.DownloadSlides(t.Context(), "one", inputs, func(ts []courses.SlideDownloadTarget) error {
			if err := write(ts); err != nil {
				return err
			}
			fmt.Println(ts[0].Destination)
			_, err := io.ReadFull(os.Stdin, make([]byte, 1))
			return err
		})
		t.Fatalf("child resumed: %v", err)
	}
	l, _ := reviewFixture(t)
	st := l.Store
	ctx, cancel := context.WithTimeout(t.Context(), 40*time.Second)
	defer cancel()
	if err := st.UpsertLectures(ctx, []store.Lecture{{ID: "two", CourseID: "os", Title: "第二节"}}); err != nil {
		t.Fatal(err)
	}
	cmd := exec.CommandContext(ctx, os.Args[0], "-test.run=^TestSlideLeaseAcrossProcessDeath$")
	cmd.Env = append(os.Environ(), key+"="+l.Root)
	cmd.Stderr = os.Stderr
	in, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	defer in.Close()
	out, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	if err := cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() {
		if cmd.ProcessState == nil {
			cmd.Process.Kill()
			cmd.Wait()
		}
	}()
	line, err := bufio.NewReader(out).ReadString('\n')
	if err != nil {
		t.Fatal(err)
	}
	scratch := strings.TrimSpace(line)
	if !strings.Contains(scratch, ".slides-") || !strings.HasPrefix(scratch, l.Root+string(os.PathSeparator)) {
		t.Fatal("missing worker barrier")
	}
	peer, err := Open(l.Root, st)
	if err != nil {
		t.Fatal(err)
	}
	if err := peer.DownloadSlides(ctx, "one", inputs, write); !errors.Is(err, canvas.ErrStudyConflict) {
		t.Fatalf("same lease: %v", err)
	}
	if err := peer.DownloadSlides(ctx, "two", inputs, write); err != nil {
		t.Fatal(err)
	}
	if data, err := os.ReadFile(scratch); err != nil || string(data) != "frame" {
		t.Fatalf("lost active stage: %v", err)
	}
	if err := cmd.Process.Kill(); err != nil {
		t.Fatal(err)
	}
	if err := cmd.Wait(); err == nil || ctx.Err() != nil {
		t.Fatalf("worker did not exit on kill: %v", err)
	}
	for range 2 {
		if err := peer.RecoverMirrors(ctx); err != nil {
			t.Fatal(err)
		}
	}
	if _, err := os.Stat(filepath.Dir(filepath.Dir(scratch))); !errors.Is(err, os.ErrNotExist) || journals(t, peer) != 0 {
		t.Fatalf("abandoned stage: %v", err)
	}
	for range 3 {
		child, stop := context.WithCancel(ctx)
		err := peer.DownloadSlides(child, "one", inputs, func(ts []courses.SlideDownloadTarget) error {
			stop()
			return write(ts)
		})
		stop()
		if !errors.Is(err, context.Canceled) || journals(t, peer) != 0 {
			t.Fatalf("canceled transfer: %v", err)
		}
	}
	if err := peer.DownloadSlides(ctx, "one", inputs, write); err != nil {
		t.Fatal(err)
	}
	if journals(t, peer) != 0 {
		t.Fatal("journal after retry")
	}
}
