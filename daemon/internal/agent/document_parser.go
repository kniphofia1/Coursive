package agent

import (
	"context"
	"errors"
	"net/http"
	"net/url"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
)

// DocumentParsers takes a fresh snapshot per page. The Pi host rechecks
// the active manifest inside the action call as well.
func (p *Plugins) DocumentParsers(ctx context.Context) ([]pluginfabric.LocalDocumentParser, string) {
	ctx, cancel := context.WithTimeout(ctx, 2*time.Second)
	defer cancel()
	var list struct {
		Plugins []hostPlugin `json:"plugins"`
	}
	if p.Agent.Call(ctx, http.MethodGet, "/plugins", nil, &list) != nil {
		return nil, ""
	}
	var bindings []pluginfabric.LocalDocumentParser
	for _, h := range list.Plugins {
		if h.Schema != 3 || h.State != "enabled" || len(h.NeedsPermissions) != 0 || len(h.Permissions) != 1 || h.Permissions[0].ID != "library.read" || h.ID == "core" {
			continue
		}
		ready := false
		for _, a := range h.Contributes.Actions {
			if a.ID == "parse_page" && a.Permission == "library.read" && !a.Write {
				ready = true
			}
		}
		if !ready {
			continue
		}
		for _, v := range h.Provides {
			if v.Service != "document.parse" {
				continue
			}
			provider := pluginfabric.MinerUProvider(pluginfabric.Availability{State: pluginfabric.StateReady})
			provider.ID = h.ID + "/document.parse"
			svc := &provider.Service
			svc.Owner, svc.Title, svc.Version = h.ID, h.ID, v.Version
			svc.Boundary, svc.Permissions, svc.Cost = pluginfabric.BoundaryLocal, []string{"library.read"}, pluginfabric.Cost{Tier: pluginfabric.CostFree}
			check := pluginfabric.New()
			if check.Register(provider) != nil {
				continue
			}
			bindings = append(bindings, pluginfabric.LocalDocumentParser{Provider: provider, Parse: func(ctx context.Context, page int, data []byte) (string, error) {
				ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
				defer cancel()
				var result struct {
					Page     int    `json:"page"`
					Markdown string `json:"markdown"`
				}
				input := map[string]any{"page": page, "png": data, "version": v.Version}
				if err := p.Agent.Call(ctx, http.MethodPost, "/plugins/"+url.PathEscape(h.ID)+"/document-parse", input, &result); err != nil {
					return "", err
				}
				if result.Page != page {
					return "", errors.New("解析页码不匹配")
				}
				return result.Markdown, nil
			}})
			break
		}
	}
	return bindings, ""
}
