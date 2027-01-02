package server

import (
	"cmp"
	"context"
	"crypto/rand"
	"database/sql"
	_ "embed"
	"encoding/json"
	"errors"
	"maps"
	"math"
	"net/http"
	"os"
	"regexp"
	"slices"
	"strings"
	"time"
)

// capability is one row of agent/src/tool-registry/capabilities.json, which is
// where to change it (docs/specs/0061-capability-gateway.md).
type capability struct {
	ID     string `json:"id"`
	Title  string `json:"title"`
	Effect string `json:"effect"`
	// Where names the page on which only the learner can do this.
	Where string `json:"where,omitempty"`
	// Tools are the external tools that already do this.
	Tools []string `json:"tools,omitempty"`
	// A callable capability runs either Op in a window or directly in the daemon.
	Op     string     `json:"op,omitempty"`
	Daemon bool       `json:"daemon,omitempty"`
	Input  *argSchema `json:"input,omitempty"`
	// Remote is what another device of the same owner may ask for.
	Remote *argSchema `json:"remote,omitempty"`
}

//go:embed capabilities_gen.json
var capabilityRegistry []byte

var capabilities = func() (rows []capability) {
	if err := json.Unmarshal(capabilityRegistry, &rows); err != nil {
		panic(err)
	}
	return rows
}()

// argSchema is the part of JSON Schema that the registry uses. An object never
// takes a property it does not list.
type argSchema struct {
	Type        string                `json:"type"`
	Title       string                `json:"title,omitempty"`
	Description string                `json:"description,omitempty"`
	Enum        []string              `json:"enum,omitempty"`
	Pattern     string                `json:"pattern,omitempty"`
	MaxLength   *int                  `json:"maxLength,omitempty"`
	Minimum     *float64              `json:"minimum,omitempty"`
	Maximum     *float64              `json:"maximum,omitempty"`
	Items       *argSchema            `json:"items,omitempty"`
	MinItems    *int                  `json:"minItems,omitempty"`
	MaxItems    *int                  `json:"maxItems,omitempty"`
	Properties  map[string]*argSchema `json:"properties,omitempty"`
	Required    []string              `json:"required,omitempty"`
}

// problem says what is wrong with value, or returns "".
func (s *argSchema) problem(name string, value any) string {
	switch v := value.(type) {
	case map[string]any:
		if s.Type != "object" {
			break
		}
		for _, key := range s.Required {
			if _, ok := v[key]; !ok {
				return "缺少 " + key
			}
		}
		for key, item := range v {
			p := s.Properties[key]
			if p == nil {
				return "不支持的参数 " + key
			}
			if why := p.problem(key, item); why != "" {
				return why
			}
		}
		return ""
	case []any:
		if s.Type != "array" || s.Items == nil || (s.MinItems != nil && len(v) < *s.MinItems) || (s.MaxItems != nil && len(v) > *s.MaxItems) {
			break
		}
		for _, item := range v {
			if why := s.Items.problem(name, item); why != "" {
				return why
			}
		}
		return ""
	case string:
		limit := 256
		if s.MaxLength != nil {
			limit = *s.MaxLength
		}
		if s.Type != "string" || len(v) > limit {
			break
		}
		if len(s.Enum) > 0 && !slices.Contains(s.Enum, v) {
			return name + " 只能是 " + strings.Join(s.Enum, "、")
		}
		if s.Pattern != "" && !regexp.MustCompile(s.Pattern).MatchString(v) {
			break
		}
		return ""
	case bool:
		if s.Type == "boolean" {
			return ""
		}
	case float64:
		if s.Type == "integer" && v != math.Trunc(v) || s.Type != "integer" && s.Type != "number" || (s.Minimum != nil && v < *s.Minimum) || (s.Maximum != nil && v > *s.Maximum) {
			break
		}
		return ""
	}
	return name + " 的值无效"
}

// externalUse says how an external assistant does this: by calling it, with
// one of its tools, or not at all because only the learner may. It is empty
// for what external assistants cannot do yet.
func (c *capability) externalUse() string {
	switch {
	case c.Effect == "human":
		return "learner_only"
	case c.Op != "" || c.Daemon:
		return "call_capability"
	case len(c.Tools) > 0:
		return "tool"
	}
	return ""
}

