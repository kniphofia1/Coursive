package server

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"path"
	"strconv"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
)

func studyError(e error) error {
	if errors.Is(e, os.ErrNotExist) {
		return apiError{404, "文档不存在"}
	}
	if errors.Is(e, canvas.ErrStudyConflict) {
		return apiError{409, e.Error()}
	}
	if errors.Is(e, canvas.ErrStudyLimit) {
		return apiError{413, e.Error()}
	}
	if errors.Is(e, canvas.ErrStudyInvalid) {
		return badRequest(e.Error())
	}
	return e
}
func (s *Server) studyCanvas(w http.ResponseWriter, r *http.Request) (any, error) {
	id := r.PathValue("id")
	standalone := canvas.IsStandalone(r.Context(), id)
	if r.Method == "GET" {
		var d canvas.StudyDocument
		var e error
		if standalone {
			d, e = s.Lib.Boards.NotebookCanvas(r.Context(), id, nil)
		} else {
			d, e = s.Lib.Boards.StudyCanvas(r.Context(), id)
		}
		if e == nil && d.BaseHash != "" && r.URL.Query().Get("known") == d.BaseHash {
			return map[string]string{"base_hash": d.BaseHash}, nil
		}
		return d, studyError(e)
	}
	var d canvas.StudyDocument
	b, e := io.ReadAll(http.MaxBytesReader(w, r.Body, canvas.StudyDocumentLimit))
	if e != nil {
		return nil, apiError{413, "画布超过 32 MiB"}
	}
	if e = json.Unmarshal(b, &d); e != nil {
		return nil, badRequest("画布 JSON 无效")
	}
	if standalone {
		d, e = s.Lib.Boards.NotebookCanvas(r.Context(), id, &d)
	} else {
		d, e = s.Lib.Boards.SaveStudyCanvas(r.Context(), id, d)
	}
	if e != nil {
		return nil, studyError(e)
	}
	kind := "lecture"
	if standalone {
		kind = "notebook"
	}
	s.Bus.Publish("canvas_changed", map[string]string{"canvas_id": s.canvasForDesk(kind, id), "reason": "save"})
	return d, nil
}
func (s *Server) studyCanvasImport(w http.ResponseWriter, r *http.Request) (any, error) {
	id := r.PathValue("id")
	q := r.URL.Query()
	name := q.Get("name")
	if canvas.IsStandalone(r.Context(), id) {
		out, err := s.Lib.Boards.ImportNotebookAsset(r.Context(), id, name, http.MaxBytesReader(w, r.Body, canvas.StudyUploadLimit(name)+1), q.Get("paged") == "1")
		return out, studyError(err)
	}
	reader := io.Reader(http.MaxBytesReader(w, r.Body, canvas.StudyUploadLimit(name)+1))
	if rel := q.Get("path"); rel != "" {
		f, e := s.Lib.Boards.StudySource(r.Context(), id, rel)
		if e != nil {
			return nil, studyError(e)
		}
		defer f.Close()
		reader = f
		name = path.Base(rel)
	}
	out, e := s.Lib.Boards.ImportStudyModule(r.Context(), id, name, reader)
	return out, studyError(e)
}

func (s *Server) studyCanvasContext(w http.ResponseWriter, r *http.Request) (any, error) {
	var q canvas.StudyContextRequest
	if e := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4<<20)).Decode(&q); e != nil {
		return nil, badRequest("画布上下文请求无效")
	}
	out, e := s.Lib.Boards.StudyContext(r.Context(), r.PathValue("id"), q)
	return out, studyError(e)
}

func (s *Server) studyConversation(w http.ResponseWriter, r *http.Request) (any, error) {
	var next *canvas.StudyConversation
	if r.Method == "PUT" {
		next = &canvas.StudyConversation{}
		if e := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4<<20)).Decode(next); e != nil {
			return nil, badRequest("对话数据无效或过大")
		}
	}
	out, e := s.Lib.Boards.StudyConversation(r.Context(), r.PathValue("id"), r.PathValue("conversation"), next)
	return out, studyError(e)
}
func (s *Server) studyMaterial(w http.ResponseWriter, r *http.Request) (any, error) {
	var q struct {
		Path string `json:"path"`
	}
	if e := json.NewDecoder(http.MaxBytesReader(w, r.Body, 8192)).Decode(&q); e != nil {
		return nil, badRequest("资料引用无效")
	}
	out, e := s.Lib.Boards.ImportStudyMaterial(r.Context(), r.PathValue("id"), q.Path)
	return out, studyError(e)
}

func (s *Server) studyPDFPage(w http.ResponseWriter, r *http.Request) (any, error) {
	if canvas.IsStandalone(r.Context(), r.PathValue("id")) {
		return canvasPDFPage(r, s.Lib.NotebookPDFPage)
	}
	return canvasPDFPage(r, s.Lib.StudyPDFPage)
}
func canvasPDFPage(r *http.Request, load func(context.Context, string, string, int) (canvas.StudyPDFPage, error)) (any, error) {
	page, e := strconv.Atoi(r.URL.Query().Get("page"))
	if e != nil {
		return nil, badRequest("页码无效")
	}
	out, e := load(r.Context(), r.PathValue("id"), r.URL.Query().Get("source"), page)
	return out, studyError(e)
}

func (s *Server) studyVideoFile(w http.ResponseWriter, r *http.Request) (any, error) {
	s.studyMediaFile(w, r)
	return nil, nil
}

func (s *Server) studyReadingPosition(w http.ResponseWriter, r *http.Request) (any, error) {
	var next *canvas.ReadingPosition
	var device string
	if r.Method == http.MethodPut {
		next = new(canvas.ReadingPosition)
		if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 8192)).Decode(next); err != nil {
			return nil, badRequest("无效的阅读位置")
		}
		device = s.Data.DeviceID()
	}
	p, err := s.Lib.Boards.StudyReadingPosition(r.Context(), r.PathValue("id"), r.PathValue("material"), device, next)
	return map[string]any{"bookmark": p}, studyError(err)
}
