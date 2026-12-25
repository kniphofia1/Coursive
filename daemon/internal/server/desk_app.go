package server

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"fmt"
	"maps"
	"net"
	"net/http"
	"os"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/asr"
	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// Catalog grants can discover metadata and queue requests. A second grant is
// issued for a particular foreground view and is invalidated by a focus change.
type appCapability uint8

const (
	catalogMetadata appCapability = 1 << iota
	requestReview
	workspaceContent
)

func toolCapability(name string) appCapability { return deskPolicies[name].capability }

func (s *Server) deskPolicyFor(name string) deskPolicy {
	if approved, ok := deskPolicies[name]; ok {
		return approved
	}
	return s.draftDeskTools[name]
}

const (
	canvasIdle               = 30 * time.Minute
	workspaceLifetime        = 2 * time.Hour
	trustedWorkspaceLifetime = 4 * time.Hour
)

type appGrant struct {
	ReceiptID                   string
	Headless                    bool
	Trusted                     bool
	Caps                        appCapability
	Session, Canvas, View, Task string
	IssuedAt, Until             time.Time
}
type appBridge struct {
	trustPath   string
	trust       deskTrustPolicy
	audit       deskAudit
	mu          sync.Mutex
	pair        [32]byte
	enabled     bool
	grants      map[[32]byte]appGrant
	actions     map[string]*appAction
	proofs      evidenceStore
	download    func(context.Context, string, []string) ([]store.Job, error)
	parser      board.MaterialParser
	localSpeech asr.Engine
}
type appAction struct {
	OwnerReviewed                          bool             `json:"-"`
	RememberCloud                          bool             `json:"can_remember_cloud,omitempty"`
	Journal                                string           `json:"-"`
	RememberCanvas                         bool             `json:"remember_canvas,omitempty"`
	Trusted                                bool             `json:"-"`
	Phase                                  string           `json:"phase,omitempty"`
	Challenge                              string           `json:"challenge,omitempty"`
	Upload                                 string           `json:"upload_destination,omitempty"`
	Prepare                                *deskPreparation `json:"preparation,omitempty"`
	cancel                                 context.CancelFunc
	permit                                 chan struct{}
	ID                                     string                   `json:"request_id"`
	Name                                   string                   `json:"action"`
	State                                  string                   `json:"state"`
	Caller                                 string                   `json:"caller"`
	Input                                  json.RawMessage          `json:"input"`
	Target                                 string                   `json:"canvas_id,omitempty"`
	Receipt                                map[string]any           `json:"receipt,omitempty"`
	Failure                                string                   `json:"reason,omitempty"`
	Session, Nonce, Previous, PreviousView string                   `json:"-"`
	Deadline                               time.Time                `json:"-"`
	Approved                               bool                     `json:"approved"`
	Undone                                 bool                     `json:"-"`
	Binding                                map[string]any           `json:"-"`
	ImportSources                          []board.DeskImportSource `json:"-"`
	View                                   string                   `json:"-"`
}

func deskLoopback(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		remote, _, e := net.SplitHostPort(r.RemoteAddr)
		host, _, err := net.SplitHostPort(r.Host)
		if err != nil {
			host = strings.Trim(r.Host, "[]")
		}
		allowed := func(v string) bool { return v == "127.0.0.1" || v == "::1" }
		if local, ok := r.Context().Value(http.LocalAddrContextKey).(*net.TCPAddr); ok && !allowed(local.IP.String()) {
			writeErr(w, apiError{403, "需要本机连接"})
			return
		}
		if e != nil || !allowed(remote) || !allowed(host) {
			writeErr(w, apiError{403, "需要本机回环地址"})
			return
		}
		w.Header().Set("Cache-Control", "no-store")
		next.ServeHTTP(w, r)
	})
}

