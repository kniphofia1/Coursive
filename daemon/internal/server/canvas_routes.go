package server

import (
	"net/http"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
)

type canvasHTTPAction = func(http.ResponseWriter, *http.Request) (any, error)

func (s *Server) registerStudyCanvasRoutes(handle func(string, canvasHTTPAction)) {
	register := func(method, operation string, action canvasHTTPAction, lectureOnly bool) {
		handle(method+" /api/canvases/{id}/"+operation, s.canvasRequest(lectureOnly, action))
	}

	register("GET", "document", s.studyCanvas, false)
	register("PUT", "document", s.studyCanvas, false)
	register("POST", "context", s.studyCanvasContext, false)
	register("POST", "assets", s.studyCanvasImport, false)
	register("GET", "pdf-page", s.studyPDFPage, false)
	register("POST", "document-parse", s.startDocumentParse, false)
	register("POST", "document-parse/{media}", s.approveDocumentParse, false)
	register("GET", "reading/{material}", s.studyReadingPosition, false)
	register("PUT", "reading/{material}", s.studyReadingPosition, false)
	register("GET", "conversations/{conversation}", s.studyConversation, false)
	register("PUT", "conversations/{conversation}", s.studyConversation, false)
	register("POST", "attachments", s.studyAttachmentUpload, false)
	register("GET", "attachments/{attachment}", s.studyAttachmentRead, false)
	register("GET", "attachments/{attachment}/image", s.studyAttachmentRead, false)
	register("POST", "media-binding", s.mediaBinding, false)
	register("POST", "media", s.studyMedia, false)
	register("GET", "media/{media}", s.studyMedia, false)
	register("DELETE", "media/{media}", s.studyMedia, false)
	register("GET", "media-file/{object}", s.studyVideoFile, false)
	register("POST", "sources/search", s.studyCourseSources, true)
	register("POST", "sources/read", s.studyCourseSources, true)
	register("POST", "sources/resolve", s.studyCourseSources, true)
	register("POST", "material", s.studyMaterial, true)
}

func (s *Server) canvasRequest(lectureOnly bool, action canvasHTTPAction) canvasHTTPAction {
	return func(w http.ResponseWriter, r *http.Request) (any, error) {
		kind, id, err := s.Lib.Boards.ResolveCanvas(r.PathValue("id"))
		if err != nil {
			return nil, studyError(err)
		}
		r.SetPathValue("kind", kind)
		r.SetPathValue("id", id)
		if kind == "notebook" {
			if lectureOnly {
				return nil, apiError{404, "此操作需要关联课次"}
			}
			r = r.WithContext(canvas.StandaloneContext(r.Context(), id))
		}
		return action(w, r)
	}
}
