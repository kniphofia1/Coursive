package agent

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"slices"
	"time"

	pf "github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
)

// Catalog is a single live projection. The Pi host owns installation files
// and grants. No second persistent grant database or stale cache.
type CatalogService struct {
	pf.Service
	ProviderID string `json:"providerId"`
}
type Catalog struct {
	Plugins         []map[string]any `json:"plugins"`
	AllowThirdParty bool             `json:"allow_third_party"`
	Services        []CatalogService `json:"services"`
	entries         []hostPlugin
}

func (h hostPlugin) grants() []string {
	missing := map[string]bool{}
	for _, v := range h.NeedsPermissions {
		missing[v.ID] = true
	}
	out := []string{}
	for _, v := range h.Permissions {
		if !missing[v.ID] {
			out = append(out, v.ID)
		}
	}
	return out
}

func (h hostPlugin) localParser() bool {
	if h.Schema != 3 || h.ID == "core" || h.State != "enabled" || len(h.NeedsPermissions) != 0 || len(h.Permissions) != 1 || h.Permissions[0].ID != "library.read" {
		return false
	}
	for _, a := range h.Contributes.Actions {
		if a.ID == "parse_page" && a.Permission == "library.read" && !a.Write {
			return true
		}
	}
	return false
}

func (h hostPlugin) providers() []pf.Provider {
	if h.Schema != 3 || h.ID == "core" || h.State != "enabled" || len(h.NeedsPermissions) > 0 {
		return nil
	}
	var out []pf.Provider
	grants := h.grants()
	for _, v := range h.Provides {
		if v.Service == "document.parse" && !h.localParser() {
			continue
		}
		svc := pf.Service{ID: v.Service, Version: v.Version, Owner: h.ID, Title: h.Title, Scope: pf.ScopeGlobal, Availability: pf.Availability{State: pf.StateReady}, Boundary: pf.BoundaryLocal, Permissions: grants, Priority: 20}
		if slices.Contains(grants, "network") {
			svc.Boundary = pf.BoundaryCloud
		}
		out = append(out, pf.Provider{ID: h.ID + "/" + v.Service, Service: svc, Requires: h.Requires})
	}
	return out
}

func (p *Plugins) Resolved(ctx context.Context) (Catalog, error) {
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	c := Catalog{Plugins: []map[string]any{}, Services: []CatalogService{}}
	if err := p.Agent.Call(ctx, http.MethodGet, "/plugins", nil, &c); err != nil {
		return Catalog{}, err
	}
	var providers []pf.Provider
	if p.Builtins != nil {
		providers = p.Builtins()
	}
	ids := map[string]bool{}
	for _, row := range c.Plugins {
		raw, err := json.Marshal(row)
		if err != nil {
			return Catalog{}, err
		}
		var h hostPlugin
		if err = json.Unmarshal(raw, &h); err != nil {
			return Catalog{}, err
		}
		if h.ID == "" || ids[h.ID] {
			return Catalog{}, fmt.Errorf("插件目录身份重复或为空")
		}
		ids[h.ID] = true
		if h.State == "enabled" && len(h.NeedsPermissions) > 0 {
			h.State = "needs_consent"
			row["state"] = h.State
		}
		row["granted"] = h.grants()
		c.entries = append(c.entries, h)
	}
	// Only a provider with satisfied required dependencies joins the next
	// round. Missing dependencies and cycles cannot bootstrap each other.
	live := map[string]bool{}
	for {
		changed := false
		for i, h := range c.entries {
			if h.State != "enabled" || live[h.ID] {
				continue
			}
			decision, err := resolveFor(h, providers)
			if err != nil {
				c.Plugins[i]["error"] = err.Error()
				continue
			}
			if decision.State == pf.ContributionUnavailable || decision.State == pf.ContributionNeedsConsent {
				continue
			}
			live[h.ID] = true
			if more := h.providers(); len(more) > 0 {
				providers = append(providers, more...)
				changed = true
			}
		}
		if !changed {
			break
		}
	}
	r := pf.New()
	for _, provider := range providers {
		if err := r.Register(provider); err != nil {
			continue
		}
		c.Services = append(c.Services, CatalogService{provider.Service, provider.ID})
	}
	for i, h := range c.entries {
		decision, err := resolveFor(h, providers)
		row := c.Plugins[i]
		row["resolution"] = decision
		if h.State != "enabled" {
			continue
		}
		if err != nil || decision.State == pf.ContributionUnavailable {
			row["error"] = decision.Recovery
			if err != nil {
				row["error"] = err.Error()
			}
			c.entries[i].State = "error"
		} else if decision.State == pf.ContributionNeedsConsent {
			c.entries[i].State = "needs_consent"
		}
		row["state"] = c.entries[i].State
	}
	return c, nil
}

func resolveFor(h hostPlugin, providers []pf.Provider) (pf.Contribution, error) {
	r := pf.New()
	r.Grant(h.grants()...)
	for _, v := range providers {
		if v.Service.Owner == h.ID {
			continue
		}
		if v.ID == "core/local-asr" {
			r.SetDevice("asr.local", v.Service.Availability.Ready())
		}
		if err := r.Register(v); err != nil {
			continue
		}
	}
	return r.ResolveRequires(h.ID, h.Requires)
}
