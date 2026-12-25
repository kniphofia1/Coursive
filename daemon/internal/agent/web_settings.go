package agent

import (
	"bytes"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"regexp"
	"strings"

	"golang.org/x/net/http/httpguts"
)

var modelSettingPath = regexp.MustCompile(`^/providers/([a-zA-Z0-9][a-zA-Z0-9._-]{0,40})(/key)?$`)

func (h *WebHost) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	path := strings.TrimPrefix(r.URL.Path, "/agent")
	match := modelSettingPath.FindStringSubmatch(path)
	discover := path == "/discover" && r.Method == http.MethodPost
	if !discover && (match == nil || (r.Method != http.MethodPut && r.Method != http.MethodDelete)) {
		h.WebTransport.ServeHTTP(w, r)
		return
	}
	w.Header().Set("Content-Type", "application/json")
	w.Header().Set("Cache-Control", "no-store")
	fail := func(status int, message string) {
		w.WriteHeader(status)
		json.NewEncoder(w).Encode(map[string]string{"error": message})
	}
	if h.SettingsKey == "" || subtle.ConstantTimeCompare([]byte(r.Header.Get("X-Coursive-Settings")), []byte(h.SettingsKey)) != 1 {
		fail(403, "provider settings require the application")
		return
	}
	var form map[string]json.RawMessage
	if r.Method != http.MethodDelete {
		body, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 1<<20))
		var tooLarge *http.MaxBytesError
		if errors.As(err, &tooLarge) {
			fail(http.StatusRequestEntityTooLarge, "provider settings too large")
			return
		}
		if err != nil || json.Unmarshal(body, &form) != nil || form == nil {
			fail(400, "invalid provider settings")
			return
		}
	}
	id := rawString(form, "provider")
	if match != nil {
		id = match[1]
	}
	g := h.Grants
	release, err := g.beginEdit(r.Context())
	if err != nil {
		return
	}
	defer release()
	var grant providerGrant
	if r.Method == http.MethodDelete {
		if err := g.store(id, grant); err != nil {
			fail(503, "could not revoke provider")
			return
		}
	} else {
		var err error
		grant, err = h.prepareGrant(id, form, discover, match != nil && match[2] == "")
		if err != nil {
			fail(400, err.Error())
			return
		}
		if discover {
			g.mu.Lock()
			g.discovery[grant.Reference] = grant
			g.mu.Unlock()
			defer func() { g.mu.Lock(); delete(g.discovery, grant.Reference); g.mu.Unlock() }()
		}
	}

	body, err := json.Marshal(form)
	if err != nil {
		fail(400, "invalid provider settings")
		return
	}
	req, err := http.NewRequestWithContext(r.Context(), r.Method, h.Origin+path, bytes.NewReader(body))
	if err != nil {
		fail(400, "invalid provider request")
		return
	}
	resp, err := h.roundTrip(req)
	if err != nil {
		fail(503, "assistant unavailable")
		return
	}
	defer resp.Body.Close()
	if resp.StatusCode/100 == 2 && !discover && r.Method == http.MethodPut {
		if err := g.store(id, grant); err != nil {
			fail(503, "could not save provider settings")
			return
		}
	}
	w.WriteHeader(resp.StatusCode)
	// A downstream write failure can only end this committed response.
	// Closing its body above cancels any still-running host request.
	io.Copy(w, resp.Body)
}

func (h *WebHost) prepareGrant(id string, form map[string]json.RawMessage, discover, custom bool) (providerGrant, error) {
	g := h.Grants
	g.mu.RLock()
	grant := g.saved[id]
	g.mu.RUnlock()
	rawBase := rawString(form, "base_url")
	if discover && rawBase == "" {
		rawBase = grant.BaseURL
	}
	if rawBase != "" {
		base, err := providerURL(rawBase)
		if err != nil || base.RawQuery != "" || modelOrigin(base) == h.Origin {
			return providerGrant{}, errors.New("invalid model endpoint")
		}
		origin := modelOrigin(base)
		if len(grant.Origins) != 1 || grant.Origins[0] != origin {
			grant = providerGrant{Origins: []string{origin}}
		}
		grant.BaseURL = rawBase
		if discover {
			form["base_url"], _ = json.Marshal(rawBase) // Strings are always JSON-encodable.
			prefix := strings.TrimRight(origin+base.EscapedPath(), "/")
			grant.ListURLs = []string{prefix + "/models", prefix + "/v1/models"}
		}
	} else if custom || discover {
		return providerGrant{}, errors.New("supply the provider endpoint")
	}
	if len(grant.Origins) == 0 {
		grant.Origins = g.builtin[id]
	}
	if len(grant.Origins) == 0 {
		return providerGrant{}, errors.New("save the provider endpoint in Settings first")
	}
	if value, ok := form["api_key"]; ok {
		var key string
		if err := json.Unmarshal(value, &key); err != nil || !httpguts.ValidHeaderFieldValue(key) {
			return providerGrant{}, errors.New("invalid provider key")
		}
		key = strings.TrimSpace(key)
		if (!discover || key != "") && key != grant.Secret {
			grant.Secret, grant.Reference = key, ""
		}
	}
	if value, ok := form["headers"]; ok {
		var headers map[string]string
		if err := json.Unmarshal(value, &headers); err != nil {
			return providerGrant{}, errors.New("invalid model headers")
		}
		for k, v := range headers {
			if !httpguts.ValidHeaderFieldName(k) || !httpguts.ValidHeaderFieldValue(v) || !safeModelHeader(k) {
				return providerGrant{}, errors.New("invalid model header")
			}
		}
		grant.Headers = headers
	}
	if custom {
		form["headers"] = json.RawMessage(`{}`)
	}
	if grant.Reference == "" || discover {
		grant.Reference = freshReference(grant.Secret)
	}
	form["api_key"], _ = json.Marshal(grant.Reference) // The reference is a string.
	if !discover && !custom && grant.Secret == "" {
		form["api_key"] = json.RawMessage(`""`)
		// Clearing an API key also retires its reference.
		grant = providerGrant{}
	}
	return grant, nil
}

func rawString(m map[string]json.RawMessage, key string) string {
	var s string
	// Missing or non-string selectors never identify a saved provider.
	if json.Unmarshal(m[key], &s) != nil {
		return ""
	}
	return s
}
