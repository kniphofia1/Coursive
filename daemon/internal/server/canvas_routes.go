package server

import (
	"net/http"

	"github.com/walkerkiller/coursive/daemon/internal/library"
)

type canvasHTTPAction = func(http.ResponseWriter, *http.Request) (any, error)

// Register each operation once for the typed canvas ID and its original URLs.
// Old clients can still stream a request body directly to the same handler.
func (s *Server) registerStudyCanvasRoutes(handle func(string, canvasHTTPAction)) {
	register := func(method, operation string, action canvasHTTPAction, lectureOnly bool) {
		handle(method+" /api/canvases/{id}/"+operation, canvasRequest("", lectureOnly, action))

		suffix := "/" + operation
		if operation == "document" {
			suffix = ""
		}
		handle(method+" /api/lectures/{id}/study-canvas"+suffix, canvasRequest("lecture", lectureOnly, action))
		if lectureOnly {
			return
		}
		prefix := "/api/notebooks/{id}/canvas"
		if operation == "assets" || operation == "pdf-page" {
			prefix = "/api/notebooks/{id}"
		}
		handle(method+" "+prefix+suffix, canvasRequest("notebook", false, action))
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
	register("POST", "media", s.studyMedia, false)
	register("GET", "media/{media}", s.studyMedia, false)
	register("DELETE", "media/{media}", s.studyMedia, false)
	register("GET", "media-file/{object}", s.studyVideoFile, false)
	register("POST", "sources/search", s.studyCourseSources, true)
	register("POST", "sources/read", s.studyCourseSources, true)
	register("POST", "sources/resolve", s.studyCourseSources, true)
	register("POST", "material", s.studyMaterial, true)
}

func canvasRequest(legacyKind string, lectureOnly bool, action canvasHTTPAction) canvasHTTPAction {
	return func(w http.ResponseWriter, r *http.Request) (any, error) {
		kind, id := legacyKind, r.PathValue("id")
		if kind == "" {
			var err error
			kind, id, err = library.SplitCanvasID(id)
			if err != nil {
				return nil, studyError(err)
			}
			r.SetPathValue("id", id)
		}
		if kind == "notebook" {
			if lectureOnly {
				return nil, apiError{404, "此操作需要关联课次"}
			}
			r = r.WithContext(library.WithNotebook(r.Context(), id))
		}
		return action(w, r)
	}
}
