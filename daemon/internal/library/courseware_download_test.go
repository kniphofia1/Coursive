package library

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/dl"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

const coursewareDownloadBody = "teacher's original courseware"

func serveRangedDownload(t *testing.T, ctx context.Context, body string) (func(string, func(string) error) error, *atomic.Int32, *atomic.Int32) {
	t.Helper()
	var requests, transfers atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests.Add(1)
		if r.Header.Get("Range") != "bytes=0-0" {
			transfers.Add(1)
		}
		w.Header().Set("ETag", `"download-fixture"`)
		http.ServeContent(w, r, "original", time.Time{}, strings.NewReader(body))
	}))
	t.Cleanup(server.Close)
	engine := dl.New(server.Client().Transport, dl.Options{MaxConns: 1})
	return func(dest string, publish func(string) error) error {
		return engine.Fetch(ctx, dl.Request{URL: server.URL, Dest: dest, Publish: publish}, nil)
	}, &requests, &transfers
}

func TestCoursewareDownloadPreservesParseAndFormerPathOnCacheHit(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	fetch, requests, _ := serveRangedDownload(t, ctx, coursewareDownloadBody)
	const file = "讲义.pdf"
	download := func(label string) {
		t.Helper()
		if err := l.DownloadCourseware(ctx, "one", file, label, fetch); err != nil {
			t.Fatal(err)
		}
	}
	download(file)
	beforeRequests := requests.Load()
	if beforeRequests == 0 {
		t.Fatal("initial download made no HTTP requests")
	}
	assets, err := l.Courseware(ctx, "one")
	if err != nil || len(assets) != 1 {
		t.Fatalf("published assets = %+v, %v", assets, err)
	}
	asset := assets[0]
	if changed, err := l.GenerateCourseware(ctx, asset, 1024, func(_, out string) (int, string, error) {
		return writeCoursewareFixture(out, originalParseText)
	}); err != nil || !changed {
		t.Fatalf("parse = %t, %v", changed, err)
	}
	source, err := l.ReadStudyCourseSource(ctx, "one", canvas.StudySourceRead{Source: canvas.StudyCourseSource{Path: asset.Path}})
	if err != nil {
		t.Fatal(err)
	}
	parsed, err := l.CoursewareAt(ctx, "one", asset.Path)
	if err != nil {
		t.Fatal(err)
	}
	allow := rejectMirrorCommit(t, l.Store.DB, "INSERT ON assets WHEN NEW.kind = 'courseware'")
	download("changed provider label.pdf")
	allow()
	cached, err := l.CoursewareAt(ctx, "one", asset.Path)
	if err != nil || !bytes.Equal(cached.Meta, parsed.Meta) || cached.CreatedAt != parsed.CreatedAt {
		t.Fatalf("cache hit changed registration: %+v, %v", cached, err)
	}
	batch, err := l.PreviewCourseFiles(ctx, "os", []courses.CourseFileEdit{{
		Op: "rename", Path: asset.Path, Name: "改名讲义.pdf", Version: vault.MaterialHash([]byte(coursewareDownloadBody)),
	}})
	if err != nil {
		t.Fatal(err)
	}
	if _, err := l.CommitCourseFileBatch(ctx, batch.ID, false); err != nil {
		t.Fatal(err)
	}
	download(file)
	if requests.Load() != beforeRequests {
		t.Fatalf("cache and alias retries contacted the source: %d → %d", beforeRequests, requests.Load())
	}
	if _, err := os.Stat(l.Abs(asset.Path)); !os.IsNotExist(err) {
		t.Fatalf("retry occupied the old address: %v", err)
	}
	// Rebuild the index from the same manifest used by sync.
	if err := l.Store.DeleteAssets(ctx, "one", "courseware"); err != nil {
		t.Fatal(err)
	}
	if _, err := l.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	resolved, err := l.ResolveStudyCourseSource(ctx, "one", canvas.StudySourceRead{Source: source})
	if err != nil || !strings.HasSuffix(resolved.Path, "/改名讲义.pdf") || resolved.Text != source.Text {
		t.Fatalf("original citation after retry and reindex = %+v, %v", resolved, err)
	}
	if err := os.WriteFile(l.Abs(resolved.Path), []byte("independent replacement"), 0o600); err != nil {
		t.Fatal(err)
	}
	download(file)
	if _, err := l.ReadStudyCourseSource(ctx, "one", canvas.StudySourceRead{Source: canvas.StudyCourseSource{Path: resolved.Path}}); !errors.Is(err, canvas.ErrCoursewareStale) {
		t.Fatalf("download registered stale parsed text against a new original: %v", err)
	}
}