func (s *Server) EnableAppBridge(file string) (func(), error) {
	key := rand.Text()
	if err := writeDeskPair(file, s.DeskOrigin, key); err != nil {
		return nil, err
	}
	b := &s.bridge
	b.mu.Lock()
	if err := s.loadDeskTrust(file); err != nil {
		b.mu.Unlock()
		return nil, err
	}
	s.clearBridgeGrantsLocked()
	b.enabled = true
	b.pair = sha256.Sum256([]byte(key))
	b.grants = make(map[[32]byte]appGrant)
	b.actions = make(map[string]*appAction)
	b.mu.Unlock()
	return func() {
		b.mu.Lock()
		if b.pair != sha256.Sum256([]byte(key)) {
			b.mu.Unlock()
			return
		}
		b.enabled = false
		s.clearBridgeGrantsLocked()
		for _, a := range b.actions {
			if a.cancel != nil {
				a.cancel()
			}
		}
		clear(b.actions)
		b.mu.Unlock()
		// A new daemon may already have published its own descriptor.
		var d struct{ Pair string }
		if data, err := os.ReadFile(file); err == nil && json.Unmarshal(data, &d) == nil && d.Pair == key {
			// The in-memory grant was revoked before this best-effort cleanup.
			_ = os.Remove(file)
		}
	}, nil
}

func (s *Server) clearBridgeGrantsLocked() {
	s.desk.mu.Lock()
	for k := range s.bridge.grants {
		delete(s.desk.keys, k)
	}
	s.desk.mu.Unlock()
	clear(s.bridge.grants)
	s.bridge.proofs.mu.Lock()
	clear(s.bridge.proofs.items)
	s.bridge.proofs.mu.Unlock()
}

func appBearer(r *http.Request) [32]byte {
	raw, ok := strings.CutPrefix(r.Header.Get("Authorization"), "Bearer ")
	if !ok {
		return [32]byte{}
	}
	return sha256.Sum256([]byte(raw))
}
func (s *Server) activeDesk() deskFocus {
	s.desk.mu.RLock()
	defer s.desk.mu.RUnlock()
	f := s.desk.focus
	if !time.Now().Before(f.until) {
		return deskFocus{}
	}
	return f
}
func (s *Server) focusCanvas(f deskFocus) string {
	return s.canvasForDesk(f.kind, f.id)
}
func (b *appBridge) expire(now time.Time) {
	for k, g := range b.grants {
		if !now.Before(g.Until) {
			delete(b.grants, k)
		}
	}
	for k, a := range b.actions {
		if !now.Before(a.Deadline) && a.State == "pending" {
			a.State = "expired"
			if a.cancel != nil {
				a.cancel()
			}
			if a.Approved && a.Name == "create_canvas" && a.Target != "" {
				a.State = "accepted"
				a.Failure = "已创建画布，前台切换超时"
			}
			b.audit.record(a.Name, a.Target, a.State, actionAuditSummary(a))
		}
		if now.Sub(a.Deadline) > time.Hour {
			delete(b.actions, k)
		}
	}
}

// Caller holds bridge.mu. Legacy and new tools share the same view lease.
func (s *Server) workspaceGrant(session string, f deskFocus, trusted bool) (map[string]any, error) {
	s.desk.mu.Lock()
	defer s.desk.mu.Unlock()
	now := time.Now()
	liveCatalog := false
	for _, g := range s.bridge.grants {
		if g.Session == session && g.View == "" && now.Before(g.Until) {
			liveCatalog = true
			break
		}
	}
	if !liveCatalog {
		return nil, apiError{401, "会话已到期"}
	}
	if s.desk.focus.epoch != f.epoch || !now.Before(s.desk.focus.until) {
		return nil, apiError{409, "画布已切换"}
	}
	v, err := s.issueDeskGrant(nil, deskGrant{Session: session, Kind: f.kind, ID: f.id, View: f.epoch})
	if err != nil {
		return nil, err
	}
	binding := v.(map[string]any)
	key := sha256.Sum256([]byte(binding["key"].(string)))
	g := s.desk.keys[key]
	s.bridge.grants[key] = appGrant{IssuedAt: g.IssuedAt, Trusted: trusted, Caps: catalogMetadata | requestReview | workspaceContent, Session: session, Canvas: s.focusCanvas(f), View: f.epoch, Task: g.Task, Until: g.Expires}
	binding["expires_at"] = s.slideWorkspace(key, now).Unix()
	binding["canvas_id"] = s.focusCanvas(f)
	binding["view"] = f.epoch
	return binding, nil
}

