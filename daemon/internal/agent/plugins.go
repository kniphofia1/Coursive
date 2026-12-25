package agent

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/pluginbridge"
	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
)

// maxHostBody bounds an answer the daemon reads from the host.
const maxHostBody = 1 << 20

// ErrNotReady reports a host that is not running.
var ErrNotReady = errors.New("助手未就绪")

// HostError is a non-2xx answer from the host.
type HostError struct {
	Status  int
	Message string
}

func (e *HostError) Error() string { return fmt.Sprintf("助手返回 %d：%s", e.Status, e.Message) }

// Call sends one JSON request to the running host and decodes a 2xx answer
// into out (when non-nil).
func (s *Supervisor) Call(ctx context.Context, method, path string, in, out any) error {
	st := s.Status()
	if st.State != "ready" || st.Port == 0 {
		return ErrNotReady
	}
	return callHost(ctx, http.DefaultClient.Do, fmt.Sprintf("http://127.0.0.1:%d", st.Port), s.Token, method, path, in, out)
}

func callHost(ctx context.Context, send func(*http.Request) (*http.Response, error), origin, token, method, path string, in, out any) error {
	var body io.Reader
	if in != nil {
		b, err := json.Marshal(in)
		if err != nil {
			return err
		}
		body = bytes.NewReader(b)
	}
	req, err := http.NewRequestWithContext(ctx, method, origin+path, body)
	if err != nil {
		return err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	res, err := send(req)
	if err != nil {
		return err
	}
	defer res.Body.Close()
	data, err := io.ReadAll(io.LimitReader(res.Body, maxHostBody+1))
	if err != nil {
		return err
	}
	if len(data) > maxHostBody {
		return &HostError{Status: http.StatusBadGateway, Message: "助手响应过大"}
	}
	if res.StatusCode/100 != 2 {
		var e struct {
			Error string `json:"error"`
		}
		if json.Unmarshal(data, &e) != nil {
			e.Error = http.StatusText(res.StatusCode)
		}
		return &HostError{Status: res.StatusCode, Message: e.Error}
	}
	if out == nil {
		return nil
	}
	return json.Unmarshal(data, out)
}

// Plugins supplies the resolved catalog to the app, inspector and bridge.
type Plugins struct {
	Agent    AgentTransport
	Builtins func() []pluginfabric.Provider
}

// hostPlugin is the part of the host's plugin view the bridge reads.
type hostPlugin struct {
	Title    string                     `json:"title"`
	Requires []pluginfabric.Requirement `json:"requires"`
	Provides []struct {
		Service string `json:"service"`
		Version string `json:"version"`
	} `json:"provides"`
	ID          string `json:"id"`
	Schema      int    `json:"schema"`
	State       string `json:"state"`
	Permissions []struct {
		ID string `json:"id"`
	} `json:"permissions"`
	NeedsPermissions []struct {
		ID string `json:"id"`
	} `json:"needs_permissions"`
	Contributes struct {
		Slots []struct {
			ID     string `json:"id"`
			Target string `json:"target"`
		} `json:"slots"`
		Actions []struct {
			ID         string               `json:"id"`
			Title      string               `json:"title"`
			Permission string               `json:"permission"`
			Write      bool                 `json:"write"`
			Params     *pluginbridge.Schema `json:"params"`
		} `json:"actions"`
	} `json:"contributes"`
}

// hostStates maps the host's plugin states to the bridge's; anything else is failed.
var hostStates = map[string]string{
	"enabled":       pluginbridge.StateEnabled,
	"disabled":      pluginbridge.StateDisabled,
	"needs_consent": pluginbridge.StateInstalled,
	"error":         pluginbridge.StateFailed,
}

// Plugin reads one plugin's state, granted permissions and v3 actions.
func (p *Plugins) Plugin(ctx context.Context, id string) (pluginbridge.Plugin, bool, error) {
	list, err := p.Resolved(ctx)
	if err != nil {
		return pluginbridge.Plugin{}, false, err
	}
	for _, h := range list.entries {
		if h.ID != id {
			continue
		}
		state, ok := hostStates[h.State]
		if !ok {
			state = pluginbridge.StateFailed
		}
		out := pluginbridge.Plugin{ID: h.ID, State: state, Permissions: h.grants()}
		if h.Schema == 3 {
			for _, r := range h.Requires {
				if r.Service == "speech.speak" {
					out.Speech = true
				}
			}
			out.Slots = map[string]string{}
			for _, slot := range h.Contributes.Slots {
				out.Slots[slot.ID] = slot.Target
			}
			for _, a := range h.Contributes.Actions {
				out.Actions = append(out.Actions, pluginbridge.Action{ID: a.ID, Title: a.Title,
					Permission: a.Permission, Write: a.Write, Params: a.Params})
			}
		}
		return out, true, nil
	}
	return pluginbridge.Plugin{}, false, nil
}

// Execute runs a read action in the host with the arguments, the view state
// and what is left of the deadline.
func (p *Plugins) Execute(ctx context.Context, call pluginbridge.Call) (pluginbridge.Result, error) {
	state, args := call.State, call.Request.Args
	if state == nil {
		state = map[string]any{}
	}
	if args == nil {
		args = map[string]any{}
	}
	in := map[string]any{"args": args, "state": state, "viewId": call.Request.ViewID,
		"instanceId": call.Request.InstanceID, "deadlineMs": max(time.Until(call.Deadline).Milliseconds(), 1)}
	if call.Approved != "" {
		// Only the bridge sets this, after the user approved the proposal.
		in["approved"] = call.Approved
	}
	var result pluginbridge.Result
	path := "/plugins/" + url.PathEscape(call.Plugin.ID) + "/bridge/" + url.PathEscape(call.Action.ID)
	err := p.Agent.Call(ctx, http.MethodPost, path, in, &result)
	var he *HostError
	switch {
	case err == nil:
		return result, nil
	case errors.Is(err, ErrNotReady):
		return result, &pluginbridge.Error{Code: pluginbridge.CodeUnavailable, Message: err.Error(), Recoverable: true}
	case errors.As(err, &he):
		return result, hostActionErr(call, he)
	}
	return result, err
}

// WebPage reads a web-ui page's resources from the host, which checks them
// against the index it recorded at install (`GET /plugins/{id}/web/{pageId}`).
func (p *Plugins) WebPage(ctx context.Context, pluginID, pageID string) (pluginfabric.WebUIBundle, error) {
	var bundle pluginfabric.WebUIBundle
	path := "/plugins/" + url.PathEscape(pluginID) + "/web/" + url.PathEscape(pageID)
	if err := p.Agent.Call(ctx, http.MethodGet, path, nil, &bundle); err != nil {
		var he *HostError
		if errors.As(err, &he) {
			return bundle, errors.New(he.Message)
		}
		return bundle, err
	}
	return bundle, nil
}

// ApprovalMode is the assistant's approval mode (docs/specs/0016-agent-acts.md),
// recorded on every write proposal.
func (p *Plugins) ApprovalMode(ctx context.Context) (string, error) {
	var prefs struct {
		Approval string `json:"approval"`
	}
	if err := p.Agent.Call(ctx, http.MethodGet, "/prefs", nil, &prefs); err != nil {
		return "", err
	}
	return prefs.Approval, nil
}

// hostActionErr names a host refusal with the bridge's codes.
func hostActionErr(call pluginbridge.Call, he *HostError) *pluginbridge.Error {
	details := map[string]any{"pluginId": call.Plugin.ID, "actionId": call.Action.ID, "status": he.Status}
	e := &pluginbridge.Error{Code: pluginbridge.CodeInternal, Message: he.Message, Details: details}
	switch he.Status {
	case http.StatusNotFound:
		e.Code = pluginbridge.CodeUnknownAction
	case http.StatusConflict:
		// The plugin was disabled or failed after the registry read.
		e.Code, e.Recoverable = pluginbridge.CodePluginInactive, true
	case http.StatusBadGateway:
		e.Code = pluginbridge.CodeInvalidResult
	case http.StatusGatewayTimeout:
		e.Code, e.Recoverable = pluginbridge.CodeDeadlineExceeded, true
	}
	if e.Message == "" {
		e.Message = he.Error()
	}
	return e
}

// PublishInk uses the active process's subscription hint only to suppress
// traffic. The host rechecks the grants and handlers at delivery.
func (s *Supervisor) PublishInk(ctx context.Context, event pluginfabric.InkEvent) {
	s.mu.Lock()
	observers, st := s.inkObservers, s.status
	s.mu.Unlock()
	if observers == nil || !observers.Load() || st.State != "ready" || st.Port == 0 {
		return
	}
	// Ink is already durable. Replaying a failed notification could duplicate
	// a plugin reaction, so delivery is best effort.
	_ = callHost(ctx, http.DefaultClient.Do, fmt.Sprintf("http://127.0.0.1:%d", st.Port), s.Token, http.MethodPost, "/events/card-ink", event, nil)
}
