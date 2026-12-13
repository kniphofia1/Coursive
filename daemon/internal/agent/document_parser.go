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
	list, err := p.Resolved(ctx)
	if err != nil {
		return nil, ""
	}
	var bindings []pluginfabric.LocalDocumentParser
	for _, h := range list.entries {
		if !h.localParser() {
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