// slideWorkspace updates both tool registries for this workspace only.
// Caller holds bridge.mu and desk.mu; focus and authority must still be live.
func (s *Server) slideWorkspace(key [32]byte, now time.Time) time.Time {
	g := s.bridge.grants[key]
	d := s.desk.keys[key]
	idle, limit := canvasIdle, workspaceLifetime
	if g.Trusted {
		idle, limit = time.Hour, trustedWorkspaceLifetime
	}
	until := now.Add(idle)
	if ceiling := g.IssuedAt.Add(limit); ceiling.Before(until) {
		until = ceiling
	}
	g.Until, d.Expires = until, until
	s.bridge.grants[key], s.desk.keys[key] = g, d
	return until
}

// Caller holds bridge.mu. Polling, owner heartbeats and failed calls never reach here.
func (s *Server) renewWorkspace(w http.ResponseWriter, key [32]byte) bool {
	s.desk.mu.Lock()
	defer s.desk.mu.Unlock()
	now := time.Now()
	g, ok := s.bridge.grants[key]
	d := s.desk.keys[key]
	focus := s.desk.focus
	if !ok || g.View == "" || g.View != focus.epoch || d.View != g.View ||
		!now.Before(focus.until) || !now.Before(g.Until) || !now.Before(d.Expires) {
		return false
	}
	until := s.slideWorkspace(key, now)
	w.Header().Set("X-Coursive-Session-Expires", strconv.FormatInt(until.Unix(), 10))
	return true
}

func (s *Server) deskBridgeSessions(_ http.ResponseWriter, r *http.Request) (any, error) {
	s.bridge.mu.Lock()
	defer s.bridge.mu.Unlock()
	f := s.activeDesk()
	type summary struct {
		ID      string `json:"id"`
		Caller  string `json:"caller"`
		Expires int64  `json:"expires_at"`
	}
	sessions := map[string]summary{}
	now := time.Now()
	if f.epoch != "" && r.URL.Query().Get("canvas_id") == s.focusCanvas(f) {
		for _, g := range s.bridge.grants {
			if g.View == f.epoch && now.Before(g.Until) && g.Until.Unix() > sessions[g.Session].Expires {
				sessions[g.Session] = summary{g.Session, "MCP · " + g.Session[:8], g.Until.Unix()}
			}
		}
	}
	out := make([]summary, 0, len(sessions))
	for _, item := range sessions {
		out = append(out, item)
	}
	sort.Slice(out, func(i, j int) bool { return out[i].ID < out[j].ID })
	return out, nil
}

func (s *Server) attachApp(w http.ResponseWriter, r *http.Request) {
	b := &s.bridge
	b.mu.Lock()
	defer b.mu.Unlock()
	hash := appBearer(r)
	if !b.enabled || subtle.ConstantTimeCompare(hash[:], b.pair[:]) != 1 {
		writeErr(w, apiError{401, "发现授权已失效"})
		return
	}
	b.expire(time.Now())
	if len(b.grants) >= 128 {
		writeErr(w, apiError{429, "会话过多"})
		return
	}
	key, session := rand.Text(), rand.Text()
	now := time.Now()
	until := now.Add(canvasIdle)
	b.grants[sha256.Sum256([]byte(key))] = appGrant{IssuedAt: now, Caps: catalogMetadata | requestReview, Session: session, Until: until}
	out := map[string]any{"key": key, "session": session, "expires_at": until.Unix(), "trust_policy_supported": true, "target_canvas_supported": true, "headless_full": b.trust.Mode == "full"}
	writeJSON(w, 200, out)
}

// Exchanging the current view descriptor retains the catalog session for status polling.
func (s *Server) bindApp(w http.ResponseWriter, r *http.Request) {
	b := &s.bridge
	b.mu.Lock()
	defer b.mu.Unlock()
	g, ok := b.grants[appBearer(r)]
	if !b.enabled || !ok || g.View != "" || !time.Now().Before(g.Until) {
		writeErr(w, apiError{401, "会话已到期"})
		return
	}
	var q struct {
		Pair string `json:"pair"`
	}
	if err := deskBody(w, r, &q); err != nil {
		writeErr(w, err)
		return
	}
	f := s.activeDesk()
	hash := sha256.Sum256([]byte(q.Pair))
	if f.view == "" || subtle.ConstantTimeCompare(hash[:], f.secret[:]) != 1 {
		writeErr(w, apiError{401, "画布已切换"})
		return
	}
	authorized, trusted := b.trust.Mode == "full", false
	for _, previous := range b.grants {
		if previous.Session == g.Session && previous.View == f.epoch && previous.Canvas == s.focusCanvas(f) && previous.Caps&workspaceContent != 0 && time.Now().Before(previous.Until) {
			authorized = true
			trusted = trusted || previous.Trusted
		}
	}
	if !authorized {
		writeErr(w, apiError{403, "请先确认打开目标画布"})
		return
	}
	binding, err := s.workspaceGrant(g.Session, f, trusted)
	if err != nil {
		writeErr(w, err)
		return
	}
	writeJSON(w, 200, binding)
}

