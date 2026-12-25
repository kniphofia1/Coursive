package server

import (
	"errors"
	"net/http/httptest"
	"strings"
	"testing"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
)

func TestMalformedDeskTargetDoesNotFallBackToFocus(t *testing.T) {
	f := newAppFixture(t)
	f.policy("full")
	for _, raw := range []string{`{"course_id":42}`, `{"lecture_id":[]}`} {
		req := httptest.NewRequest("POST", "/", strings.NewReader(raw))
		req.SetPathValue("tool", "list_quizzes")
		f.server.bridge.mu.Lock()
		_, err := f.server.resolveDeskTarget(httptest.NewRecorder(), req, appGrant{})
		f.server.bridge.mu.Unlock()
		if !errors.Is(err, board.ErrStudyInvalid) {
			t.Errorf("malformed target %s entered authorization fallback: %v", raw, err)
		}
	}
}
