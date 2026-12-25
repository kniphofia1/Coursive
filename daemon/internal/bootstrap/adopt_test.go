package bootstrap

import (
	"errors"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/datasync"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
)

func TestJoinDrainsAndRecoversOriginal(t *testing.T) {
	for _, fail := range []bool{false, true} {
		name := "install"
		if fail {
			name = "rollback"
		}
		t.Run(name, func(t *testing.T) {
			parent := t.TempDir()
			root := filepath.Join(parent, "live")
			h := testHost(t, root)
			prior := h.status().LibraryID
			stage, err := os.MkdirTemp(parent, "stage")
			if err != nil {
				t.Fatal(err)
			}
			r, err := os.OpenRoot(stage)
			if err != nil {
				t.Fatal(err)
			}
			c, err := spaces.Initialize(r)
			r.Close()
			if err != nil {
				t.Fatal(err)
			}
			incoming := c.Snapshot().Format.LibraryID
			if err = h.adopt(datasync.Candidate{Root: stage, Automatic: true, Connect: func() error {
				if fail {
					return errors.New("fixture cannot save connection")
				}
				return nil
			}}); err != nil {
				t.Fatal(err)
			}
			state := waitStatus(t, h, "quiescing", 1)
			req := httptest.NewRequest(http.MethodPost, "/api/upgrade/"+state.Operation+"/quiesced", strings.NewReader(`{"ready":true}`))
			req.SetPathValue("id", state.Operation)
			w := httptest.NewRecorder()
			h.confirm(w, req)
			if w.Code != 200 {
				t.Fatal(w.Code)
			}
			now := waitStatus(t, h, "active", 2)
			backups, _ := filepath.Glob(root + ".before-join-*")
			if fail {
				if now.LibraryID != prior || now.Stage != "rolled_back" {
					t.Fatal(now)
				}
			} else if now.LibraryID != incoming || len(backups) != 1 {
				t.Fatal(now, len(backups))
			}
		})
	}
}
func TestJoinCrashBetweenMovesRestoresOriginal(t *testing.T) {
	root := filepath.Join(t.TempDir(), "library")
	if err := os.Mkdir(root+".before-join", 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(root+".before-join/preserved", []byte("ok"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := (&DaemonHost{root: root}).recoverJoin(); err != nil {
		t.Fatal(err)
	}
	if got, err := os.ReadFile(root + "/preserved"); err != nil || string(got) != "ok" {
		t.Fatal(err)
	}
}
