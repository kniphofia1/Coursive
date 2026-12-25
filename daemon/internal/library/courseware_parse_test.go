package library

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

const originalParseText = "Virtual addressing selects the page table entry"

const parseSecondLine = "A page table entry maps the address to a frame"

func writeCoursewareFixture(out, heading string) (int, string, error) {
	if err := os.MkdirAll(out, 0o700); err != nil {
		return 0, "", err
	}
	if err := os.WriteFile(filepath.Join(out, "full.md"), []byte(heading+"\n\n"+parseSecondLine), 0o600); err != nil {
		return 0, "", err
	}
	pages := canvas.PageIndex{{Type: "text", Text: heading, Page: 2}, {Type: "text", Text: parseSecondLine, Page: 2}}
	raw, err := json.Marshal(pages)
	if err != nil {
		return 0, "", err
	}
	return 3, "fixture", os.WriteFile(filepath.Join(out, "content_list.json"), raw, 0o600)
}

func publishCoursewareFixture(t *testing.T, l *Library, a store.Asset, pages int, files map[string]string) string {
	t.Helper()
	ctx := t.Context()
	changed, err := l.GenerateCourseware(ctx, a, 200<<20, func(_, out string) (int, string, error) {
		if err := os.Mkdir(out, 0o700); err != nil {
			return 0, "", err
		}
		for name, body := range files {
			if err := os.WriteFile(filepath.Join(out, name), []byte(body), 0o600); err != nil {
				return 0, "", err
			}
		}
		return pages, "fixture", nil
	})
	if err != nil || !changed {
		t.Fatalf("publish parse = %t, %v", changed, err)
	}
	current, err := l.CoursewareAt(ctx, a.LectureID, a.Path)
	if err != nil {
		t.Fatal(err)
	}
	return canvas.CoursewareInfo(current).Parse.MD
}

func TestParsedCoursewareChecksOriginalAndSearchesOnlyActiveVersion(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	a, err := l.ImportCourseware(ctx, "one", "课件.pdf", strings.NewReader("original A"), 1024)
	if err != nil {
		t.Fatal(err)
	}
	generate := func(want, heading string) {
		t.Helper()
		changed, err := l.GenerateCourseware(ctx, a, 1024, func(file, out string) (int, string, error) {
			t.Helper()
			if b, err := os.ReadFile(file); err != nil || string(b) != want || filepath.Base(file) != "课件.pdf" || file == l.Abs(a.Path) {
				t.Fatalf("parser input = %q, %q, %v", file, b, err)
			}
			return writeCoursewareFixture(out, heading)
		})
		if err != nil || !changed {
			t.Fatalf("publish = %t, %v", changed, err)
		}
	}
	generate("original A", originalParseText)
	stored, err := l.CoursewareAt(ctx, "one", a.Path)
	if err != nil {
		t.Fatal(err)
	}
	previous := canvas.CoursewareInfo(stored)
	if previous.ParseInput != vault.MaterialHash([]byte("original A")) || previous.Parse == nil {
		t.Fatalf("published metadata = %+v", previous)
	}
	q := canvas.StudySourceRead{Source: canvas.StudyCourseSource{Path: a.Path}}
	prior, err := l.ReadStudyCourseSource(ctx, "one", q)
	if err != nil || !strings.Contains(prior.Text, originalParseText) {
		t.Fatalf("published source = %+v, %v", prior, err)
	}
	if got, err := l.DisplayedPDFPage(ctx, "one", originalParseText+"\n"+parseSecondLine); err != nil || got == nil || got.Revision != previous.ParseInput {
		t.Fatalf("published snapshot = %+v, %v", got, err)
	}

	input := l.Abs(a.Path)
	info, err := os.Stat(input)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(input, []byte("original B"), 0o600); err != nil {
		t.Fatal(err)
	}
	if err := os.Chtimes(input, info.ModTime(), info.ModTime()); err != nil {
		t.Fatal(err)
	}
	if _, err := l.ReadStudyCourseSource(ctx, "one", q); !errors.Is(err, canvas.ErrCoursewareStale) {
		t.Fatalf("fresh citation to old text was accepted: %v", err)
	}
	if _, err := l.ResolveStudyCourseSource(ctx, "one", canvas.StudySourceRead{Source: prior}); !errors.Is(err, canvas.ErrCoursewareStale) {
		t.Fatalf("stale source resolved: %v", err)
	}
	if got, err := l.DisplayedPDFPage(ctx, "one", originalParseText+"\n"+parseSecondLine); err != nil || got != nil {
		t.Fatalf("stale snapshot = %+v, %v", got, err)
	}
	if hits, err := l.SearchCourseware(ctx, []string{"one"}, "virtual addressing", 10); err != nil || len(hits) != 0 {
		t.Fatalf("stale search = %+v, %v", hits, err)
	}
	if pending, err := l.CoursewareNeedingParse(ctx, "one"); err != nil || len(pending) != 1 {
		t.Fatalf("stale parse was not eligible for retry: %+v, %v", pending, err)
	}
	generate("original B", "Cache locality is the subject of the revised material")
	if hits, err := l.SearchCourseware(ctx, []string{"one"}, "cache locality", 10); err != nil || len(hits) != 1 || hits[0].Page != 3 {
		t.Fatalf("new search = %+v, %v", hits, err)
	}
	if hits, err := l.SearchCourseware(ctx, []string{"one"}, "virtual addressing", 10); err != nil || len(hits) != 0 {
		t.Fatalf("historical version interfered with search: %+v, %v", hits, err)
	}
	if b, err := os.ReadFile(l.Abs(previous.Parse.MD)); err != nil || !strings.Contains(string(b), originalParseText) {
		t.Fatalf("historical file = %q, %v", b, err)
	}
}

