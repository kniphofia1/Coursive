package library

import (
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/courses"
)

func onlyRecording(t *testing.T, l *Library) string {
	t.Helper()
	found := []string{}
	e := filepath.WalkDir(l.Root, func(file string, entry os.DirEntry, err error) error {
		if err == nil && strings.HasSuffix(file, ".mp4") {
			found = append(found, l.Rel(file))
		}
		return err
	})
	if e != nil || len(found) != 1 || !strings.Contains(found[0], "/materials/") {
		t.Fatal("expected one space recording", found, e)
	}
	return found[0]
}

func TestRemoveOnlyCanonicalRecording(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	fetch, _, _ := serveRangedDownload(t, ctx, "original classroom recording")
	if err := l.DownloadVideo(ctx, "one", courses.LectureVideoMetadata{Stream: "s", DurationS: 1}, fetch); err != nil {
		t.Fatal(err)
	}
	copyPath := onlyRecording(t, l)
	if _, err := os.Stat(l.Abs(copyPath)); err != nil {
		t.Fatal(err)
	}
	freed, err := l.RemoveAsset(ctx, "one", "video")
	if err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(l.Abs(copyPath)); !os.IsNotExist(err) {
		t.Fatalf("published video copy kept: %v", err)
	}
	if len(l.Native.Snapshot().Materials) != 0 {
		t.Fatal("stale material")
	}
	if freed != int64(len("original classroom recording")) {
		t.Fatalf("freed %d, want exactly one original", freed)
	}
}

func TestRemovingVideoPreservesAnIndependentReplacement(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	fetch, _, _ := serveRangedDownload(t, ctx, "original classroom recording")
	if err := l.DownloadVideo(ctx, "one", courses.LectureVideoMetadata{Stream: "s", DurationS: 1}, fetch); err != nil {
		t.Fatal(err)
	}
	copyPath := onlyRecording(t, l)
	if err := os.WriteFile(l.Abs(copyPath), []byte("the learner replaced this file"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := l.RemoveAsset(ctx, "one", "video"); err != nil {
		t.Fatal(err)
	}
	if b, err := os.ReadFile(l.Abs(copyPath)); err != nil || string(b) != "the learner replaced this file" {
		t.Fatalf("replaced copy changed: %q, %v", b, err)
	}
}
