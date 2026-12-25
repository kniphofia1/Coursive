package server

import (
	"bytes"
	"context"
	"errors"
	"github.com/walkerkiller/coursive/daemon/internal/library"
	"github.com/walkerkiller/coursive/daemon/internal/sources"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func TestRecoveryPublishesOnlyCompleteRecordings(t *testing.T) {
	ctx, root := t.Context(), t.TempDir()
	st, err := store.Open(filepath.Join(root, "library.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	st.UpsertCourse(ctx, store.Course{ID: "c", Title: "fixture"})
	st.UpsertLectures(ctx, []store.Lecture{{ID: "l", CourseID: "c", Title: "part", DurationS: 120}})
	lib, err := library.Open(root, st)
	if err != nil {
		t.Fatal(err)
	}
	srv := &Server{St: st, Lib: lib}
	req := httptest.NewRequest("GET", "/", nil)
	data := []byte("\x00\x00\x00\x18ftypmp42recording")
	var progress int64
	recoverVideo := func(c context.Context, b []byte, n int64) error {
		return srv.publishRecording(c, "l", bytes.NewReader(b), n, func(done, total int64) { progress = done })
	}
	if recoverVideo(ctx, []byte("<html>not authorized</html>"), -1) == nil || recoverVideo(ctx, data, 500) == nil || srv.localVideoStream(req, "l") != nil {
		t.Fatal("invalid recording published")
	}
	stop, cancel := context.WithCancel(ctx)
	cancel()
	if err := recoverVideo(stop, data, -1); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	if err := recoverVideo(ctx, data, int64(len(data))); err != nil {
		t.Fatal(err)
	}
	if progress != int64(len(data)) || srv.localVideoStream(req, "l") == nil {
		t.Fatal("no playback after recovery")
	}
}
func TestRecoveryRejectsCancelledReader(t *testing.T) {
	f, err := os.CreateTemp(t.TempDir(), "video")
	if err != nil {
		t.Fatal(err)
	}
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	if err := writeRecording(ctx, f, bytes.NewBufferString("....ftypmp42demo"), -1, func(int64, int64) { cancel() }); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
}

func TestRecoveryExplainsProviderFailuresWithoutLeakingDetails(t *testing.T) {
	for _, tc := range []struct {
		kind  string
		delay int
		want  string
	}{
		{sources.KindRateLimited, 60, "60 秒"},
		{sources.KindRateLimited, -1, "稍后"},
		{sources.KindAuthRequired, 0, "登录"},
		{sources.KindUnavailable, 0, "本机视频"},
	} {
		got := recoveryFailure(&sources.Error{Kind: tc.kind, RetryAfterSec: tc.delay, Message: "untrusted provider detail"})
		if strings.Contains(got, "untrusted") || !strings.Contains(got, tc.want) {
			t.Fatal(tc, got)
		}
	}
}
