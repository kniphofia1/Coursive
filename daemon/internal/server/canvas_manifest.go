package server

import (
	"errors"
	"net/http"
	"strconv"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/datasync"
)

func (s *Server) canvasManifest(_ http.ResponseWriter, r *http.Request) (any, error) {
	q := r.URL.Query()
	var v *board.ManifestViewport
	if q.Has("x") || q.Has("y") || q.Has("w") || q.Has("h") {
		v = &board.ManifestViewport{}
		for name, field := range map[string]*float64{"x": &v.X, "y": &v.Y, "w": &v.W, "h": &v.H} {
			n, err := strconv.ParseFloat(q.Get(name), 64)
			if err != nil {
				return nil, badRequest("画布视口无效")
			}
			*field = n
		}
	}
	limit := board.DefaultManifestBytes
	if q.Has("max_bytes") {
		n, err := strconv.Atoi(q.Get("max_bytes"))
		if err != nil {
			return nil, badRequest("画布清单上限无效")
		}
		limit = n
	}
	out, err := s.Lib.Boards.CanvasManifest(r.Context(), r.PathValue("id"), v, limit)
	return out, studyError(err)
}

func (s *Server) canvasSessions(_ http.ResponseWriter, r *http.Request) (any, error) {
	id := r.PathValue("id")
	canvas, err := s.Lib.Boards.CanvasSummaryOf(r.Context(), id)
	if err != nil {
		return nil, studyError(err)
	}
	if r.Method == http.MethodGet {
		ids, err := s.Data.CanvasSessions(id)
		return map[string]any{"sessions": ids}, dataErr(err)
	}
	session := r.PathValue("session")
	if !validSessionID(session) {
		return nil, badRequest("会话标识无效")
	}
	for _, chat := range s.Lib.Native.Snapshot().Conversations {
		if chat.Kind == "assistant" && chat.ID == session && chat.CanvasID != id {
			return nil, apiError{409, datasync.ErrSessionOwner.Error()}
		}
	}
	course := ""
	if len(canvas.PackIDs) > 0 {
		course = canvas.PackIDs[0]
	}
	err = s.Data.BindCanvasSession(r.Context(), id, course, session)
	if errors.Is(err, datasync.ErrSessionOwner) {
		return nil, apiError{409, err.Error()}
	}
	return ok(), dataErr(err)
}
