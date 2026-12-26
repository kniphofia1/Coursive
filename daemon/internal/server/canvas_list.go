package server

import (
	"encoding/json"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"time"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/canvasbundle"
)

func queryLimit(r *http.Request) (int, error) {
	q := r.URL.Query()
	if !q.Has("limit") {
		return 0, nil
	}
	n, err := strconv.Atoi(q.Get("limit"))
	if err != nil {
		return 0, badRequest("无效的结果数量")
	}
	return n, nil
}

// canvasChanged also refreshes clients that still list notebooks by notes_changed.
func (s *Server) canvasChanged(id string) {
	s.Bus.Publish("canvas_changed", map[string]string{"canvas_id": id})
	s.Bus.Publish("notes_changed", map[string]string{"canvas_id": id})
}

func (s *Server) listCanvases(w http.ResponseWriter, r *http.Request) (any, error) {
	limit, err := queryLimit(r)
	if err != nil {
		return nil, err
	}
	q := r.URL.Query()
	offset := 0
	if q.Has("offset") {
		offset, err = strconv.Atoi(q.Get("offset"))
		if err != nil || offset < 0 {
			return nil, badRequest("无效的结果偏移量")
		}
	}
	v, err := s.Lib.Boards.CanvasPage(r.Context(), q.Get("pack_id"), q.Get("q"), limit, offset)
	return v, studyError(err)
}

