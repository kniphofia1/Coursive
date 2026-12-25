package server

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
)

// These routes are private to the supervised host. Only a logical session ID
// crosses this boundary. The catalog chooses the on-disk path and owner.
func (s *Server) assistantHistory(w http.ResponseWriter, r *http.Request) (any, error) {
	id := r.PathValue("session")
	root, err := os.OpenRoot(s.Lib.Root)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	g := s.Lib.Native.Snapshot()
	if r.Method == http.MethodGet {
		if id == "" {
			return g.AssistantList(root)
		}
		log, e := g.Assistant(root, id)
		if errors.Is(e, os.ErrNotExist) {
			return nil, apiError{404, "会话不存在"}
		}
		return log, e
	}
	var change struct {
		Revision string `json:"revision"`
		Course   string `json:"courseId"`
		Log      string `json:"log"`
	}
	var raw []byte
	if r.Method == http.MethodPut {
		decoder := json.NewDecoder(http.MaxBytesReader(w, r.Body, 2*spaces.AssistantLimit))
		if decoder.Decode(&change) != nil || decoder.Decode(new(any)) != io.EOF || change.Log == "" || len(change.Log) > spaces.AssistantLimit {
			return nil, badRequest("会话内容无效")
		}
		raw = []byte(change.Log)
	} else {
		change.Revision = r.URL.Query().Get("revision")
		if change.Revision == "" {
			return nil, badRequest("缺少会话版本")
		}
	}
	var revision string
	err = s.Data.WaitForLibraryWrite(r.Context(), func() error {
		var e error
		revision, e = s.Lib.Native.ChangeAssistant(root, id, change.Course, change.Revision, raw)
		return e
	})
	switch {
	case errors.Is(err, spaces.ErrStaleConversation):
		return nil, apiError{409, "会话已变化，请刷新后重试"}
	case errors.Is(err, spaces.ErrGraph):
		return nil, badRequest("会话内容或归属无效")
	case err != nil:
		return nil, dataErr(err)
	}
	if s.Ctx != nil {
		s.Data.Soon(s.Ctx)
	}
	return map[string]string{"revision": revision}, nil
}
