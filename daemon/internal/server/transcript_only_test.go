package server

import (
	"context"
	"encoding/json"

	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestPortableTranscriptWithSourceNeedsNoVideo(t *testing.T) {
	s, call := scheduleFixture(t)
	seedCourse(t, s, "local-study", "Study")
	if err := s.St.UpsertLectures(t.Context(), []store.Lecture{{ID: "day", CourseID: "local-study", Title: "Lesson", URL: "https://example.org/watch?lesson=1"}}); err != nil {
		t.Fatal(err)
	}
	_, lec, _, err := s.Lib.EnsureLecture(t.Context(), "day")
	if err != nil {
		t.Fatal(err)
	}
	putFolderIntegration(t, s.Lib.Root, lec.Dir+"/transcript.srt", "1\n00:00:04,000 --> 00:00:06,000\nA cited sentence\n")
	if _, err := s.Lib.Reindex(context.Background()); err != nil {
		t.Fatal(err)
	}
	segments, err := s.St.Segments(context.Background(), "day", 0, 0)
	if err != nil || len(segments) != 1 || segments[0].StartMs != 4000 {
		t.Fatal(segments, err)
	}
	res := call("GET", "/api/lectures/day/media", "")
	var media struct {
		TranscriptOnly bool   `json:"transcript_only"`
		Source         string `json:"source_url"`
		Streams        []playStream
	}
	if err := json.Unmarshal(res.Body.Bytes(), &media); res.Code != 200 || err != nil || !media.TranscriptOnly || media.Source != "https://example.org/watch?lesson=1" || len(media.Streams) != 0 {
		t.Fatal(res.Code, res.Body, err)
	}
	for _, address := range []string{"javascript:alert(1)", "file:///missing", "https://user:pass@example.org/lecture", "https:///watch", "https://@example.org/watch"} {
		lec, err := s.St.Lecture(t.Context(), "day")
		if err != nil {
			t.Fatal(err)
		}
		lec.URL = address
		if err := s.St.UpsertLectures(t.Context(), []store.Lecture{lec}); err != nil {
			t.Fatal(err)
		}
		w := call("GET", "/api/lectures/day/media", "")
		media.Source = "sentinel"
		if err := json.Unmarshal(w.Body.Bytes(), &media); w.Code != 200 || err != nil || !media.TranscriptOnly || media.Source != "" {
			t.Fatalf("source %q: %d %s %v", address, w.Code, w.Body, err)
		}
	}
}
