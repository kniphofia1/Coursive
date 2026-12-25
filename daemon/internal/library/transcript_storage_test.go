package library

import (
	"context"
	"encoding/json"
	"os"
	"reflect"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

func TestTranscriptCommitFailureRestoresFilesAndIndex(t *testing.T) {
	for _, operation := range []string{"replace", "delete"} {
		t.Run(operation, func(t *testing.T) {
			l, original := reviewFixture(t)
			ctx := context.Background()
			lec, err := l.Store.Lecture(ctx, "one")
			if err != nil {
				t.Fatal(err)
			}
			files := []string{l.Abs(lec.Dir + "/transcript.srt"), l.Abs(lec.Dir + "/transcript.md"), l.Abs(lec.Dir + "/lecture.json")}
			read := func(path string) string {
				t.Helper()
				raw, err := os.ReadFile(path)
				if err != nil {
					t.Fatal(err)
				}
				return string(raw)
			}
			before := make([]string, len(files))
			for i, path := range files {
				before[i] = read(path)
			}
			assets, err := l.Store.Assets(ctx, lec.ID)
			if err != nil || len(assets) != 1 || assets[0].Kind != "transcript" {
				t.Fatalf("missing original asset: %+v, %v", assets, err)
			}
			trigger := "DELETE ON segments"
			if operation == "replace" {
				trigger = "INSERT ON assets WHEN NEW.kind = 'transcript'"
			}
			allow := rejectMirrorCommit(t, l.Store.DB, trigger)
			replacement := []store.Segment{{Idx: 0, StartMs: 2750, EndMs: 5420, Text: "替换后的转写句子"}}
			change := func() error {
				if operation == "replace" {
					return l.SaveTranscript(ctx, lec.ID, replacement, "test")
				}
				_, err := l.RemoveAsset(ctx, lec.ID, "transcript")
				return err
			}
			requireMirrorCommitFailure(t, change())
			for i, path := range files {
				if got := read(path); got != before[i] {
					t.Errorf("original artifact changed: %q", path)
				}
			}
			if got, err := l.Store.Segments(ctx, lec.ID, 0, 0); err != nil || !reflect.DeepEqual(got, original) {
				t.Errorf("previous segments changed: %+v, %v", got, err)
			}
			if got, err := l.Store.Assets(ctx, lec.ID); err != nil || !reflect.DeepEqual(got, assets) {
				t.Errorf("previous asset changed: %+v, %v", got, err)
			}
			if hits, err := l.Store.Search(ctx, "页表缓冲", "os", 10); err != nil || len(hits) == 0 {
				t.Errorf("previous text vanished from search: %+v, %v", hits, err)
			}
			if n := journals(t, l); n != 0 {
				t.Errorf("rollback left %d journals", n)
			}
			allow()
			if err := change(); err != nil {
				t.Fatal(err)
			}
			if _, err := l.Reindex(ctx); err != nil {
				t.Fatal(err)
			}
			got, err := l.Store.Segments(ctx, lec.ID, 0, 0)
			if err != nil {
				t.Fatal(err)
			}
			if operation == "replace" && !reflect.DeepEqual(got, replacement) {
				t.Fatalf("saved source does not match the rebuilt index: %+v", got)
			}
			indexedAssets, err := l.Store.Assets(ctx, lec.ID)
			if err != nil {
				t.Fatal(err)
			}
			if operation == "delete" {
				if len(got) != 0 || len(indexedAssets) != 0 {
					t.Fatalf("removed transcript reappeared: %+v %+v", got, indexedAssets)
				}
			} else if srt, err := os.Stat(files[0]); err != nil || len(indexedAssets) != 1 || indexedAssets[0].Bytes != srt.Size() {
				t.Fatalf("transcript asset size differs from published SRT: %+v, %v", indexedAssets, err)
			}
		})
	}
}

func TestTranscriptSaveRestoresSRTWhenMarkdownCannotBeWritten(t *testing.T) {
	l, original := reviewFixture(t)
	ctx := context.Background()
	lec, err := l.Store.Lecture(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	srt, md := l.Abs(lec.Dir+"/transcript.srt"), l.Abs(lec.Dir+"/transcript.md")
	before, err := os.ReadFile(srt)
	if err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(md); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(md, 0700); err != nil {
		t.Fatal(err)
	}
	updated := []store.Segment{{StartMs: 0, EndMs: 1200, Text: "新转写"}}
	if err := l.SaveTranscript(ctx, lec.ID, updated, "test"); err == nil {
		t.Fatal("reported success despite a blocked Markdown file")
	}
	after, err := os.ReadFile(srt)
	if err != nil || string(after) != string(before) {
		t.Errorf("SRT was changed: %q, %v", after, err)
	}
	if got, err := l.Store.Segments(ctx, lec.ID, 0, 0); err != nil || !reflect.DeepEqual(got, original) {
		t.Errorf("previous segments changed: %+v, %v", got, err)
	}
}

func TestTranscriptEditLeavesFilesAndIndexIntactWhenManifestIsDamaged(t *testing.T) {
	for _, op := range []string{"replace", "delete"} {
		t.Run(op, func(t *testing.T) {
			l, original := reviewFixture(t)
			ctx := t.Context()
			lec, err := l.Store.Lecture(ctx, "one")
			if err != nil {
				t.Fatal(err)
			}
			manifest := l.Abs(lec.Dir + "/lecture.json")
			const damaged = `{"id":`
			if err := os.WriteFile(manifest, []byte(damaged), 0600); err != nil {
				t.Fatal(err)
			}
			read := func(name string) string {
				t.Helper()
				raw, err := os.ReadFile(l.Abs(lec.Dir + "/" + name))
				if err != nil {
					t.Fatal(err)
				}
				return string(raw)
			}
			srt, md := read("transcript.srt"), read("transcript.md")
			if op == "replace" {
				err = l.SaveTranscript(ctx, lec.ID, []store.Segment{{StartMs: 900, EndMs: 1000, Text: "replacement"}}, "fixture")
			} else {
				_, err = l.RemoveAsset(ctx, lec.ID, "transcript")
			}
			if err == nil {
				t.Fatal("reported success with a damaged lecture manifest")
			}
			if read("transcript.srt") != srt || read("transcript.md") != md || read("lecture.json") != damaged {
				t.Fatal("failed edit changed bytes")
			}
			if got, err := l.Store.Segments(ctx, lec.ID, 0, 0); err != nil || !reflect.DeepEqual(got, original) {
				t.Fatalf("failed edit changed segments: %+v %v", got, err)
			}
		})
	}
}

func TestReindexWaitsForCompleteTranscriptAndConfirmedWithdrawal(t *testing.T) {
	l, original := reviewFixture(t)
	ctx := t.Context()
	lec, err := l.Store.Lecture(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	srt := l.Abs(lec.Dir + "/" + courses.TranscriptSRT)
	raw, err := os.ReadFile(srt)
	if err != nil {
		t.Fatal(err)
	}
	first, _, _ := strings.Cut(string(raw), "\n\n")
	if len(courses.ParseSRT(first)) != 1 || len(original) < 2 {
		t.Fatal("fixture did not produce a valid but incomplete subtitle file")
	}
	if err := os.WriteFile(srt, []byte(first+"\n\n"), 0600); err != nil {
		t.Fatal(err)
	}
	check := func(want []store.Segment) {
		t.Helper()
		if _, err := l.Reindex(ctx); err != nil {
			t.Fatal(err)
		}
		got, err := l.Store.Segments(ctx, lec.ID, 0, 0)
		if err != nil || (len(want) == 0 && len(got) != 0) || (len(want) > 0 && !reflect.DeepEqual(got, want)) {
			t.Fatalf("indexed transcript = %+v, %v", got, err)
		}
	}
	check(original)
	if err := os.Remove(srt); err != nil {
		t.Fatal(err)
	}
	check(original) // The declared SRT has not arrived.
	manifest := l.Abs(lec.Dir + "/lecture.json")
	portable, err := os.ReadFile(manifest)
	if err != nil {
		t.Fatal(err)
	}
	var fields map[string]json.RawMessage
	if err := json.Unmarshal(portable, &fields); err != nil {
		t.Fatal(err)
	}
	fields["files"] = json.RawMessage("[]")
	if err := vault.WriteJSON(manifest, fields); err != nil {
		t.Fatal(err)
	}
	check(original) // Markdown has not been withdrawn yet.
	if err := l.Store.DeleteAssets(ctx, lec.ID, "transcript"); err != nil {
		t.Fatal(err)
	}
	if err := os.Remove(l.Abs(lec.Dir + "/" + courses.TranscriptMarkdown)); err != nil {
		t.Fatal(err)
	}
	check(nil) // Older segment-only indexes also retire.
}
