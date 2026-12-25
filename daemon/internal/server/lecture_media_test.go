package server

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestInvalidSlideURLReturnsUpstreamFailure(t *testing.T) {
	s := folderIntegratedServer(t, t.TempDir())
	seedCourse(t, s, "pilot", "Pilot")
	seedLecture(t, s, "pilot", "one", "One")
	if _, err := s.Lib.Reindex(s.Ctx); err != nil {
		t.Fatal(err)
	}
	if err := s.St.SeedRemoteSlides(s.Ctx, "one", []store.Slide{{Idx: 1, RemoteURL: "https://example.test/%?fixture=private"}}); err != nil {
		t.Fatal(err)
	}
	s.slideHeaders.Store("one", map[string]map[string]string{})
	req := httptest.NewRequest(http.MethodGet, "/test/slide", nil)
	req.SetPathValue("id", "one")
	req.SetPathValue("idx", "1")
	out := httptest.NewRecorder()
	s.slideImage(out, req)
	if out.Code != http.StatusBadGateway || strings.Contains(out.Body.String(), "private") {
		t.Fatalf("invalid source: %d %s", out.Code, out.Body.String())
	}
}
