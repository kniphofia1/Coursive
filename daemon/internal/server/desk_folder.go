package server

import (
	"context"
	"encoding/json"
	"net/http"
	"path/filepath"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
)

type deskFolderInput struct {
	Kinds   []string             `json:"kinds,omitempty"`
	Request string               `json:"request_id,omitempty"`
	Canvas  string               `json:"canvas_id,omitempty"`
	Paths   []string             `json:"paths,omitempty"`
	Subdir  string               `json:"target_subdir,omitempty"`
	Ops     []board.DeskFolderOp `json:"ops,omitempty"`
}

func (s *Server) deskPrivateRoots() []string {
	return []string{filepath.Dir(s.DeskPairFile), filepath.Join(s.Lib.Root, ".coursive"), filepath.Join(s.Lib.Root, ".desk-actions")}
}
func (s *Server) stageDeskFolder(w http.ResponseWriter, r *http.Request, g appGrant, name string) (any, error) {
	var q deskFolderInput
	if err := deskBody(w, r, &q); err != nil {
		return nil, err
	}
	if !g.Headless && g.View == "" || g.Canvas == "" || q.Canvas != "" && q.Canvas != g.Canvas {
		return nil, apiError{403, "请先确认打开目标画布"}
	}
	q.Canvas = g.Canvas
	nonce := q.Request
	q.Request = ""
	if !board.ValidDeskFolderRequest(q.Subdir, q.Ops) {
		return nil, board.ErrStudyInvalid
	}
	if name == "import_materials" && (len(q.Ops) != 0 || len(q.Paths) == 0 || len(q.Paths) > 32) || name == "organize_folder" && (len(q.Ops) == 0 || len(q.Paths) > 0 || q.Subdir != "") {
		return nil, board.ErrStudyInvalid
	}
	a, e := s.registerAppAction(g, name, nonce, q)
	if e != nil {
		return nil, e
	}
	if a.State == "accepted" {
		return s.actionStatus(a), nil
	}
	id, hash := a.folderIdentity()
	recorded, done, e := s.Lib.Boards.CompletedDeskFolder(q.Canvas, id, hash)
	if e != nil {
		delete(s.bridge.actions, a.ID)
		return nil, e
	}
	if done {
		setFolderReceipt(a, recorded)
		return s.actionStatus(a), nil
	}
	if name == "import_materials" {
		a.ImportSources, e = board.PlanDeskImport(r.Context(), q.Paths, s.deskPrivateRoots())
		if e != nil {
			delete(s.bridge.actions, a.ID)
			return nil, e
		}
	}
	if s.bridge.trust.Mode == "ask" {
		s.publishAction(a)
		return s.actionStatus(a), nil
	}
	if e = s.applyDeskFolder(r.Context(), a); e != nil {
		delete(s.bridge.actions, a.ID)
		return nil, e
	}
	return s.actionStatus(a), nil
}

// The status handle belongs to one session. A receipt survives session rotation
// and can be retrieved only with a new grant to the same canvas and matching input.
func (a *appAction) folderIdentity() (string, string) {
	if a.Nonce == "" {
		return a.ID, ""
	}
	identity, _ := json.Marshal([]string{a.Target, a.Name, a.Nonce})
	return digest(identity), digest(a.Input)
}
func setFolderReceipt(a *appAction, r board.DeskFolderReceipt) {
	a.Receipt = map[string]any{"canvas_id": r.Canvas, "request_id": r.ID, "created_at": r.CreatedAt, "changes": r.Changes, "complete": r.Complete}
	a.State = "accepted"
	a.Approved = true
}
func (s *Server) applyDeskFolder(ctx context.Context, a *appAction) error {
	if a.View != "" && s.activeDesk().epoch != a.View {
		return apiError{409, "画布已切换，请在目标画布重新提交"}
	}
	var q deskFolderInput
	if e := json.Unmarshal(a.Input, &q); e != nil {
		return e
	}
	id, hash := a.folderIdentity()
	receipt, e := s.Lib.Boards.ApplyDeskFolderRequest(ctx, q.Canvas, id, hash, q.Subdir, a.ImportSources, q.Ops, s.deskPrivateRoots())
	if e != nil && len(receipt.Changes) == 0 {
		return studyError(e)
	}
	var links []board.LectureAttachment
	if a.Name == "attach_lecture_materials" {
		var err error
		links, err = s.Lib.Courses.BindDeskLectureMaterials(ctx, receipt, q.Kinds)
		if err != nil {
			return err
		}
	}
	setFolderReceipt(a, receipt)
	if a.Name == "attach_lecture_materials" {
		a.Receipt["materials"] = links
		_, lecture, err := s.Lib.Boards.ResolveCanvas(a.Target)
		if err != nil {
			return err
		}
		a.Receipt["lecture_id"] = lecture
	}
	if e != nil {
		a.Receipt["partial"] = true
	}
	s.notifyDeskFolder(q.Canvas)
	for _, change := range receipt.Changes {
		if change.State == "applied" && s.Bus != nil {
			s.Bus.Publish("desk_folder_receipt", map[string]any{"canvas_id": q.Canvas, "request_id": receipt.ID, "created_at": receipt.CreatedAt})
			break
		}
	}
	s.publishAction(a)
	return nil
}
func (s *Server) notifyDeskFolder(canvas string) {
	if s.Bus != nil {
		s.Bus.Publish("canvas_folder_changed", map[string]string{"canvas_id": canvas})
	}
}
func (s *Server) undoFolder(ctx context.Context, id string) (any, error) {
	r, e := s.Lib.Boards.UndoDeskFolder(ctx, id)
	if e != nil {
		return nil, studyError(e)
	}
	s.bridge.audit.record("folder_undo", r.Canvas, "undone", "")
	s.notifyDeskFolder(r.Canvas)
	if s.Bus != nil {
		s.Bus.Publish("desk_folder_receipt", map[string]any{"canvas_id": r.Canvas, "request_id": id, "undone": true})
	}
	return map[string]any{"undone": true, "changes": r.Changes}, nil
}

func (s *Server) folderUndoHistory(_ http.ResponseWriter, r *http.Request) (any, error) {
	kind, id := r.PathValue("kind"), r.PathValue("id")
	if _, e := deskCtx(r.Context(), kind, id); e != nil {
		return nil, e
	}
	return s.Lib.Boards.DeskFolderHistory(r.Context(), s.focusCanvas(deskFocus{kind: kind, id: id}))
}
