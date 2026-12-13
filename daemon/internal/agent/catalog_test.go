package agent

import (
	"context"
	"encoding/json"
	"errors"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/pluginbridge"
	pf "github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
)

type catalogHost struct {
	AgentTransport
	raw string
}

func (h *catalogHost) Call(_ context.Context, method, path string, _ any, out any) error {
	if method != "GET" || path != "/plugins" {
		return errors.New("unexpected request")
	}
	return json.Unmarshal([]byte(h.raw), out)
}

func TestResolvedCatalogScopesGrantsAndRechecksTheBridge(t *testing.T) {
	const consumers = `{"plugins":[
 {"id":"one","schema":3,"state":"enabled","permissions":[{"id":"library.read"}],"requires":[{"service":"word.read","version":"1"}]},
 {"id":"two","schema":3,"state":"enabled","requires":[{"service":"word.read","version":"1"}]},
 {"id":"old","schema":1,"state":"enabled"},`
	h := &catalogHost{raw: consumers + `{"id":"dict","schema":3,"state":"enabled","provides":[{"service":"word.read","version":"1.0.0"}],"permissions":[{"id":"library.read"}]}]}`}
	p := &Plugins{Agent: h}
	catalog, err := p.Resolved(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	if len(catalog.Services) != 1 || catalog.Plugins[0]["state"] != "enabled" || catalog.Plugins[1]["state"] != "error" || catalog.Plugins[2]["state"] != "enabled" {
		t.Fatal(catalog)
	}
	if catalog.Plugins[0]["resolution"].(pf.Contribution).Results[0].Provider != "dict/word.read" {
		t.Fatal(catalog)
	}
	h.raw = consumers + `{"id":"dict","schema":3,"state":"enabled","provides":[{"service":"word.read","version":"1"}],"permissions":[{"id":"library.read"}],"needs_permissions":[{"id":"library.read"}]}]}`
	plugin, ok, err := p.Plugin(t.Context(), "one")
	if err != nil || !ok || plugin.State != pluginbridge.StateFailed {
		t.Fatal(plugin, ok, err)
	}
	catalog, err = p.Resolved(t.Context())
	if err != nil || len(catalog.Services) != 0 || len(catalog.entries[3].grants()) != 0 {
		t.Fatal(catalog, err)
	}
}

func TestCatalogCycleCannotAdvertiseProviders(t *testing.T) {
	h := &catalogHost{raw: `{"plugins":[
 {"id":"first","schema":3,"state":"enabled","provides":[{"service":"a.read","version":"1"}],"requires":[{"service":"b.read","version":"1"}]},
 {"id":"second","schema":3,"state":"enabled","provides":[{"service":"b.read","version":"1"}],"requires":[{"service":"a.read","version":"1"}]}
 ]}`}
	catalog, err := (&Plugins{Agent: h}).Resolved(t.Context())
	if err != nil || len(catalog.Services) != 0 || catalog.Plugins[0]["state"] != "error" || catalog.Plugins[1]["state"] != "error" {
		t.Fatal(catalog, err)
	}
}
