package server

import (
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// The descriptor is local to this installation, outside the synced library.
// Its credential can only open a session on this view. It cannot call a tool.
type deskFocus struct {
	view, kind, id, epoch string
	secret                [32]byte
	until                 time.Time
}

func (s *Server) deskFocus(w http.ResponseWriter, r *http.Request) (any, error) {
	view, kind, id, action := r.PathValue("view"), r.PathValue("kind"), r.PathValue("id"), r.PathValue("action")
	if _, err := hex.DecodeString(view); err != nil || len(view) != 32 {
		return nil, badRequest("无效的画布窗口")
	}
	ctx, err := deskCtx(r.Context(), kind, id)
	if err != nil {
		return nil, err
	}
	var q struct {
		Viewport []float64 `json:"viewport"`
	}
	if r.ContentLength != 0 {
		if err := deskBody(w, r, &q); err != nil {
			return nil, err
		}
		if q.Viewport != nil && !validDeskRect(q.Viewport) {
			return nil, badRequest("无效的画布视口")
		}
	}
	if action == "open" {
		defer s.finishBridgeNavigation()
	}
	s.desk.mu.Lock()
	defer s.desk.mu.Unlock()
	f := &s.desk.focus
	matches := f.view == view && f.kind == kind && f.id == id
	until := time.Now().Add(45 * time.Second)
	switch action {
	case "close":
		if !matches {
			return map[string]bool{"ok": true}, nil
		}

		*f = deskFocus{}
		// The cleared focus revokes the descriptor even when cleanup fails.
		_ = os.Remove(s.DeskPairFile)
	case "renew":
		if !matches || !time.Now().Before(f.until) {
			return nil, apiError{409, "画布已切换"}
		}
		f.until = until
	case "open":
		if matches && time.Now().Before(f.until) {
			f.until = until
			break
		}
		if s.DeskPairFile == "" {
			return nil, apiError{503, "外部画布接口未启用"}
		}
		if _, err = s.Lib.Boards.StudyCanvas(ctx, id); err != nil {
			return nil, studyError(err)
		}
		key := rand.Text()
		if err = writeDeskPair(s.DeskPairFile, s.DeskOrigin, key); err != nil {
			return nil, err
		}
		*f = deskFocus{view: view, epoch: rand.Text(), kind: kind, id: id, secret: sha256.Sum256([]byte(key)), until: until}
	default:
		return nil, badRequest("未知的画布窗口操作")
	}
	if q.Viewport != nil {
		if err := s.St.SaveDeskViewport(ctx, s.canvasForDesk(kind, id), store.DeskViewport(q.Viewport)); err != nil {
			return nil, err
		}
	}
	return map[string]bool{"ok": true}, nil
}
func writeDeskPair(file, origin, key string) error {
	tmp, err := os.CreateTemp(filepath.Dir(file), ".desk-pair-")
	if err != nil {
		return err
	}
	defer os.Remove(tmp.Name())
	err = json.NewEncoder(tmp).Encode(map[string]string{"url": origin, "pair": key})
	closeErr := tmp.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(tmp.Name(), file)
}
func (s *Server) attachDesk(w http.ResponseWriter, r *http.Request) {
	key, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	s.desk.mu.Lock()
	defer s.desk.mu.Unlock()
	f := s.desk.focus
	hash := sha256.Sum256([]byte(key))
	if !ok || f.view == "" || !time.Now().Before(f.until) || subtle.ConstantTimeCompare(hash[:], f.secret[:]) != 1 {
		writeErr(w, apiError{401, "请在 Coursive 中打开要操作的画布"})
		return
	}
	grant, err := s.issueDeskGrant(w, deskGrant{Kind: f.kind, ID: f.id, View: f.epoch})
	if err != nil {
		writeErr(w, err)
		return
	}
	writeJSON(w, 200, grant)
}