func (s *Server) createCanvas(w http.ResponseWriter, r *http.Request) (any, error) {
	var q struct {
		Title   string   `json:"title"`
		PackIDs []string `json:"pack_ids"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 128<<10)).Decode(&q); err != nil {
		return nil, badRequest("画布参数无效")
	}
	v, err := s.Lib.Boards.CreateCanvas(r.Context(), q.Title, q.PackIDs)
	if err == nil {
		s.canvasChanged(v.ID)
	}
	return v, studyError(err)
}

func (s *Server) patchCanvas(w http.ResponseWriter, r *http.Request) (any, error) {
	var p board.CanvasPatch
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 128<<10)).Decode(&p); err != nil {
		return nil, badRequest("画布参数无效")
	}
	v, err := s.Lib.Boards.PatchCanvas(r.Context(), r.PathValue("id"), p)
	if err == nil {
		s.canvasChanged(v.ID)
		if p.LastOpenedAt != nil {
			_, raw, err := s.Lib.Boards.ResolveCanvas(v.ID)
			if err != nil {
				return nil, studyError(err)
			}
			s.Bus.Publish("canvas_opened", map[string]string{"kind": v.Kind, "id": raw})
		}
	}
	return v, studyError(err)
}

func (s *Server) deleteCanvas(w http.ResponseWriter, r *http.Request) (any, error) {
	id := r.PathValue("id")
	err := s.Lib.Boards.DeleteCanvas(r.Context(), id, r.URL.Query().Has("only_empty"))
	if err == nil {
		s.canvasChanged(id)
	}
	return map[string]bool{"ok": err == nil}, studyError(err)
}

func (s *Server) unifiedSearch(w http.ResponseWriter, r *http.Request) (any, error) {
	limit, err := queryLimit(r)
	if err != nil {
		return nil, err
	}
	q := r.URL.Query()
	if q.Get("folders") == "1" && q.Get("canvas_id") == "" && q.Get("pack_id") == "" {
		hits, err := s.Lib.Boards.ShelfSearch(r.Context(), q.Get("q"), limit)
		return hits, studyError(err)
	}
	hits, err := s.Lib.Boards.UnifiedSearch(r.Context(), q.Get("q"), q.Get("canvas_id"), q.Get("pack_id"), limit)
	return hits, studyError(err)
}

// forkCard copies a card from another canvas into this one's files. The app
// places the copy and saves it.
func (s *Server) transferSelection(_ http.ResponseWriter, r *http.Request) (any, error) {
	var q board.TransferRequest
	if err := decode(r, &q); err != nil {
		return nil, err
	}
	result, err := s.Lib.Boards.Transfer(r.Context(), r.PathValue("id"), q)
	if err == nil {
		s.Bus.Publish("canvas_transfer", result)
		s.canvasChanged(result.Target)
		if q.Move || q.Undo != "" {
			s.canvasChanged(result.Source)
		}
	}
	return result, studyError(err)
}

func (s *Server) forkCard(w http.ResponseWriter, r *http.Request) (any, error) {
	var p struct {
		SourceCanvasID string `json:"source_canvas_id"`
		SourceCardID   string `json:"source_card_id"`
	}
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 8<<10)).Decode(&p); err != nil {
		return nil, badRequest("来源卡片参数无效")
	}
	v, err := s.Lib.Boards.ForkCard(r.Context(), r.PathValue("id"), p.SourceCanvasID, p.SourceCardID)
	return v, studyError(err)
}

func (s *Server) canvasMemory(w http.ResponseWriter, r *http.Request) (any, error) {
	v, err := s.Lib.Boards.CanvasMemory(r.Context(), r.PathValue("id"))
	return v, studyError(err)
}

func (s *Server) patchCardMemory(w http.ResponseWriter, r *http.Request) (any, error) {
	var p board.CardMemoryPatch
	dec := json.NewDecoder(http.MaxBytesReader(w, r.Body, 256<<10))
	dec.DisallowUnknownFields()
	if err := dec.Decode(&p); err != nil {
		return nil, badRequest("卡片记忆无效")
	}
	v, err := s.Lib.Boards.PatchCardMemory(r.Context(), r.PathValue("id"), r.PathValue("card"), p)
	return v, studyError(err)
}

// canvasBundle sends a canvas as a .coursive package. The package is built
// in a scratch file first, so a failure still answers with an error.
func (s *Server) canvasBundle(w http.ResponseWriter, r *http.Request) {
	scratch, err := s.bundleScratch()
	if err != nil {
		writeErr(w, err)
		return
	}
	defer os.Remove(scratch.Name())
	defer scratch.Close()
	q := r.URL.Query()
	revision := int64(-1)
	if q.Has("revision") {
		revision, err = strconv.ParseInt(q.Get("revision"), 10, 64)
		if err != nil || revision < 0 {
			writeErr(w, badRequest("画布版本无效"))
			return
		}
	}
	mode := q.Get("mode")
	if mode == "" && q.Get("media") == "1" {
		mode = board.OfflineArchive
	}
	title, err := s.Lib.Exports.ExportCanvasBundleMode(r.Context(), r.PathValue("id"), mode, scratch, revision, q.Get("base"))
	if err != nil {
		writeErr(w, studyError(err))
		return
	}
	if _, err = scratch.Seek(0, io.SeekStart); err != nil {
		writeErr(w, err)
		return
	}
	w.Header().Set("Content-Type", "application/zip")
	w.Header().Set("Content-Disposition", "attachment; filename*=UTF-8''"+url.PathEscape(title+".coursive"))
	serveContent(w, r, "", time.Time{}, scratch)
}

func (s *Server) importCanvasBundle(w http.ResponseWriter, r *http.Request) (any, error) {
	scratch, err := s.bundleScratch()
	if err != nil {
		return nil, err
	}
	defer os.Remove(scratch.Name())
	defer scratch.Close()
	n, err := io.Copy(scratch, http.MaxBytesReader(w, r.Body, canvasbundle.Limit))
	if err != nil {
		return nil, apiError{http.StatusRequestEntityTooLarge, "画布包超过 10 GiB 或上传中断"}
	}
	v, err := s.Lib.Boards.ImportCanvasBundle(r.Context(), scratch, n)
	if err == nil {
		s.canvasChanged(v.ID)
	}
	return v, studyError(err)
}

func (s *Server) bundleScratch() (*os.File, error) {
	dir := filepath.Join(s.Lib.Root, ".cache")
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, err
	}
	return os.CreateTemp(dir, "canvas-bundle-*.zip")
}
