package server

import (
	"encoding/json"
	"errors"
	"io/fs"
	"net/http"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
)

func (s *Server) attach(w http.ResponseWriter, r *http.Request) (any, error) {
	if s.Data == nil {
		return nil, apiError{503, "附件存储不可用"}
	}
	const limit = board.StudyAssetLimit
	tooLarge := apiError{413, "附件不能超过 300 MiB"}
	if r.ContentLength > limit {
		return nil, tooLarge
	}
	r.Body = http.MaxBytesReader(w, r.Body, limit)
	q := r.URL.Query()
	ref, err := s.Lib.Boards.Attach(r.Context(), s.Data.Roots.Data, q.Get("canvas"), q.Get("name"), r.Body)
	var over *http.MaxBytesError
	if errors.As(err, &over) {
		return nil, tooLarge
	}
	return ref, materialError(err)
}
func (s *Server) attachment(w http.ResponseWriter, r *http.Request) (any, error) {
	if s.Data == nil {
		return nil, apiError{503, "附件存储不可用"}
	}
	roots := s.Data.Roots
	if r.Method == "GET" {
		return roots.AttachmentDraft(r.URL.Query().Get("thread"), nil)
	}
	var req struct {
		Ref     board.AttachmentRef   `json:"ref"`
		Files   []board.AttachmentRef `json:"files"`
		Target  string                `json:"target"`
		Path    string                `json:"path"`
		Page    int                   `json:"page"`
		Editing bool                  `json:"editing"`
	}
	if decodeStrict(r.Body, 65536, &req) != nil {
		return nil, badRequest("附件信息无效")
	}
	ctx := r.Context()
	switch r.PathValue("action") {
	case "draft":
		if len(req.Files) > 12 {
			return nil, badRequest("附件过多")
		}
		b, _ := json.Marshal(req.Files)
		return s.Data.SaveAttachmentDraft(req.Target, b)
	case "reference":
		v, e := s.Lib.Boards.ReferenceMaterial(ctx, req.Target, req.Path)
		return v, materialError(e)
	case "save":
		v, e := s.Lib.Boards.PromoteMaterial(ctx, roots.Data, req.Ref, req.Target)
		if e == nil {
			s.Bus.Publish("canvas_folder_changed", map[string]string{"canvas_id": req.Target})
		}
		return v, materialError(e)
	case "place":
		v, e := s.Lib.Boards.PromoteCanvas(ctx, roots.Data, req.Ref, req.Target, req.Editing)
		return v, materialError(e)
	case "preview", "file":
		f, e := s.Lib.Boards.OpenAttachment(ctx, roots.Data, req.Ref)
		if e != nil {
			return nil, materialError(e)
		}
		defer f.Close()
		if r.PathValue("action") == "file" {
			s.serveMaterialFile(w, r, f, req.Ref.Name)
			return nil, nil
		}
		v, b, e := s.Lib.Boards.AttachmentPage(ctx, f, req.Page)
		return map[string]any{"page": v, "image": b}, materialError(e)
	}
	return nil, badRequest("附件操作无效")
}

func (s *Server) deleteAttachment(_ http.ResponseWriter, r *http.Request) (any, error) {
	if s.Data == nil {
		return nil, apiError{503, "附件存储不可用"}
	}
	id := r.PathValue("id")
	canvas := r.URL.Query().Get("canvas")
	var remove func() error
	if canvas != "" {
		if _, _, err := s.Lib.Boards.ResolveCanvas(canvas); err != nil {
			return nil, badRequest("画布标识无效")
		}
		remove = func() error { return s.Lib.Boards.DeleteCanvasAttachment(r.Context(), canvas, id) }
	}
	err := s.Data.DeleteAttachment(id, canvas, remove)
	if errors.Is(err, fs.ErrExist) || errors.Is(err, board.ErrStudyConflict) {
		return nil, apiError{409, "附件仍被其他消息或草稿引用"}
	}
	if errors.Is(err, fs.ErrInvalid) {
		return nil, badRequest("附件标识或引用无效")
	}
	return map[string]bool{"deleted": err == nil}, materialError(err)
}