func (s *Server) revokeAppSession(_ http.ResponseWriter, r *http.Request) (any, error) {
	b := &s.bridge
	b.mu.Lock()
	defer b.mu.Unlock()
	// The owner can revoke even if this session expired while the menu was open.
	if err := s.changeDeskTrust(deskTrustPolicy{Mode: "ask"}); err != nil {
		return nil, err
	}
	b.audit.record("revoke_session", "", "revoked", "")
	return map[string]bool{"revoked": true}, nil
}

func (s *Server) appTool(w http.ResponseWriter, r *http.Request) {
	b := &s.bridge
	b.mu.Lock()
	defer b.mu.Unlock()
	s.refreshDeskPolicy()
	b.expire(time.Now())
	g, ok := b.grants[appBearer(r)]
	if !b.enabled || !ok || !time.Now().Before(g.Until) {
		writeErr(w, apiError{401, "会话已到期"})
		return
	}
	if g.View != "" && s.activeDesk().epoch != g.View {
		writeErr(w, apiError{401, "已切换画布，请重新授权"})
		return
	}
	name := r.PathValue("tool")
	required := s.deskPolicyFor(name).capability
	if required == 0 {
		writeErr(w, apiError{404, "未知的本机工具"})
		return
	}
	if required == workspaceContent {
		var err error
		g, err = s.resolveDeskTarget(w, r, g)
		if err != nil {
			writeErr(w, studyError(err))
			return
		}
	}
	if g.Caps&required == 0 {
		writeErr(w, apiError{403, "请先确认打开目标画布"})
		return
	}
	if required == workspaceContent {
		pin := s.targetPin(g.Canvas)
		if expect := r.Header.Get("X-Coursive-Target"); expect != "" && expect != pin {
			writeErr(w, apiError{409, "画布或空间已切换，请重新读取"})
			return
		}
		w.Header().Set("X-Coursive-Target", pin)
		w.Header().Set("X-Coursive-Canvas", fmt.Sprintf("%x", g.Canvas))
	}
	result, err := s.trackedDeskTool(w, r, g)
	if err != nil {
		if required == requestReview || name == "import_materials" || name == "organize_folder" || name == "request_material_prepare" {
			b.audit.record(name, g.Canvas, "failed", "")
		}
		writeErr(w, studyError(err))
		return
	}
	if required == workspaceContent && !g.Headless && !s.renewWorkspace(w, appBearer(r)) {
		w.Header().Set("X-Coursive-Lease-Status", "expired")
	}
	writeJSON(w, 200, result)
}
func (s *Server) runAppTool(w http.ResponseWriter, r *http.Request, g appGrant) (any, error) {
	name := r.PathValue("tool")
	switch name {
	case "create_course", "create_lecture":
		return s.courseTool(w, r, g, name)
	case "attach_lecture_materials":
		return s.attachLectureMaterials(w, r, g)
	case "undo_action":
		return s.deskUndoTool(w, r, g)
	case "read_learning_memory", "note_learning_progress":
		return s.memoryTool(w, r, g, name)
	case "list_quizzes", "read_quiz_results", "create_quiz":
		return s.quizTool(w, r, g, name)
	case "bind_canvas_course":
		return s.bindCourse(w, r, g)
	case "list_material_pages", "read_material_page", "read_material_pages_batch":
		return s.inspectMaterial(w, r, g, name)
	case "canvas_map", "get_canvas", "source_slice", "propose", "list_annotations", "read_canvas_region":
		kind, id, err := s.Lib.Boards.ResolveCanvas(g.Canvas)
		if err != nil {
			return nil, err
		}
		ctx, err := deskCtx(r.Context(), kind, id)
		if err != nil {
			return nil, err
		}
		if name == "read_canvas_region" && s.bridge.trust.Mode == "ask" {
			return nil, apiError{403, "请先授权画布画面检视"}
		}
		grant := deskGrant{Session: g.Session, Kind: kind, ID: id, Task: g.Task, View: g.View, Expires: g.Until, External: true, Direct: s.bridge.trust.Mode == "full"}
		if name == "read_canvas_region" {
			s.bridge.mu.Unlock()
			result, e := func() (any, error) { defer s.bridge.mu.Lock(); return s.runDeskTool(w, r, ctx, grant) }()
			if !s.currentWorkspace(r, g) {
				return nil, apiError{401, "画布授权已失效"}
			}
			return result, e
		}
		return s.runDeskTool(w, r, ctx, grant)
	case "list_schedule":
		return s.readDeskSchedule(w, r, g)
	case "request_material_prepare", "propose_schedule", "request_lecture_download", "request_lecture_transcribe":
		return s.stageStudyTask(w, r, g, name)
	case "import_materials", "organize_folder":
		return s.stageDeskFolder(w, r, g, name)
	case "create_canvas", "open_canvas":
		return s.stageAppAction(w, r, g, name)
	case "get_action_status":
		var q struct {
			ID string `json:"request_id"`
		}
		if e := deskBody(w, r, &q); e != nil {
			return nil, e
		}
		if receiptPattern.MatchString(q.ID) {
			rec, e := s.readReceipt(q.ID)
			if e != nil || rec.Result == nil || rec.Undone || (s.bridge.trust.Mode != "full" && (rec.Canvas == "" || !s.trustedDeskTarget(r.Context(), rec.Canvas))) {
				return nil, apiError{404, "操作不存在"}
			}
			if pin := r.Header.Get("X-Coursive-Target"); pin != "" && pin != s.targetPin(rec.Canvas) {
				return nil, board.ErrStudyConflict
			}
			return s.actionProgress(r.Context(), rec.Result), nil
		}
		a := s.bridge.actions[q.ID]
		if a == nil {
			for _, candidate := range s.bridge.actions {
				if candidate.Session == g.Session && candidate.Receipt != nil && candidate.Receipt["request_id"] == q.ID {
					a = candidate
					break
				}
			}
		}
		if a == nil || a.Session != g.Session {
			return nil, apiError{404, "操作不存在"}
		}
		return s.actionProgress(r.Context(), s.actionStatus(a)), nil
	default:
		return s.appCatalog(w, r, g, name)
	}
}
func (s *Server) actionStatus(a *appAction) map[string]any {
	out := map[string]any{"request_id": a.ID, "state": a.State}
	if a.Name == "propose_schedule" {
		out["undo_available"] = a.Receipt["undo_available"] == true && !a.Undone
	}
	if id, ok := a.Receipt["request_id"].(string); ok {
		out["request_id"] = id
	}
	if a.Receipt != nil || a.State != "pending" {
		out["receipt"] = a.Receipt
		out["reason"] = a.Failure
	}
	if a.State == "accepted" && a.Binding != nil {
		if f := s.activeDesk(); a.Target == s.focusCanvas(f) && f.epoch == a.Binding["view"] {
			raw, _ := a.Binding["key"].(string)
			if g, ok := s.bridge.grants[sha256.Sum256([]byte(raw))]; ok && time.Now().Before(g.Until) {
				binding := maps.Clone(a.Binding)
				binding["expires_at"] = g.Until.Unix()
				out["binding"] = binding
			}
		}
	}
	return out
}
func (s *Server) documentFor(ctx context.Context, canvas string) (board.StudyDocument, error) {
	k, id, e := s.Lib.Boards.ResolveCanvas(canvas)
	if e != nil {
		return board.StudyDocument{}, e
	}
	ctx, e = deskCtx(ctx, k, id)
	if e != nil {
		return board.StudyDocument{}, e
	}
	return s.Lib.Boards.StudyCanvas(ctx, id)
}