func TestLegacyCoursewareCannotEstablishCurrentEvidence(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	a, err := l.ImportCourseware(ctx, "one", "课件.pdf", strings.NewReader("revised original"), 1024)
	if err != nil {
		t.Fatal(err)
	}
	dir := canvas.ParsedDir(a.Path)
	if _, _, err := writeCoursewareFixture(l.Abs(dir), originalParseText); err != nil {
		t.Fatal(err)
	}
	legacy := dir + "/full.md"
	if err := l.SetParse(ctx, a, &canvas.ParseInfo{State: "done", MD: legacy, Pages: 3}); err != nil {
		t.Fatal(err)
	}

	if page, err := l.DisplayedPDFPage(ctx, "one", originalParseText+"\n"+parseSecondLine); err != nil || page != nil {
		t.Errorf("an old parse established a page in a different original: %+v, %v", page, err)
	}
	if hits, err := l.SearchCourseware(ctx, []string{"one"}, "virtual addressing", 10); err != nil || len(hits) != 0 {
		t.Errorf("search presented historical text as current: %+v, %v", hits, err)
	}
	request := canvas.StudySourceRead{Source: canvas.StudyCourseSource{Path: a.Path}}
	if source, err := l.ReadStudyCourseSource(ctx, "one", request); err != nil || source.Fingerprint != "" || source.Text != "" || source.Page != 0 {
		t.Errorf("canvas accepted historical evidence: %+v, %v", source, err)
	}
	raw, err := os.ReadFile(l.Abs(legacy))
	if err != nil || !strings.Contains(string(raw), originalParseText) {
		t.Fatalf("historical Markdown: %q, %v", raw, err)
	}
}

func TestAbortedCoursewareParseLeavesNoPublishedGeneration(t *testing.T) {
	for _, failure := range []string{"original changed", "cancel", "commit"} {
		t.Run(failure, func(t *testing.T) {
			l, _ := reviewFixture(t)
			ctx, cancel := context.WithCancel(t.Context())
			defer cancel()
			a, err := l.ImportCourseware(ctx, "one", "课件.pdf", strings.NewReader("original A"), 1024)
			if err != nil {
				t.Fatal(err)
			}
			lecture, err := l.Store.Lecture(ctx, "one")
			if err != nil {
				t.Fatal(err)
			}
			manifest := l.Abs(lecture.Dir + "/lecture.json")
			previous, err := os.ReadFile(manifest)
			if err != nil {
				t.Fatal(err)
			}
			if failure == "commit" {
				allow := rejectMirrorCommit(t, l.Store.DB, "INSERT ON assets WHEN NEW.kind = 'courseware'")
				t.Cleanup(allow)
			}
			changed, err := l.GenerateCourseware(ctx, a, 1024, func(file, out string) (int, string, error) {
				if failure == "original changed" {
					if err := os.WriteFile(l.Abs(a.Path), []byte("original B"), 0o600); err != nil {
						t.Fatal(err)
					}
					if b, err := os.ReadFile(file); err != nil || string(b) != "original A" {
						t.Fatalf("snapshot changed with original: %q, %v", b, err)
					}
				}
				if failure == "cancel" {
					cancel()
				}
				return writeCoursewareFixture(out, originalParseText)
			})
			if changed {
				t.Fatal("aborted parse reported a change")
			}
			switch failure {
			case "commit":
				requireMirrorCommitFailure(t, err)
			case "cancel":
				if !errors.Is(err, context.Canceled) {
					t.Fatalf("cancel = %v", err)
				}
			default:
				if !errors.Is(err, canvas.ErrCoursewareStale) {
					t.Fatalf("replacement = %v", err)
				}
			}
			if b, err := os.ReadFile(manifest); err != nil || !bytes.Equal(b, previous) {
				t.Fatalf("aborted publish changed manifest: %v", err)
			}
			if contents, err := os.ReadDir(l.Abs(canvas.ParsedDir(a.Path))); !errors.Is(err, os.ErrNotExist) && (err != nil || len(contents) != 0) {
				t.Fatalf("aborted published directory = %+v, %v", contents, err)
			}
			dir := filepath.Dir(l.Abs(a.Path))
			if matches, err := filepath.Glob(filepath.Join(dir, ".parse-*.tmp")); err != nil || len(matches) != 0 || journals(t, l) != 0 {
				t.Fatalf("aborted stage was retained: %+v, %v", matches, err)
			}
		})
	}
}
