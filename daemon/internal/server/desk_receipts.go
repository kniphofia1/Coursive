package server

import (
	"bytes"
	"cmp"
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"maps"
	"net/http"
	"os"
	"path/filepath"
	"regexp"
	"slices"
	"strings"
	"time"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

// Only hashes of caller IDs and request bodies are persisted. The receipt
// carries host-generated entity IDs and snapshots, never a bearer credential.
type deskReceipt struct {
	Memory                             *deskMemorySnapshot `json:",omitempty"`
	Outline                            *outlineChange      `json:",omitempty"`
	Note                               *noteChange         `json:",omitempty"`
	ID, Group, InputHash, Name, Canvas string
	PendingTask                        string `json:",omitempty"`
	Created                            int64
	Applied                            int64 `json:",omitempty"`
	Result                             map[string]any
	Retained                           []string
	Undone                             bool
}

var receiptPattern = regexp.MustCompile(`^receipt-[0-9a-f]{48}$`)

func (s *Server) receiptRoot() (*os.Root, error) {
	parent, err := os.OpenRoot(filepath.Dir(s.bridge.trustPath))
	if err != nil {
		return nil, err
	}
	defer parent.Close()
	if err = parent.Mkdir("desk-receipts", 0700); err != nil && !errors.Is(err, os.ErrExist) {
		return nil, err
	}
	fi, err := parent.Lstat("desk-receipts")
	if err != nil {
		return nil, err
	}
	if !fi.IsDir() {
		return nil, board.ErrStudyInvalid
	}
	return parent.OpenRoot("desk-receipts")
}
func (s *Server) readReceipt(id string) (deskReceipt, error) {
	var rec deskReceipt
	if !receiptPattern.MatchString(id) {
		return rec, board.ErrStudyInvalid
	}
	root, e := s.receiptRoot()
	if e != nil {
		return rec, e
	}
	defer root.Close()
	return s.readableReceipt(root, id)
}

func (s *Server) readableReceipt(root *os.Root, id string) (deskReceipt, error) {
	rec, err := s.readReceiptFile(root, id)
	if err == nil && rec.Group != "" {
		_, statErr := root.Lstat(retirementFile(rec.Group))
		switch {
		case statErr == nil:
			return deskReceipt{}, os.ErrNotExist
		case !errors.Is(statErr, os.ErrNotExist):
			return deskReceipt{}, statErr
		}
	}
	return rec, err
}

func (s *Server) readReceiptFile(root *os.Root, id string) (deskReceipt, error) {
	var rec deskReceipt
	info, e := root.Lstat(id + ".json")
	if e != nil {
		return rec, e
	}
	if !info.Mode().IsRegular() || info.Size() > 2<<20 {
		return rec, board.ErrStudyInvalid
	}
	f, e := root.Open(id + ".json")
	if e != nil {
		return rec, e
	}
	defer f.Close()
	actual, e := f.Stat()
	if e != nil || !os.SameFile(info, actual) {
		return rec, board.ErrStudyInvalid
	}
	b, e := io.ReadAll(io.LimitReader(f, (2<<20)+1))
	if e != nil {
		return rec, e
	}
	if len(b) > 2<<20 || json.Unmarshal(b, &rec) != nil || rec.ID != id || !s.deskPolicyFor(rec.Name).receipt && !reversibleCapability(rec.Name) || rec.Created <= 0 {
		return rec, board.ErrStudyInvalid
	}
	return rec, nil
}
func (s *Server) saveReceipt(rec deskReceipt) error {
	root, e := s.receiptRoot()
	if e != nil {
		return e
	}
	defer root.Close()
	if rec.Applied == 0 && rec.Result != nil {
		rec.Applied = time.Now().UnixNano()
	}
	b, e := json.Marshal(rec)
	if e != nil {
		return e
	}
	if len(b) > 2<<20 {
		return board.ErrStudyLimit
	}
	return filecommit.PrivateBytes(root, rec.ID+".json", b)
}

func (s *Server) trackedDeskTool(w http.ResponseWriter, r *http.Request, g appGrant) (any, error) {
	name := r.PathValue("tool")
	if !s.deskPolicyFor(name).receipt {
		return s.runAppTool(w, r, g)
	}
	var body map[string]json.RawMessage
	if e := deskBody(w, r, &body); e != nil {
		return nil, e
	}
	if body == nil {
		return nil, board.ErrStudyInvalid
	}
	var nonce, group string
	for key, target := range map[string]*string{"request_id": &nonce, "task_id": &group} {
		if raw, ok := body[key]; ok {
			if json.Unmarshal(raw, target) != nil || *target == "" || len(*target) > 128 {
				return nil, board.ErrStudyInvalid
			}
		}
	}
	canonical, e := json.Marshal(body)
	if e != nil {
		return nil, e
	}
	if nonce == "" {
		nonce = rand.Text()
	}
	id := "receipt-" + digest([]byte(name + "|" + g.Canvas + "|" + nonce))[:48]
	g.ReceiptID = id
	var groupID string
	if group != "" {
		groupID = digest([]byte(g.Session + "|" + group))
	}
	if e = s.maintainDeskReceipts(r.Context(), time.Now(), id, groupID, deskReceiptLimit); e != nil {
		return nil, e
	}
	rec, e := s.readReceipt(id)
	if e == nil {
		if a := s.bridge.actions[strings.TrimPrefix(id, "receipt-")]; a != nil && a.State == "pending" && a.Session != g.Session {
			return nil, board.ErrStudyConflict
		}
		if rec.InputHash != digest(canonical) {
			return nil, board.ErrStudyConflict
		}
		if rec.Result != nil {
			// A navigation binding belongs to its original session and view.
			if a := s.bridge.actions[strings.TrimPrefix(id, "receipt-")]; a != nil && a.Session == g.Session && !rec.Undone {
				out := s.actionStatus(a)
				out["receipt_id"] = id
				return out, nil
			}
			if g.View == "" && s.bridge.trust.Mode != "full" && !s.trustedDeskTarget(r.Context(), rec.Canvas) {
				return nil, apiError{403, "请重新授权回执目标"}
			}
			return rec.Result, nil
		}
	} else if errors.Is(e, os.ErrNotExist) {
		rec = deskReceipt{ID: id, InputHash: digest(canonical), Name: name, Canvas: g.Canvas, Created: time.Now().UnixNano()}
		if name == "propose" {
			rec.PendingTask = digest([]byte(g.Canvas + "|propose|" + nonce))[:32]
		}
		rec.Group = groupID
		if e = s.saveReceipt(rec); e != nil {
			return nil, e
		}
	} else {
		return nil, e
	}
	delete(body, "task_id")
	body["request_id"], _ = json.Marshal(nonce) // A string nonce always encodes as JSON.
	raw, e := json.Marshal(body)
	if e != nil {
		return nil, e
	}
	r.Body = io.NopCloser(bytes.NewReader(raw))
	value, e := s.runAppTool(w, r, g)
	if e != nil {
		return nil, e
	}
	out, ok := value.(map[string]any)
	if !ok {
		return nil, board.ErrStudyInvalid
	}
	out["receipt_id"] = id
	if out["state"] == "accepted" {
		if a := s.bridge.actions[strings.TrimPrefix(id, "receipt-")]; a != nil {
			if e = s.recordAcceptedAction(a); e != nil {
				return nil, e
			}
		} else {
			rec.Result = maps.Clone(out)
			delete(rec.Result, "binding")
			if e = s.saveReceipt(rec); e != nil {
				return nil, e
			}
			s.receiptEvent(rec)
		}
	}
	return out, nil
}
func (s *Server) recordAcceptedAction(a *appAction) error {
	rec, e := s.readReceipt(a.Journal)
	if e != nil {
		return e
	}
	if rec.Result != nil {
		return nil
	}
	rec.Result = s.actionStatus(a)
	delete(rec.Result, "binding")
	rec.Result["receipt_id"] = rec.ID
	if a.Target != "" {
		rec.Canvas = a.Target
	}
	if a.Previous != "" {
		rec.Result["previous_canvas"] = a.Previous
	}
	if e = s.saveReceipt(rec); e != nil {
		return e
	}
	s.receiptEvent(rec)
	return nil
}
func (s *Server) receiptEvent(r deskReceipt) {
	if s.Bus != nil {
		s.Bus.Publish("desk_receipt", map[string]any{"receipt_id": r.ID, "canvas_id": r.Canvas, "action": r.Name})
	}
}
func (s *Server) deskUndoTool(w http.ResponseWriter, r *http.Request, g appGrant) (any, error) {
	var q struct {
		ID string `json:"receipt_id"`
	}
	if e := deskBody(w, r, &q); e != nil {
		return nil, e
	}
	if s.bridge.trust.Mode == "ask" {
		return nil, apiError{403, "请在应用操作历史中确认撤销"}
	}
	return s.undoReceipt(r.Context(), q.ID, &g)
}
func (s *Server) deskReceiptHistory(_ http.ResponseWriter, r *http.Request) (any, error) {
	s.bridge.mu.Lock()
	defer s.bridge.mu.Unlock()
	if e := s.maintainDeskReceipts(r.Context(), time.Now(), "", "", deskReceiptLimit); e != nil {
		return nil, e
	}
	rows, skipped, e := s.receiptsMatching(func(r deskReceipt) bool { return r.Result != nil })
	if e != nil {
		return nil, e
	}
	slices.SortFunc(rows, func(a, b deskReceipt) int { return cmp.Compare(b.Created, a.Created) })
	out := []map[string]any{}
	for _, r := range rows[:min(len(rows), 100)] {
		out = append(out, map[string]any{"receipt_id": r.ID, "action": r.Name, "canvas_id": r.Canvas, "created_at": r.Created / 1e9, "undone": r.Undone, "retained": r.Retained})
	}
	if r.URL.Query().Get("diagnostics") == "1" {
		return map[string]any{"receipts": out, "unreadable_count": skipped}, nil
	}
	return out, nil
}
func (s *Server) receiptsMatching(match func(deskReceipt) bool) ([]deskReceipt, int, error) {
	result := []deskReceipt{}
	skipped := 0
	root, e := s.receiptRoot()
	if e != nil {
		return nil, 0, e
	}
	defer root.Close()
	dir, e := root.Open(".")
	if e != nil {
		return nil, 0, e
	}
	defer dir.Close()
	for {
		entries, err := dir.ReadDir(128)
		for _, ent := range entries {
			id, ok := strings.CutSuffix(ent.Name(), ".json")
			if !ok || !receiptPattern.MatchString(id) {
				continue
			}
			item, e := s.readableReceipt(root, id)
			if e != nil {
				skipped++
				continue
			}
			if match(item) {
				result = append(result, item)
			}
		}
		if err == io.EOF {
			if skipped > 0 {
				slog.Warn("desk receipt scan skipped unreadable files", "count", skipped)
			}
			return result, skipped, nil
		}
		if err != nil {
			return nil, 0, err
		}
	}
}
func (s *Server) undoReceipt(ctx context.Context, id string, grant *appGrant) (any, error) {
	if e := s.maintainDeskReceipts(ctx, time.Now(), "", "", deskReceiptLimit); e != nil {
		return nil, e
	}
	rec, e := s.readReceipt(id)
	if e != nil {
		return nil, studyError(e)
	}
	members := []deskReceipt{rec}
	skipped := 0
	if rec.Group != "" {
		members, skipped, e = s.receiptsMatching(func(m deskReceipt) bool { return m.Group == rec.Group && m.Result != nil })
		if e != nil {
			return nil, e
		}
	}
	for _, m := range members {
		if grant != nil && !(s.bridge.trust.Mode == "full" || m.Canvas != "" && (grant.View != "" && grant.Canvas == m.Canvas || s.trustedDeskTarget(ctx, m.Canvas))) {
			return nil, apiError{403, "撤销目标尚未授权"}
		}
		if m.Result == nil {
			return nil, board.ErrStudyConflict
		}
	}
	slices.SortFunc(members, func(a, b deskReceipt) int {
		at, bt := a.Applied, b.Applied
		if at == 0 {
			at = a.Created
		}
		if bt == 0 {
			bt = b.Created
		}
		if at > bt {
			return -1
		}
		if at < bt {
			return 1
		}
		return strings.Compare(a.ID, b.ID)
	})
	kept := []string{}
	for _, m := range members {
		if !m.Undone {
			m.Retained, e = s.reverseDeskReceipt(ctx, m)
			if e != nil {
				return nil, e
			}
			m.Undone = true
			m.Result["state"] = "undone"
			if e = s.saveReceipt(m); e != nil {
				return nil, e
			}
			s.bridge.audit.record(m.Name, m.Canvas, "undone", "")
		}
		kept = append(kept, m.Retained...)
	}
	return map[string]any{"receipt_id": id, "undone": true, "retained": kept, "unreadable_count": skipped}, nil
}
func (s *Server) reverseDeskReceipt(ctx context.Context, r deskReceipt) ([]string, error) {
	receipt, _ := r.Result["receipt"].(map[string]any)
	if reversibleCapability(r.Name) {
		return s.undoChange(ctx, r)
	}
	switch r.Name {
	case "propose":
		k, id, e := s.Lib.Boards.ResolveCanvas(r.Canvas)
		if e != nil {
			return nil, e
		}
		ctx, e = deskCtx(ctx, k, id)
		if e != nil {
			return nil, e
		}
		task, _ := r.Result["task"].(string)
		state, e := s.decideDesk(ctx, k, id, task, "undone")
		if e == nil && s.Bus != nil {
			s.Bus.Publish("desk_changed", map[string]any{"kind": k, "id": id, "task": task, "state": "undone"})
		}
		return state.Retained, e
	case "propose_schedule":
		if receipt["undo_available"] != true {
			return nil, nil
		}
		_, e := s.undoDeskSchedule(ctx, strings.TrimPrefix(r.ID, "receipt-"))
		if errors.Is(e, board.ErrStudyConflict) {
			id, _ := receipt["item_id"].(string)
			return []string{id}, nil
		}
		return nil, e
	case "import_materials", "organize_folder", "attach_lecture_materials":
		id, _ := receipt["request_id"].(string)
		f, e := s.Lib.Boards.UndoDeskFolder(ctx, id)
		if e != nil {
			return nil, e
		}
		var kept []string
		for _, c := range f.Changes {
			if c.State == "retained" {
				kept = append(kept, c.To)
			}
		}
		s.notifyDeskFolder(f.Canvas)
		return kept, nil
	case "create_course", "create_lecture", "create_canvas":
		kind := strings.TrimPrefix(r.Name, "create_")
		id, _ := receipt[kind+"_id"].(string)
		hash, _ := receipt["created_hash"].(string)
		if kind == "course" || kind == "canvas" {
			memory := courseMemoryFile(id)
			if kind == "canvas" {
				memory = canvasMemoryFile(id)
			}
			_, err := os.Lstat(filepath.Join(filepath.Dir(s.bridge.trustPath), "agent", "bot", "memory", filepath.FromSlash(memory)))
			if err == nil {
				return []string{id}, nil
			}
			if !errors.Is(err, os.ErrNotExist) {
				return nil, err
			}
		}
		removed, e := s.Lib.Courses.UndoDeskCreation(ctx, kind, id, hash, strings.TrimPrefix(r.ID, "receipt-"))
		if e != nil {
			return nil, e
		}
		if !removed {
			return []string{id}, nil
		}
		if s.Bus != nil {
			s.Bus.Publish("library_changed", map[string]string{"id": id})
			if kind == "canvas" {
				s.restoreDeskNavigation(r)
				s.canvasChanged(id)
			}
		}
		return nil, nil
	case "note_learning_progress":
		return s.undoDeskMemory(ctx, r)
	case "create_quiz":
		id, _ := receipt["quiz_id"].(string)
		removed, e := s.Lib.Courses.UndoDeskQuiz(ctx, digest([]byte(strings.TrimPrefix(r.ID, "receipt-"))), id)
		if e != nil {
			return nil, e
		}
		if !removed {
			return []string{id}, nil
		}
		if s.Bus != nil {
			s.quizzesChanged(id)
		}
		return nil, nil
	case "bind_canvas_course":
		return s.undoBindCourse(ctx, r, receipt)
	case "request_lecture_transcribe", "request_lecture_download":
		var jobs []string
		b, e := json.Marshal(receipt["job_ids"])
		if e != nil {
			return nil, e
		}
		if e = json.Unmarshal(b, &jobs); e != nil {
			return nil, e
		}
		var kept []string
		for _, id := range jobs {
			if s.Jobs == nil {
				kept = append(kept, id)
				continue
			}
			undone, e := s.Jobs.UndoDeskDownload(ctx, strings.TrimPrefix(r.ID, "receipt-"), id)
			if e != nil {
				return nil, e
			}
			if !undone {
				kept = append(kept, id)
			}
		}
		return kept, nil
	case "request_material_prepare":
		rel, _ := receipt["path"].(string)
		if receipt["created"] == false {
			return nil, nil
		}
		version, _ := receipt["entry_version"].(string)
		if version != "" {
			ok, e := s.Lib.Boards.UndoDeskTranscript(ctx, r.Canvas, rel, version, r.ID)
			if e != nil {
				return nil, e
			}
			if ok {
				s.notifyDeskFolder(r.Canvas)
				return nil, nil
			}
		}
		return []string{rel}, nil
	case "open_canvas":
		if r.Canvas != s.focusCanvas(s.activeDesk()) {
			return []string{r.Canvas}, nil
		}
		s.restoreDeskNavigation(r)
		return nil, nil
	}
	return []string{r.Name}, nil
}

// The UI can safely pop only the route pushed on behalf of this action.
func (s *Server) restoreDeskNavigation(r deskReceipt) {
	if s.Bus != nil && r.Canvas == s.focusCanvas(s.activeDesk()) {
		s.Bus.Publish("desk_restore_canvas", map[string]any{"request_id": strings.TrimPrefix(r.ID, "receipt-")})
	}
}