func (s *Server) foregroundActions(_ http.ResponseWriter, _ *http.Request) (any, error) {
	b := &s.bridge
	b.mu.Lock()
	defer b.mu.Unlock()
	b.expire(time.Now())
	out := []appAction{}
	for _, a := range b.actions {
		if a.State == "pending" && a.Phase != "working" {
			item := *a
			item.RememberCanvas = b.trust.Mode == "canvas"
			item.RememberCloud = b.trust.Mode == "full" && a.Prepare != nil && a.Prepare.Course != ""
			out = append(out, item)
		}
	}
	return out, nil
}
func (s *Server) publishAction(a *appAction) {
	if a.Journal != "" && a.State == "accepted" {
		if err := s.recordAcceptedAction(a); err != nil {
			a.Failure = "操作已执行，回执等待恢复"
		}
	}
	target := a.Target
	if a.Name == "open_canvas" && target == "" {
		var q lifecycleInput
		if json.Unmarshal(a.Input, &q) == nil {
			target = q.Canvas
		}
	}
	s.bridge.audit.record(a.Name, target, a.State, actionAuditSummary(a))
	if s.Bus != nil {
		s.Bus.Publish("desk_action", map[string]string{"request_id": a.ID, "state": a.State})
	}
}
func (s *Server) finishBridgeNavigation() {
	b := &s.bridge
	b.mu.Lock()
	defer b.mu.Unlock()
	b.expire(time.Now())
	f := s.activeDesk()
	if f.view == "" {
		return
	}
	for _, a := range b.actions {
		if a.State != "pending" || !a.Approved || a.Target != s.focusCanvas(f) {
			continue
		}
		doc, err := s.documentFor(context.Background(), a.Target)
		if err != nil {
			continue
		}
		binding, err := s.workspaceGrant(a.Session, f, a.Trusted)
		if err != nil {
			continue
		}
		a.Binding = binding
		a.State = "accepted"
		if a.Receipt == nil {
			a.Receipt = map[string]any{}
		}
		a.Receipt["canvas_id"], a.Receipt["base"] = a.Target, doc.BaseHash
		s.publishAction(a)
	}
}