// refusal says why an external assistant may not call c under this trust mode,
// or returns "".
func (c *capability) refusal(trust string) string {
	switch c.externalUse() {
	case "learner_only":
		return "这项操作只能由用户在 Coursive 中完成"
	case "tool":
		return "请改用工具 " + strings.Join(c.Tools, "、")
	case "":
		return "这项能力还没有开放给外部助手"
	}
	if trust != "full" {
		return "需要用户在 Coursive 的外部助手权限中选择完全信任"
	}
	return ""
}

func findCapability(id string) (*capability, error) {
	for i := range capabilities {
		if capabilities[i].ID == id {
			return &capabilities[i], nil
		}
	}
	return nil, apiError{404, "没有这项能力，请用 find_capabilities 查找"}
}

type capabilitySummary struct {
	ID     string   `json:"id"`
	Title  string   `json:"title"`
	Effect string   `json:"effect"`
	Use    string   `json:"use"`
	Tools  []string `json:"tools,omitempty"`
	Where  string   `json:"where,omitempty"`
}

func (c *capability) summary() capabilitySummary {
	return capabilitySummary{c.ID, c.Title, c.Effect, c.externalUse(), c.Tools, c.Where}
}

func (s *Server) findCapabilities(w http.ResponseWriter, r *http.Request) (any, error) {
	var q struct {
		Query string `json:"query"`
	}
	if err := deskBody(w, r, &q); err != nil {
		return nil, err
	}
	words := strings.Fields(strings.ToLower(q.Query))
	found := []capabilitySummary{}
	for i := range capabilities {
		c := &capabilities[i]
		text := strings.ToLower(c.ID + " " + c.Title + " " + strings.Join(c.Tools, " "))
		if c.externalUse() != "" && !slices.ContainsFunc(words, func(word string) bool { return !strings.Contains(text, word) }) {
			found = append(found, c.summary())
		}
	}
	return map[string]any{"capabilities": found}, nil
}

func (s *Server) describeCapability(w http.ResponseWriter, r *http.Request) (any, error) {
	var q struct {
		ID string `json:"id"`
	}
	if err := deskBody(w, r, &q); err != nil {
		return nil, err
	}
	c, err := findCapability(q.ID)
	if err != nil {
		return nil, err
	}
	return struct {
		capabilitySummary
		Input *argSchema `json:"input,omitempty"`
	}{c.summary(), c.Input}, nil
}

// capabilityOutcome is what became of a call. RequestID reads it again.
type capabilityOutcome struct {
	uiOutcome
	RequestID string `json:"request_id"`
	Where     string `json:"where,omitempty"`
	// Receipt undoes the change with undo_action, and Previous is what the
	// settings were.
	Receipt  string         `json:"receipt_id,omitempty"`
	Previous map[string]any `json:"previous,omitempty"`
}

// change holds the settings a window changed, inside its receipt.
type change struct {
	Set      map[string]any `json:"set"`
	Previous map[string]any `json:"previous"`
}

// reversible says that a call of c leaves a receipt.
func (c *capability) reversible() bool {
	return c.Effect == "reversible" && c.externalUse() == "call_capability"
}

func reversibleCapability(id string) bool {
	c, err := findCapability(id)
	return err == nil && c.reversible()
}

