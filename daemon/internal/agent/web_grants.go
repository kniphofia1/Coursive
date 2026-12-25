package agent

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"io/fs"
	"maps"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"sync"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

// Model configuration inside WebKit contains only this reference. Secrets and
// their destinations are committed together outside every worker storage root.
type providerGrant struct {
	BaseURL   string
	Reference string
	Origins   []string
	Secret    string
	Headers   map[string]string
	ListURLs  []string `json:",omitempty"`
}
type ProviderGrants struct {
	editing   chan struct{}
	mu        sync.RWMutex
	path      string
	builtin   map[string][]string
	saved     map[string]providerGrant
	discovery map[string]providerGrant
}

func OpenProviderGrants(data string, assets fs.FS) (*ProviderGrants, error) {
	g := &ProviderGrants{path: filepath.Join(data, "ipad-provider-grants.sealed"), saved: map[string]providerGrant{}, discovery: map[string]providerGrant{}}
	catalog, err := fs.ReadFile(assets, "provider-origins.json")
	if err != nil {
		return nil, err
	}
	if err = json.Unmarshal(catalog, &g.builtin); err != nil {
		return nil, err
	}
	sealed, err := os.ReadFile(g.path)
	if errors.Is(err, fs.ErrNotExist) {
		return g, nil
	}
	if err != nil {
		return nil, err
	}
	plain, err := vault.Unseal(string(sealed))
	if err != nil {
		return nil, errors.New("cannot open sealed provider settings")
	}
	if err = json.Unmarshal([]byte(plain), &g.saved); err != nil || g.saved == nil {
		return nil, errors.New("invalid provider settings")
	}
	return g, nil
}

// One edit owns the host update and its sealed record. A queued client
// can leave without waiting for another WebKit response.
func (g *ProviderGrants) beginEdit(ctx context.Context) (func(), error) {
	g.mu.Lock()
	if g.editing == nil {
		g.editing = make(chan struct{}, 1)
	}
	editing := g.editing
	g.mu.Unlock()
	select {
	case <-ctx.Done():
		return nil, ctx.Err()
	case editing <- struct{}{}:
		if err := ctx.Err(); err != nil {
			<-editing
			return nil, err
		}
		return func() { <-editing }, nil
	}
}

func (g *ProviderGrants) store(id string, grant providerGrant) error {
	g.mu.RLock()
	next := maps.Clone(g.saved)
	g.mu.RUnlock()
	if grant.Reference == "" {
		delete(next, id)
	} else {
		next[id] = grant
	}
	plain, err := json.Marshal(next)
	if err != nil {
		return err
	}
	sealed, err := vault.Seal(string(plain))
	if err != nil {
		return err
	}
	if err = filecommit.WriteFile(g.path, []byte(sealed), 0600); err != nil {
		return err
	}
	g.mu.Lock()
	g.saved = next
	g.mu.Unlock()
	return nil
}

func providerURL(raw string) (*url.URL, error) {
	u, err := url.Parse(raw)
	if err != nil || u.Hostname() == "" || u.User != nil || u.Fragment != "" || u.Opaque != "" || (u.Scheme != "https" && u.Scheme != "http") {
		return nil, errors.New("invalid model endpoint")
	}
	return u, nil
}

func modelOrigin(u *url.URL) string { return u.Scheme + "://" + strings.ToLower(u.Host) }

func freshReference(secret string) string {
	ref := "coursive-ref-" + rand.Text()
	if len(secret) > 4 {
		suffix := secret[len(secret)-4:]
		if strings.IndexFunc(suffix, func(r rune) bool { return r < 33 || r > 126 }) == -1 {
			ref += "-" + suffix
		}
	}
	return ref
}

func (g *ProviderGrants) lookup(reference, method string, u *url.URL) (providerGrant, bool) {
	g.mu.RLock()
	defer g.mu.RUnlock()
	if d, ok := g.discovery[reference]; ok {
		return d, method == "GET" && slices.Contains(d.ListURLs, modelOrigin(u)+u.EscapedPath())
	}
	for _, grant := range g.saved {
		if grant.Reference == reference && slices.Contains(grant.Origins, modelOrigin(u)) {
			return grant, true
		}
	}
	return providerGrant{}, false
}

func safeModelHeader(k string) bool {
	switch http.CanonicalHeaderKey(k) {
	case "Host", "Connection", "Content-Length", "Transfer-Encoding", "Proxy-Authorization", "Cookie", "Set-Cookie", "Origin", "Referer", "Accept-Encoding", "Upgrade", "Trailer", "Te":
		return false
	}
	return !strings.HasPrefix(strings.ToLower(k), "x-coursive-")
}