type lifecycleInput struct {
	RequestID string `json:"request_id,omitempty"`
	Title     string `json:"title,omitempty"`
	Course    string `json:"course_id,omitempty"`
	Canvas    string `json:"canvas_id,omitempty"`
	Open      *bool  `json:"open_in_app,omitempty"`
}

func (s *Server) stageAppAction(w http.ResponseWriter, r *http.Request, g appGrant, name string) (any, error) {
	var q lifecycleInput
	if err := deskBody(w, r, &q); err != nil {
		return nil, err
	}
	if g.View != "" && (name == "create_canvas" || q.Canvas != g.Canvas) {
		return nil, apiError{403, "画布授权仅限当前画布"}
	}
	if name == "create_canvas" {
		if strings.TrimSpace(q.Title) == "" || len([]rune(q.Title)) > 160 || q.Canvas != "" {
			return nil, board.ErrStudyInvalid
		}
		if q.Course != "" {
			if _, e := s.St.Course(r.Context(), q.Course); e != nil {
				return nil, apiError{404, "课程不存在"}
			}
		}
	} else {
		summary, e := s.Lib.Boards.CanvasSummaryOf(r.Context(), q.Canvas)
		if e != nil {
			return nil, e
		}
		q.Title = summary.Title
	}
	nonce := q.RequestID
	q.RequestID = ""
	a, err := s.registerAppAction(g, name, nonce, q)
	if err != nil {
		return nil, err
	}
	policy := s.bridge.trust
	authorized := policy.Mode == "full"
	if name == "open_canvas" {
		sameLease := g.Caps&workspaceContent != 0 && g.Canvas == q.Canvas
		remembered := policy.Mode == "canvas" && (q.Canvas == policy.Canvas ||
			(policy.Course != "" && s.checkCourse(r.Context(), q.Canvas, policy.Course) == nil))
		authorized = authorized || sameLease || remembered
	}
	if authorized && a.State == "pending" && !a.Approved {
		a.Trusted = g.Trusted
		if err := s.applyAppAction(r.Context(), a); err != nil {
			if a.Target == "" || a.Name != "create_canvas" {
				delete(s.bridge.actions, a.ID)
			}
			return nil, err
		}
	}
	return s.actionStatus(a), nil
}
func (s *Server) registerAppAction(g appGrant, name, nonce string, input any) (*appAction, error) {
	if len(nonce) > 128 {
		return nil, board.ErrStudyLimit
	}
	data, e := json.Marshal(input)
	if e != nil {
		return nil, e
	}
	sessionActions := 0
	for _, a := range s.bridge.actions {
		if a.Session == g.Session {
			sessionActions++
		}
		if nonce == "" || a.Session != g.Session || a.Name != name || a.Nonce != nonce || ((name == "organize_folder" || name == "import_materials") && a.Target != g.Canvas) {
			continue
		}
		if string(a.Input) == string(data) {
			return a, nil
		}
		if nonce != "" {
			return nil, board.ErrStudyConflict
		}
	}
	if sessionActions >= 256 || len(s.bridge.actions) >= 4096 {
		return nil, apiError{429, "前台操作过多"}
	}
	id := rand.Text()
	if g.ReceiptID != "" {
		id = strings.TrimPrefix(g.ReceiptID, "receipt-")
	}
	a := &appAction{ID: id, Journal: g.ReceiptID, Name: name, State: "pending", Caller: "MCP · " + g.Session[:8], Session: g.Session, Nonce: nonce, View: g.View, Input: data, Deadline: time.Now().Add(5 * time.Minute), Target: g.Canvas}
	if name == "create_canvas" {
		a.Target = ""
	}
	s.bridge.actions[a.ID] = a
	if name == "create_canvas" || name == "open_canvas" {
		s.publishAction(a)
	}
	return a, nil
}
func (s *Server) decideAppAction(w http.ResponseWriter, r *http.Request) (any, error) {
	b := &s.bridge
	b.mu.Lock()
	defer b.mu.Unlock()
	b.expire(time.Now())
	a := b.actions[r.PathValue("id")]
	if r.PathValue("decision") == "undo" && strings.HasPrefix(r.PathValue("id"), "receipt-") {
		return s.undoReceipt(r.Context(), r.PathValue("id"), nil)
	}
	if r.PathValue("decision") == "undo" {
		if id, ok := strings.CutPrefix(r.PathValue("id"), "schedule-"); ok {
			result, err := s.undoDeskSchedule(r.Context(), id)
			if err == nil && b.actions[id] != nil {
				b.actions[id].Undone = true
			}
			return result, err
		}
	}
	if a == nil && r.PathValue("decision") == "undo" {
		return s.undoFolder(r.Context(), r.PathValue("id"))
	}
	if a == nil {
		return nil, apiError{404, "操作不存在"}
	}
	switch r.PathValue("decision") {
	case "consent":
		return s.decideCloud(w, r, a)
	case "dismiss":
		if a.State == "pending" && !a.Approved {
			a.State = "dismissed"
			if a.cancel != nil {
				a.cancel()
			}
			s.publishAction(a)
		}
	case "accept":
		if a.State == "pending" && !a.Approved {
			if a.Name == "open_canvas" || a.Name == "create_canvas" {
				var choice struct {
					Trusted bool `json:"trust_canvas"`
				}
				if r.ContentLength != 0 {
					if err := deskBody(w, r, &choice); err != nil {
						return nil, err
					}
				}
				a.Trusted = choice.Trusted
			}
			a.OwnerReviewed = true
			if err := s.applyAppAction(r.Context(), a); err != nil {
				return nil, err
			}
			// An explicit review remembers that target only. Course-wide access
			// is a separate owner choice in Settings.
			if b.trust.Mode == "canvas" && (a.Name == "open_canvas" || (a.Name == "create_canvas" && a.State != "accepted")) && a.Target != "" {
				p := b.trust
				p.Canvas = a.Target
				if err := b.saveTrust(p); err != nil {
					return nil, err
				}
			}
		}
	case "undo":
		if a.Name == "import_materials" || a.Name == "organize_folder" || a.Name == "attach_lecture_materials" {
			id, _ := a.folderIdentity()
			return s.undoFolder(r.Context(), id)
		}
		if a.State != "accepted" {
			return nil, board.ErrStudyConflict
		}
		if a.Name == "propose_schedule" {
			if a.Receipt["undo_available"] != true {
				return nil, apiError{409, "此回执未创建日程"}
			}
			result, err := s.undoDeskSchedule(r.Context(), a.ID)
			if err == nil {
				a.Undone = true
			}
			return result, err
		}
		if !a.Undone {
			if a.Name != "open_canvas" && a.Name != "create_canvas" {
				return nil, board.ErrStudyConflict
			}
			if a.Binding == nil {
				a.Undone = true
				return map[string]any{"undone": true, "retained_canvas": a.Target}, nil
			}
			if a.Target != "" && s.focusCanvas(s.activeDesk()) != a.Target {
				return nil, board.ErrStudyConflict
			}
			a.Undone = true
			return map[string]any{"undone": true, "restore_canvas": a.Previous}, nil
		}
	default:
		return nil, board.ErrStudyInvalid
	}
	return map[string]any{"request_id": a.ID, "state": a.State, "phase": a.Phase, "undo_available": a.Name == "propose_schedule" && a.Receipt["undo_available"] == true && !a.Undone || a.Name == "open_canvas" || a.Name == "create_canvas" || a.Name == "import_materials" || a.Name == "organize_folder", "open": a.Approved && a.State == "pending", "canvas_id": a.Target, "receipt": a.Receipt}, nil
}
func (s *Server) queueLocalWrite(ctx context.Context, g appGrant, name, request string, input any) (any, error) {
	a, e := s.registerAppAction(g, name, request, input)
	if e != nil {
		return nil, e
	}
	if a.State == "pending" {
		if s.bridge.trust.Mode == "full" {
			if e = s.applyAppAction(ctx, a); e != nil {
				return nil, e
			}
		} else {
			s.publishAction(a)
		}
	}
	return s.actionStatus(a), nil
}
func (s *Server) applyAppAction(ctx context.Context, a *appAction) error {
	switch a.Name {
	case "bind_canvas_course", "note_learning_progress", "create_quiz", "create_course", "create_lecture":
		var err error
		if a.Name == "bind_canvas_course" {
			err = s.applyBindCourse(ctx, a)
		} else if a.Name == "note_learning_progress" {
			err = s.applyDeskMemory(ctx, a)
		} else if a.Name == "create_quiz" {
			err = s.applyDeskQuiz(ctx, a)
		} else {
			err = s.applyDeskCourse(ctx, a)
		}
		if err != nil {
			return err
		}
		a.State = "accepted"
		a.Approved = true
		s.publishAction(a)
		return nil
	case "request_material_prepare", "request_lecture_download", "request_lecture_transcribe", "propose_schedule":
		return s.applyStudyTask(ctx, a)
	}
	if a.Name == "import_materials" || a.Name == "organize_folder" || a.Name == "attach_lecture_materials" {
		return s.applyDeskFolder(ctx, a)
	}
	var q lifecycleInput
	if err := json.Unmarshal(a.Input, &q); err != nil {
		return err
	}
	for _, other := range s.bridge.actions {
		if other != a && other.State == "pending" && other.Approved {
			return apiError{409, "请先完成当前画布切换"}
		}
	}
	previous := s.activeDesk()
	a.Previous = s.focusCanvas(previous)
	a.PreviousView = previous.epoch
	if a.Name == "create_canvas" {
		var packs []string
		if q.Course != "" {
			packs = []string{q.Course}
		}
		if a.Target == "" {
			summary, e := s.Lib.Boards.CreateDeskCanvas(ctx, a.ID, q.Title, packs)
			if e != nil {
				return e
			}
			a.Target = summary.ID
			if s.Bus != nil {
				s.canvasChanged(a.Target)
			}
		}
	} else if a.Name == "open_canvas" {
		a.Target = q.Canvas
	} else {
		return errors.New("未知前台操作")
	}
	doc, e := s.documentFor(ctx, a.Target)
	if e != nil {
		return e
	}
	a.Approved = true
	a.Receipt = map[string]any{"canvas_id": a.Target, "base": doc.BaseHash}
	if a.Name == "create_canvas" {
		image, e := s.Lib.Courses.DeskCreationImage(ctx, "canvas", a.Target)
		if e != nil {
			return e
		}
		a.Receipt["created_hash"] = image
	}
	if a.Name == "create_canvas" && q.Open != nil && !*q.Open {
		a.State = "accepted"
	} else if a.Target == s.focusCanvas(previous) {
		binding, e := s.workspaceGrant(a.Session, previous, a.Trusted)
		if e != nil {
			return e
		}
		a.Binding = binding
		a.State = "accepted"
	}
	s.publishAction(a)
	return nil
}
