package server

import (
	"errors"
	"io"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestVideoRecoveryRoutes(t *testing.T) {
	s := folderIntegratedServer(t, t.TempDir())
	reg, put := linkProviderFixture(t)
	put("video", "enabled")
	ctx := t.Context()
	s.Sources, s.Ctx, s.Data = reg, ctx, nil
	if err := s.St.UpsertCourse(ctx, store.Course{ID: "local-demo", Title: "Course"}); err != nil {
		t.Fatal(err)
	}
	if err := s.St.UpsertLectures(ctx, []store.Lecture{{ID: "recording", CourseID: "local-demo", Title: "Clip", URL: "https://media.example/demo"}}); err != nil {
		t.Fatal(err)
	}
	board, err := s.Lib.CreateCanvas(ctx, "Video", nil)
	if err != nil {
		t.Fatal(err)
	}
	doc, err := s.Lib.NotebookCanvas(ctx, board.ID, nil)
	if err != nil {
		t.Fatal(err)
	}
	ref := &canvas.MediaRef{Kind: "provider", Provider: "demo/main", ID: "demo.1"}
	doc.Objects = append(doc.Objects, canvas.StudyObject{ID: "online", MediaRef: ref, Type: "video", Layer: doc.Layers[0].ID, W: 500, H: 360})
	if _, err = s.Lib.NotebookCanvas(ctx, board.ID, &doc); err != nil {
		t.Fatal(err)
	}
	const data = "\x00\x00\x00\x18ftypmp42deterministic-video"
	saved := http.DefaultTransport
	t.Cleanup(func() {
		s.WaitStudyMedia()
		http.DefaultTransport = saved
	})
	// Block the first request until DELETE reaches the upstream transport.
	started := make(chan struct{})
	block := true
	http.DefaultTransport = replayTransport(func(req *http.Request) (*http.Response, error) {
		if req.URL.String() != "https://media.example/video" || req.Header.Get("Authorization") != "" {
			return nil, errors.New("unexpected upstream request")
		}
		if block {
			close(started)
			<-req.Context().Done()
			return nil, req.Context().Err()
		}
		return &http.Response{StatusCode: 200, Header: http.Header{"Content-Type": {"video/mp4"}}, ContentLength: int64(len(data)), Body: io.NopCloser(strings.NewReader(data))}, nil
	})
	start := func(path string, body map[string]string) string {
		t.Helper()
		var job struct{ ID string }
		homeJSON(t, s, "POST", path, body, &job)
		if job.ID == "" {
			t.Fatal("missing recovery job")
		}
		return "/api/video-recovery/" + job.ID
	}
	verify := func(path string) {
		t.Helper()
		s.WaitStudyMedia()
		var job struct {
			State, Message string
			Progress       struct{ Done, Total int }
		}
		homeJSON(t, s, "GET", path, nil, &job)
		if job.State != "done" || job.Progress.Done != len(data) || job.Progress.Total != len(data) {
			t.Fatalf("recovery: %+v", job)
		}
	}
	card := "/api/canvases/" + board.ID
	homeRequest(t, s, "GET", card+"/media-file/online", nil, 404)
	body := map[string]string{"action": "restore", "object_id": "online"}
	task := start(card+"/media-binding", body)
	select {
	case <-started:
	case <-time.After(10 * time.Second):
		t.Fatal("source did not start downloading")
	}
	var cancelled struct{ State string }
	homeJSON(t, s, "DELETE", task, nil, &cancelled)
	if cancelled.State != "cancelled" {
		t.Fatalf("unexpected state %q", cancelled.State)
	}
	s.WaitStudyMedia()
	homeRequest(t, s, "GET", card+"/media-file/online", nil, 404)
	block = false
	verify(start(card+"/media-binding", body))
	if homeRequest(t, s, "GET", card+"/media-file/online", nil, 200).Body.String() != data {
		t.Fatal("wrong card recording")
	}
	const lecture = "/api/lectures/recording"
	var before struct {
		TranscriptOnly bool `json:"transcript_only"`
	}
	homeJSON(t, s, "GET", lecture+"/media", nil, &before)
	if !before.TranscriptOnly {
		t.Fatal("expected transcript-only playback")
	}
	verify(start(lecture+"/restore-video", map[string]string{"action": "restore"}))
	var after struct{ Streams []playStream }
	homeJSON(t, s, "GET", lecture+"/media", nil, &after)
	if len(after.Streams) != 1 || after.Streams[0].ID != "local" {
		t.Fatal("missing local recording")
	}
	if homeRequest(t, s, "GET", after.Streams[0].URL, nil, 200).Body.String() != data {
		t.Fatal("wrong lecture recording")
	}
}