// callCapability runs one capability for an external assistant. It is called
// with bridge.mu held and releases it while the app works.
func (s *Server) callCapability(w http.ResponseWriter, r *http.Request, g appGrant) (any, error) {
	var q struct {
		ID      string         `json:"id"`
		Args    map[string]any `json:"args"`
		Request string         `json:"request_id"`
		Epoch   string         `json:"expected_epoch"`
	}
	// An edit may carry two 256 KiB bodies, each escaped as JSON.
	if err := deskBodyLimit(w, r, &q, 4<<20); err != nil {
		return nil, err
	}
	c, err := findCapability(q.ID)
	if err != nil {
		return nil, err
	}
	if q.Request == "" {
		q.Request = rand.Text()
	}
	if len(q.Request) > 128 {
		return nil, badRequest("请求编号过长")
	}
	out := capabilityOutcome{RequestID: q.Request, Where: c.Where}
	out.State, out.Reason = "refused", c.refusal(s.bridge.trust.Mode)
	if out.Reason != "" {
		return out, nil
	}
	if q.Args == nil {
		q.Args = map[string]any{}
	}
	if c.Daemon {
		for _, key := range []string{"course_id", "lecture_id", "note_id"} {
			value, supplied := q.Args[key]
			if value == "" || !supplied && slices.Contains(c.Input.Required, key) {
				out.Reason = "缺少 " + key
				return out, nil
			}
		}
	}
	if why := c.Input.problem(c.ID, q.Args); why != "" {
		return nil, badRequest(why)
	}
	op, err := json.Marshal(c.operation(q.Args))
	if err != nil {
		return nil, err
	}
	// Another session or the resident assistant cannot read or repeat this one.
	key := digest([]byte(g.Session + "|" + q.Request))
	id := externalCommand + key[:32]
	var rec deskReceipt
	if c.reversible() {
		// Window commands already share a request namespace. Daemon writes
		// share one on disk so a retry cannot switch to another capability.
		scope := c.ID
		if c.Daemon {
			scope = "call_capability"
		}
		rec.ID = "receipt-" + digest([]byte(scope + "|" + key))[:48]
		rec.Name, rec.InputHash = c.ID, digest(op)
		if done, err := s.replayChange(&rec, id); done != nil || err != nil {
			if done != nil {
				done.RequestID = q.Request
				return *done, nil
			}
			return nil, err
		}
	}
	if c.Daemon {
		err := s.runStudyCapability(r, g, c.ID, op, rec, &out)
		if err == nil && c.Effect != "read" {
			s.bridge.audit.record("call_capability", "", out.State, c.ID)
		}
		return out, err
	}
	if out.Reason, err = s.missingTarget(r.Context(), c, q.Args); err != nil || out.Reason != "" {
		return out, err
	}
	if c.reversible() && rec.Created == 0 {
		if err := s.openReceipt(r.Context(), &rec); err != nil {
			return nil, err
		}
	}
	outcome, err := func() (uiOutcome, error) {
		s.bridge.mu.Unlock()
		defer s.bridge.mu.Lock()
		return s.runInView(r.Context(), uiCommandRequest{ID: id, Epoch: q.Epoch, Op: op}, sessionLabel(g.Session))
	}()
	if err != nil {
		return nil, err
	}
	s.bridge.audit.record("call_capability", "", outcome.State, c.ID)
	if c.reversible() {
		if err := s.closeReceipt(rec.ID, q.Args, &outcome, &out); err != nil {
			return nil, err
		}
	}
	// The learner may have withdrawn the grant while the app worked.
	_, live := s.bridge.grants[appBearer(r)]
	allow, shown := s.externalView(r.Context(), g), []leasedView{}
	for _, v := range outcome.Views {
		if live && allow(&v.uiView) {
			shown = append(shown, v)
		}
	}
	outcome.Views = shown
	out.uiOutcome = outcome
	return out, nil
}

// operation is what the executor receives for a call of c.
func (c *capability) operation(args map[string]any) map[string]any {
	if c.Daemon {
		return args
	}
	switch c.ID {
	case "settings.read":
		change, _ := findCapability("settings.change")
		return map[string]any{"op": c.Op, "read": slices.Sorted(maps.Keys(change.Input.Properties))}
	case "settings.change":
		return map[string]any{"op": c.Op, "set": args}
	}
	op := maps.Clone(args)
	op["op"] = c.Op
	return op
}

// Replay before looking up the target. It may have changed or disappeared.
func (s *Server) replayChange(request *deskReceipt, command string) (*capabilityOutcome, error) {
	rec, err := s.readReceipt(request.ID)
	switch {
	case errors.Is(err, os.ErrNotExist):
		return nil, nil
	case err != nil:
		return nil, err
	case rec.Name != request.Name || rec.InputHash != request.InputHash:
		return nil, apiError{409, "这个请求编号已用于另一项操作"}
	case rec.Result != nil:
		out := &capabilityOutcome{Receipt: rec.ID}
		if values, ok := rec.Result["values"]; ok {
			out.Values, err = json.Marshal(values)
			if err != nil {
				return nil, err
			}
		} else {
			out.Previous = rec.change().Previous
		}
		out.State = "done"
		if rec.Undone {
			out.Reason = "这项更改后来被撤销了"
		}
		return out, nil
	case rec.Note != nil || rec.Outline != nil || !s.commands.has(command):
		out := &capabilityOutcome{}
		out.State, out.Reason = "unknown", "操作中断，请用 "+strings.Split(rec.Name, ".")[0]+".read 查看当前值"
		return out, nil
	}
	*request = rec // The window may still report the outcome of this command.
	return nil, nil
}

// openReceipt records a request before the executor can change anything.
func (s *Server) openReceipt(ctx context.Context, rec *deskReceipt) error {
	now := time.Now()
	if err := s.maintainDeskReceipts(ctx, now, rec.ID, "", deskReceiptLimit); err != nil {
		return err
	}
	rec.Created = now.UnixNano()
	return s.saveReceipt(*rec)
}

