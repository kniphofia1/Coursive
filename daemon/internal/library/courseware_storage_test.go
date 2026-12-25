package library

import (
	"bytes"
	"encoding/json"
	"os"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
)

func TestParseMetadataPublicationAndRemoval(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	asset, err := l.ImportCourseware(ctx, "one", "讲义.pdf", strings.NewReader("courseware original"), 1024)
	if err != nil {
		t.Fatal(err)
	}
	asset.Meta = []byte(`{"name":"讲义.pdf","uploaded":true,"future_metadata":{"kept":true}}`)
	if err := l.Store.PutAsset(ctx, asset); err != nil {
		t.Fatal(err)
	}
	if err := l.WriteLectureJSON(ctx, asset.LectureID); err != nil {
		t.Fatal(err)
	}
	lecture, err := l.Store.Lecture(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	parsed := canvas.ParsedDir(asset.Path)
	md := parsed + "/full.md"
	if err := os.Mkdir(l.Abs(parsed), 0o700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(l.Abs(md), []byte("课件正文"), 0o600); err != nil {
		t.Fatal(err)
	}
	manifest := l.Abs(lecture.Dir + "/lecture.json")
	readManifest := func() []byte {
		t.Helper()
		b, err := os.ReadFile(manifest)
		if err != nil {
			t.Fatal(err)
		}
		return b
	}
	checkIndex := func(want *canvas.ParseInfo) {
		t.Helper()
		got, err := l.CoursewareAt(ctx, "one", asset.Path)
		if err != nil || got.Bytes != asset.Bytes {
			t.Fatalf("indexed asset = %+v, %v", got, err)
		}
		var compact bytes.Buffer
		if err := json.Compact(&compact, got.Meta); err != nil || !bytes.Contains(compact.Bytes(), []byte(`"future_metadata":{"kept":true}`)) {
			t.Fatalf("asset metadata changed: %s", got.Meta)
		}
		parse := canvas.CoursewareInfo(got).Parse
		if (parse == nil) != (want == nil) || (parse != nil && *parse != *want) {
			t.Fatalf("parse state = %+v, want %+v", parse, want)
		}
	}
	withBlockedManifest := func(run func()) {
		t.Helper()
		other := manifest + ".previous"
		if err := os.Rename(manifest, other); err != nil {
			t.Fatal(err)
		}
		defer func() {
			if err := os.Remove(manifest); err != nil {
				t.Error(err)
			}
			if err := os.Rename(other, manifest); err != nil {
				t.Error(err)
			}
		}()
		if err := os.Mkdir(manifest, 0o700); err != nil {
			t.Fatal(err)
		}
		run()
	}
	info := &canvas.ParseInfo{State: "done", Pages: 2, MD: md, At: 100}
	before := readManifest()
	withBlockedManifest(func() {
		if err := l.SetParse(ctx, asset, info); err == nil {
			t.Fatal("reported success without a writable manifest")
		}
		checkIndex(nil)
	})

	allow := rejectMirrorCommit(t, l.Store.DB, "INSERT ON assets WHEN NEW.kind = 'courseware'")
	requireMirrorCommitFailure(t, l.SetParse(ctx, asset, info))
	checkIndex(nil)
	if !bytes.Equal(readManifest(), before) || journals(t, l) != 0 {
		t.Fatal("metadata rollback did not restore the previous manifest and settle the journal")
	}
	allow()
	if err := os.Remove(manifest); err != nil {
		t.Fatal(err)
	}
	if err := l.SetParse(ctx, asset, info); err != nil {
		t.Fatal("retry with a missing manifest", err)
	}
	if err := l.Store.DeleteAssets(ctx, "one", "courseware"); err != nil {
		t.Fatal(err)
	}
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	checkIndex(info)

	withBlockedManifest(func() {
		if _, err := l.RemoveAsset(ctx, "one", "parse"); err == nil {
			t.Fatal("reported removal despite a blocked manifest")
		}
		checkIndex(info)
		if b, err := os.ReadFile(l.Abs(md)); err != nil || string(b) != "课件正文" {
			t.Fatalf("removal changed published Markdown: %q, %v", b, err)
		}
	})
	if freed, err := l.RemoveAsset(ctx, "one", "parse"); err != nil || freed <= 0 {
		t.Fatalf("removal retry = %d, %v", freed, err)
	}
	checkIndex(nil)
	if _, err := os.Stat(l.Abs(md)); !os.IsNotExist(err) {
		t.Fatalf("parsed Markdown remains: %v", err)
	}
	if err := os.Mkdir(l.Abs(parsed), 0o700); err != nil {
		t.Fatal(err)
	}
	if _, err := l.RemoveAsset(ctx, "one", "parse"); err != nil {
		t.Fatal("cleanup retry with no parse metadata", err)
	}
	if _, err := os.Stat(l.Abs(parsed)); !os.IsNotExist(err) {
		t.Fatalf("leftover directory remains: %v", err)
	}
}
