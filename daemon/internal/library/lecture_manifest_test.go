package library

import (
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

func TestLectureAssetWritesPreservePortableInventory(t *testing.T) {
	l, segs := reviewFixture(t)
	ctx := t.Context()
	lec, err := l.Store.Lecture(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	if err := l.Store.DeleteAsset(ctx, lec.ID, "transcript", lec.Dir+"/"+courses.TranscriptSRT); err != nil {
		t.Fatal(err)
	}
	rel := l.Abs(lec.Dir + "/lecture.json")
	const pending = `{"kind":"video","path":"pending.mp4","opaque":{"tag":9007199254740993}}`
	const existing = `{"kind":"transcript","path":"transcript.srt","bytes":1,"extension":"existing"}`
	contents := `{"id":"one","course_id":"os","files":[` + pending + "," + existing + `],"timeline":"timeline.txt"}`
	if err := os.WriteFile(rel, []byte(contents), 0600); err != nil {
		t.Fatal(err)
	}
	if err := l.SaveTranscript(ctx, "one", segs, "edited"); err != nil {
		t.Fatal(err)
	}
	if _, err := l.ImportCourseware(ctx, "one", "new.pdf", strings.NewReader("new courseware"), 1024); err != nil {
		t.Fatal(err)
	}
	raw, err := os.ReadFile(rel)
	var manifest struct {
		Files    []json.RawMessage `json:"files"`
		Timeline string            `json:"timeline"`
	}
	if err != nil || json.Unmarshal(raw, &manifest) != nil || len(manifest.Files) != 3 || manifest.Timeline != "timeline.txt" {
		t.Fatalf("unexpected inventory after editing two assets: %s, %v", raw, err)
	}
	var keep bytes.Buffer
	if err := json.Compact(&keep, manifest.Files[0]); err != nil || keep.String() != pending {
		t.Fatalf("independent recording was discarded or rewritten: %q, %v", keep.String(), err)
	}
	var updated struct {
		courses.LectureManifestFile
		Extension string `json:"extension"`
	}
	if err := json.Unmarshal(manifest.Files[1], &updated); err != nil || updated.Path != "transcript.srt" ||
		updated.Extension != "existing" || updated.Bytes <= 1 || !bytes.Contains(updated.Meta, []byte(`"edited"`)) {
		t.Fatalf("updated transcript lost its identity or extension: %s, %v", manifest.Files[1], err)
	}
}

func TestLectureAssetPublicationDistinguishesEmptyAndLegacyInventories(t *testing.T) {
	for _, fixture := range []struct {
		name  string
		field string
		want  []string
	}{
		{"missing", "", []string{"transcript.srt", "courseware/new.pdf"}},
		{"null", `,"files":null`, []string{"transcript.srt", "courseware/new.pdf"}},
		{"empty", `,"files":[]`, []string{"courseware/new.pdf"}},
		{"invalid", `,"files":[{"kind":"video"}]`, nil},
	} {
		t.Run(fixture.name, func(t *testing.T) {
			l, _ := reviewFixture(t)
			ctx := t.Context()
			lec, err := l.Store.Lecture(ctx, "one")
			if err != nil {
				t.Fatal(err)
			}
			rel := l.Abs(lec.Dir + "/lecture.json")
			input := `{"id":"one","course_id":"os"` + fixture.field + `}`
			if err := os.WriteFile(rel, []byte(input), 0600); err != nil {
				t.Fatal(err)
			}
			_, err = l.ImportCourseware(ctx, "one", "new.pdf", strings.NewReader("new courseware"), 1024)
			if fixture.want == nil {
				if !errors.Is(err, canvas.ErrStudyInvalid) {
					t.Fatalf("malformed inventory edit error: %v", err)
				}
				if raw, err := os.ReadFile(rel); err != nil || string(raw) != input {
					t.Fatalf("malformed inventory was modified: %q, %v", raw, err)
				}
				if a, err := l.Courseware(ctx, "one"); err != nil || len(a) != 0 {
					t.Fatalf("partial courseware index after failure: %+v, %v", a, err)
				}
				if _, err := os.Stat(l.Abs(lec.Dir + "/courseware/new.pdf")); !os.IsNotExist(err) {
					t.Fatalf("original published after failure: %v", err)
				}
				return
			}
			if err != nil {
				t.Fatal(err)
			}
			raw, err := os.ReadFile(rel)
			var manifest courses.LectureManifest
			if err != nil || json.Unmarshal(raw, &manifest) != nil {
				t.Fatalf("published manifest: %q, %v", raw, err)
			}
			var paths []string
			for _, file := range manifest.Files {
				paths = append(paths, file.Path)
			}
			if !slices.Equal(paths, fixture.want) {
				t.Fatalf("published file inventory: %v, want %v", paths, fixture.want)
			}
		})
	}
}

func TestLectureAssetRemovalWithdrawsUnindexedLocalFiles(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	lec, err := l.Store.Lecture(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	if err := l.Store.DeleteAsset(ctx, lec.ID, "transcript", lec.Dir+"/"+courses.TranscriptSRT); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(l.Abs(lec.Dir+"/"+courses.SlideDirectory), 0700); err != nil {
		t.Fatal(err)
	}
	manifestFile := l.Abs(lec.Dir + "/lecture.json")
	const declared = `{"id":"one","course_id":"os","files":[{"kind":"transcript","path":"transcript.srt"},{"kind":"slides","path":"slides"},{"kind":"video","path":"pending.mp4"}]}`
	if err := os.WriteFile(manifestFile, []byte(declared), 0600); err != nil {
		t.Fatal(err)
	}
	for _, kind := range []string{"transcript", "slides"} {
		if _, err := l.RemoveAsset(ctx, lec.ID, kind); err != nil {
			t.Fatal(err)
		}
	}
	for _, name := range []string{courses.TranscriptSRT, courses.TranscriptMarkdown, courses.SlideDirectory} {
		if _, err := os.Lstat(l.Abs(lec.Dir + "/" + name)); !os.IsNotExist(err) {
			t.Fatalf("removed path %s survived: %v", name, err)
		}
	}
	raw, err := os.ReadFile(manifestFile)
	var manifest courses.LectureManifest
	if err != nil || json.Unmarshal(raw, &manifest) != nil || len(manifest.Files) != 1 ||
		manifest.Files[0].Path != "pending.mp4" {
		t.Fatalf("removal left an incorrect inventory: %s, %v", raw, err)
	}
	if rows, err := l.Store.Assets(ctx, lec.ID); err != nil || len(rows) != 0 {
		t.Fatalf("removed assets returned to the index: %v, %v", rows, err)
	}
}

func TestLectureManifestRefreshPreservesUnownedFields(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	asset, err := l.ImportCourseware(ctx, "one", "原课件.pdf", strings.NewReader("source"), 1024)
	if err != nil {
		t.Fatal(err)
	}
	lec, err := l.Store.Lecture(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	name := l.Abs(lec.Dir + "/lecture.json")
	read := func() map[string]json.RawMessage {
		t.Helper()
		b, err := os.ReadFile(name)
		if err != nil {
			t.Fatal(err)
		}
		var fields map[string]json.RawMessage
		if err := json.Unmarshal(b, &fields); err != nil {
			t.Fatal(err)
		}
		return fields
	}
	fields := read()
	const extra = `{"parser":"external","revision":9007199254740993}`
	fields["extension"] = json.RawMessage(extra)
	if err := vault.WriteJSON(name, fields); err != nil {
		t.Fatal(err)
	}
	batch, err := l.PreviewCourseFiles(ctx, "os", []courses.CourseFileEdit{
		{Op: "rename", Path: asset.Path, Name: "新课件.pdf", Version: vault.MaterialHash([]byte("source"))},
	})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := l.CommitCourseFileBatch(ctx, batch.ID, false); err != nil {
		t.Fatal(err)
	}
	if err := l.WriteLectureJSON(ctx, "one"); err != nil {
		t.Fatal(err)
	}
	fields = read()
	var compact bytes.Buffer
	if err := json.Compact(&compact, fields["extension"]); err != nil || compact.String() != extra {
		t.Fatalf("extension after refresh = %s, %v", fields["extension"], err)
	}
	var files []courses.LectureManifestFile
	if err := json.Unmarshal(fields["files"], &files); err != nil {
		t.Fatal(err)
	}
	want := []string{"courseware/新课件.pdf", "transcript.srt"}
	var paths []string
	for _, f := range files {
		paths = append(paths, f.Path)
	}
	if !slices.Equal(paths, want) {
		t.Fatalf("inventory after refresh = %s", fields["files"])
	}
}

func TestLectureManifestRefreshWaitsForMirroredWrites(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	l.Commits.Lock()
	started, done := make(chan struct{}), make(chan error, 1)
	go func() {
		close(started)
		done <- l.WriteLectureJSON(ctx, "one")
	}()
	<-started
	select {
	case err := <-done:
		l.Commits.Unlock()
		t.Fatalf("manifest refresh ran during a mirrored write: %v", err)
	case <-time.After(50 * time.Millisecond):
		l.Commits.Unlock()
	}
	if err := <-done; err != nil {
		t.Fatal(err)
	}
}

func TestLectureManifestRefreshLeavesExistingBytesWhenReadFails(t *testing.T) {
	for _, cause := range []string{"foreign lecture", "invalid JSON", "unavailable notes index"} {
		t.Run(cause, func(t *testing.T) {
			l, _ := reviewFixture(t)
			ctx := t.Context()
			lec, err := l.Store.Lecture(ctx, "one")
			if err != nil {
				t.Fatal(err)
			}
			name := l.Abs(lec.Dir + "/lecture.json")
			switch cause {
			case "foreign lecture":
				if err := os.WriteFile(name, []byte(`{"id":"another-lecture","course_id":"os"}`), 0600); err != nil {
					t.Fatal(err)
				}
			case "invalid JSON":
				if err := os.WriteFile(name, []byte(`{"id":`), 0600); err != nil {
					t.Fatal(err)
				}
			case "unavailable notes index":
				if _, err := l.Store.DB.ExecContext(ctx, "DROP TABLE notes"); err != nil {
					t.Fatal(err)
				}
			}
			before, err := os.ReadFile(name)
			if err != nil {
				t.Fatal(err)
			}
			if err := l.WriteLectureJSON(ctx, "one"); err == nil {
				t.Fatal("refresh accepted missing or incompatible input")
			}
			if after, err := os.ReadFile(name); err != nil || !bytes.Equal(before, after) {
				t.Fatalf("failed refresh changed manifest: %s, %v", after, err)
			}
		})
	}
}

func TestLectureManifestRefreshRejectsOversizedFile(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	lec, err := l.Store.Lecture(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	name := l.Abs(lec.Dir + "/lecture.json")
	const oversized = courses.LectureManifestByteLimit + 1
	if err := os.Truncate(name, oversized); err != nil {
		t.Fatal(err)
	}
	if err := l.WriteLectureJSON(ctx, "one"); !errors.Is(err, canvas.ErrStudyLimit) {
		t.Fatalf("oversized manifest was not rejected: %v", err)
	}
	info, err := os.Stat(name)
	if err != nil {
		t.Fatal(err)
	}
	if info.Size() != oversized {
		t.Fatalf("refresh replaced the oversized manifest: %d bytes", info.Size())
	}
}