func TestCoursewareDownloadRollbackPreservesPartAndCachedOriginal(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	fetch, requests, transfers := serveRangedDownload(t, ctx, coursewareDownloadBody)
	lec, err := l.Store.Lecture(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	dest := l.Abs(lec.Dir + "/courseware/讲义.pdf")
	manifest := l.Abs(lec.Dir + "/lecture.json")
	download := func() error { return l.DownloadCourseware(ctx, "one", "讲义.pdf", "讲义.pdf", fetch) }
	assertContent := func(file string, want []byte) {
		t.Helper()
		if got, err := os.ReadFile(file); err != nil || !bytes.Equal(got, want) {
			t.Fatalf("%s = %q, %v", file, got, err)
		}
	}
	previous, err := os.ReadFile(manifest)
	if err != nil {
		t.Fatal(err)
	}
	allow := rejectMirrorCommit(t, l.Store.DB, "INSERT ON assets WHEN NEW.kind = 'courseware'")
	requireMirrorCommitFailure(t, download())
	if _, err := os.Stat(dest); !os.IsNotExist(err) {
		t.Fatalf("failed registration left a visible original: %v", err)
	}
	assertContent(dest+".part", []byte(coursewareDownloadBody))
	assertContent(manifest, previous)
	if _, err := l.Store.CoursewareAt(ctx, "one", l.Rel(dest)); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("failed registration changed the index: %v", err)
	}
	beforeTransfers := transfers.Load()
	allow()
	if err := download(); err != nil {
		t.Fatal(err)
	}
	if beforeTransfers != 1 || transfers.Load() != beforeTransfers {
		t.Fatalf("completed partial was downloaded again: %d → %d", beforeTransfers, transfers.Load())
	}
	assertContent(dest, []byte(coursewareDownloadBody))
	if _, err := os.Stat(dest + ".part.json"); !os.IsNotExist(err) {
		t.Fatalf("successful resume left a checkpoint: %v", err)
	}
	published, err := os.ReadFile(manifest)
	if err != nil {
		t.Fatal(err)
	}
	if err := l.Store.DeleteAsset(ctx, "one", "courseware", l.Rel(dest)); err != nil {
		t.Fatal(err)
	}
	beforeRequests := requests.Load()
	allow = rejectMirrorCommit(t, l.Store.DB, "INSERT ON assets WHEN NEW.kind = 'courseware'")
	requireMirrorCommitFailure(t, download())
	assertContent(dest, []byte(coursewareDownloadBody))
	assertContent(manifest, published)
	if requests.Load() != beforeRequests || journals(t, l) != 0 {
		t.Fatal("cached registration retried transport or left a transaction behind")
	}
	allow()
	if err := download(); err != nil {
		t.Fatal(err)
	}
	if _, err := l.Store.CoursewareAt(ctx, "one", l.Rel(dest)); err != nil || requests.Load() != beforeRequests {
		t.Fatalf("cached registration retry did not recover locally: %v", err)
	}
}

func TestCoursewareDownloadReservesPathAndChecksItBeforePublishing(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	const name = "讲义.pdf"
	a, err := l.ImportCourseware(ctx, "one", name, strings.NewReader(coursewareDownloadBody), 1024)
	if err != nil {
		t.Fatal(err)
	}
	err = l.DownloadCourseware(ctx, "one", name, name, func(dest string, publish func(string) error) error {
		if err := os.WriteFile(dest+".part", []byte("completed transfer at former path"), 0o600); err != nil {
			return err
		}
		overlap := l.DownloadCourseware(ctx, "one", name, name, func(string, func(string) error) error {
			t.Fatal("a second download accessed the live checkpoint")
			return nil
		})
		if !errors.Is(overlap, canvas.ErrStudyConflict) {
			t.Fatalf("overlap = %v", overlap)
		}
		batch, err := l.PreviewCourseFiles(ctx, "os", []courses.CourseFileEdit{{
			Op: "rename", Path: a.Path, Name: "新讲义.pdf", Version: vault.MaterialHash([]byte(coursewareDownloadBody)),
		}})
		if err != nil {
			return err
		}
		if _, err := l.CommitCourseFileBatch(ctx, batch.ID, false); err != nil {
			return err
		}
		return publish(dest + ".part")
	})
	if !errors.Is(err, canvas.ErrStudyConflict) {
		t.Fatalf("moved destination accepted a late publication: %v", err)
	}
	if _, err := os.Stat(l.Abs(a.Path)); !os.IsNotExist(err) {
		t.Fatalf("old address was occupied: %v", err)
	}
	if b, err := os.ReadFile(l.Abs(a.Path) + ".part"); err != nil || string(b) != "completed transfer at former path" {
		t.Fatalf("interrupted download = %q, %v", b, err)
	}
	fetch, requests, _ := serveRangedDownload(t, ctx, coursewareDownloadBody)
	if err := l.DownloadCourseware(ctx, "one", name, name, fetch); err != nil || requests.Load() != 0 {
		t.Fatalf("retry did not reuse the moved original: %v, %d requests", err, requests.Load())
	}
}
