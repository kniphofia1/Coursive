package pluginfabric

import (
	"context"
	"testing"
)

func TestDocumentParserPreferenceAndCloudFallback(t *testing.T) {
	ready := Availability{State: StateReady}
	p := MinerUProvider(ready)
	p.ID, p.Service.Owner, p.Service.Boundary, p.Service.Permissions = "offline/ocr", "offline", BoundaryLocal, []string{"library.read"}
	local := []LocalDocumentParser{{Provider: p, Parse: func(context.Context, int, []byte) (string, error) { return "text", nil }}}
	result, selected, e := ResolveDocumentParser(local, ready, "")
	if e != nil || selected == nil || !result.Usable() || result.Provider != p.ID {
		t.Fatal(result, e)
	}
	result, selected, e = ResolveDocumentParser(local, ready, "core/mineru")
	if e != nil || selected != nil || result.Consent == nil || result.Provider != "core/mineru" {
		t.Fatal(result, e)
	}
	local[0].Provider.Service.Availability.State = StateFailed
	result, selected, e = ResolveDocumentParser(local, ready, p.ID)
	if e != nil || selected != nil || result.Consent == nil || len(result.Rejected) != 1 {
		t.Fatal(result, e)
	}
	if _, _, e = ResolveDocumentParser(local, Availability{State: StateDisabled}, p.ID); e == nil {
		t.Fatal("selected an unavailable provider")
	}
	local[0].Provider.Service.Permissions = []string{"library.read", "network"}
	if _, _, e = ResolveDocumentParser(local, ready, ""); e == nil {
		t.Fatal("network parser claimed local access")
	}
}