// closeReceipt keeps the receipt of a change that was made.
func (s *Server) closeReceipt(id string, set map[string]any, made *uiOutcome, out *capabilityOutcome) error {
	if made.State == "unknown" {
		return nil // The window may still report.
	}
	previous := map[string]any{}
	if made.State != "done" || json.Unmarshal(made.Values, &previous) != nil || len(previous) == 0 {
		return s.discardReceipt(id)
	}
	made.Values = nil
	out.Receipt, out.Previous = id, previous
	rec, err := s.readReceipt(id)
	if err != nil || rec.Result != nil {
		return err
	}
	changed := map[string]any{}
	for key := range previous {
		changed[key] = set[key]
	}
	return s.finishChange(rec, &change{changed, previous}, nil)
}

func (s *Server) discardReceipt(id string) error {
	root, err := s.receiptRoot()
	if err != nil {
		return err
	}
	defer root.Close()
	if err = root.Remove(id + ".json"); errors.Is(err, os.ErrNotExist) {
		return nil
	}
	return err
}

func (s *Server) finishChange(rec deskReceipt, settings *change, values json.RawMessage) error {
	rec.Result = map[string]any{"state": "done", "receipt_id": rec.ID}
	if settings != nil {
		rec.Result["receipt"] = settings
	} else {
		rec.Result["values"] = values
	}
	if err := s.saveReceipt(rec); err != nil {
		return err
	}
	s.receiptEvent(rec)
	return nil
}

func (r *deskReceipt) change() (c change) {
	raw, _ := json.Marshal(r.Result["receipt"])
	_ = json.Unmarshal(raw, &c)
	return c
}

// undoChange restores the values that nobody changed since. It returns the
// titles of the others. It is called with bridge.mu held and releases it
// while the app works.
func (s *Server) undoChange(ctx context.Context, r deskReceipt) ([]string, error) {
	c, err := findCapability(r.Name)
	if err != nil {
		return nil, err
	}
	if c.Daemon {
		return s.undoStudyChange(ctx, r)
	}
	made := r.change()
	op, err := json.Marshal(map[string]any{"op": c.Op, "set": made.Previous, "expected": made.Set})
	if err != nil {
		return nil, err
	}
	outcome, err := func() (uiOutcome, error) {
		s.bridge.mu.Unlock()
		defer s.bridge.mu.Lock()
		return s.runInView(ctx, uiCommandRequest{ID: "undo-" + rand.Text(), Op: op}, "")
	}()
	if err != nil {
		return nil, err
	}
	if outcome.State != "done" && outcome.State != "unchanged" {
		return nil, apiError{409, cmp.Or(outcome.Reason, "应用没有完成撤销，请重试")}
	}
	kept := map[string]any{}
	if len(outcome.Values) > 0 {
		_ = json.Unmarshal(outcome.Values, &kept) // Only names what stayed.
	}
	var titles []string
	for _, key := range slices.Sorted(maps.Keys(kept)) {
		if p := c.Input.Properties[key]; p != nil {
			titles = append(titles, p.Title)
		}
	}
	return titles, nil
}

// missingTarget says what c needs before the app can run it with args.
func (s *Server) missingTarget(ctx context.Context, c *capability, args map[string]any) (string, error) {
	need := func(key string, load func(id string) error) (string, error) {
		id, _ := args[key].(string)
		if id == "" {
			return "缺少 " + key, nil
		}
		err := load(id)
		if errors.Is(err, sql.ErrNoRows) {
			return "找不到 " + key + " 指向的内容", nil
		}
		return "", err
	}
	switch c.Op {
	case "open":
		switch args["target"] {
		case "course":
			return need("course_id", func(id string) error { _, err := s.St.Course(ctx, id); return err })
		case "lecture", "canvas":
			return need("lecture_id", func(id string) error { _, err := s.St.Lecture(ctx, id); return err })
		case "note":
			return need("note_id", func(id string) error { _, err := s.St.Note(ctx, id); return err })
		}
	case "player":
		key := map[any]string{"seek": "seconds", "speed": "rate"}[args["action"]]
		if _, ok := args[key]; key != "" && !ok {
			return "缺少 " + key, nil
		}
	}
	return "", nil
}

func sessionLabel(session string) string { return "MCP · " + session[:min(8, len(session))] }
