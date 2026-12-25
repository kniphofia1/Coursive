package server

import (
	"errors"
	"net/http"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
)

func (s *Server) spaces(_ http.ResponseWriter, r *http.Request) (any, error) {
	var action board.SpaceAction
	if r.Method == "POST" {
		// moveMaterial carries a relative path, which can approach PATH_MAX.
		if err := decodeStrict(r.Body, 16<<10, &action); err != nil || action.Action == "" {
			return nil, badRequest("Invalid space action")
		}
	}
	owners := map[string]board.SessionOwner{}
	if s.Data != nil {
		sessions, err := s.Data.SessionOwners(r.Context())
		if err != nil {
			return nil, err
		}
		for id, m := range sessions {
			if m["kind"] != "chat" && m["kind"] != "course" && m["kind"] != "canvas" {
				continue
			}
			course, _ := m["course_id"].(string)
			canvas, _ := m["canvas_id"].(string)
			owners[id] = board.SessionOwner{Course: course, Canvas: canvas}
		}
	}
	out, err := s.Lib.Boards.Spaces(r.Context(), owners, r.PathValue("id"), action)
	if err != nil {
		if r.Method == http.MethodGet && errors.Is(err, board.ErrStudyInvalid) {
			return nil, apiError{http.StatusUnprocessableEntity, "空间数据异常，请尝试从备份恢复后重试。"}
		}
		return nil, materialError(err)
	}
	if s.Bus != nil {
		switch action.Action {
		case "moveMaterial":
			for _, root := range []string{s.Lib.Boards.PersonalSpace(), r.PathValue("id")} {
				s.Bus.Publish("canvas_folder_changed", map[string]string{"canvas_id": root})
			}
		case "moveCanvas":
			s.canvasChanged(action.Canvas)
		}
	}
	return out, nil
}
