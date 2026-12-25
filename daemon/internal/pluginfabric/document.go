package pluginfabric

import (
	"context"
	"errors"
	"strings"
)

// A local binding gets only one rendered page. The host admits bindings
// with a current library.read grant and no network capability.
type LocalDocumentParser struct {
	Provider Provider
	Parse    func(ctx context.Context, page int, png []byte) (string, error)
}

// ResolveDocumentParser registers a page snapshot in a fresh registry.
func (r *Registry) ResolveDocumentParser(local []LocalDocumentParser, cloud Availability) (Result, *LocalDocumentParser, error) {
	r.Grant("library.read", "network")
	if err := r.Register(MinerUProvider(cloud)); err != nil {
		return Result{}, nil, err
	}
	seen := map[string]bool{}
	for i := range local {
		p := local[i].Provider
		s := p.Service
		if local[i].Parse == nil || s.Owner == BuiltinOwner || s.ID != "document.parse" || !strings.HasPrefix(p.ID, s.Owner+"/") || seen[p.ID] || s.Boundary != BoundaryLocal || len(s.Permissions) != 1 || s.Permissions[0] != "library.read" {
			return Result{}, nil, errors.New("本地解析器未获授权")
		}
		seen[p.ID] = true
		// Local providers precede the cloud unless explicitly overridden.
		p.Service.Priority = max(20, s.Priority)
		if e := r.Register(p); e != nil {
			return Result{}, nil, e
		}
	}
	res, e := r.Resolve(Requirement{Service: "document.parse", Version: "^1"})
	if e != nil {
		return res, nil, e
	}
	if !res.Resolved() {
		return res, nil, errors.New(res.Recovery)
	}
	for i := range local {
		if local[i].Provider.ID == res.Provider {
			return res, &local[i], nil
		}
	}
	return res, nil, nil
}
