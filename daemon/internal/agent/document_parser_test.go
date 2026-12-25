package agent

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strconv"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
)

func TestPiParserDiscoversOnlyReadOnlyProviders(t *testing.T) {
	mux := http.NewServeMux()
	mux.HandleFunc("GET /plugins", func(w http.ResponseWriter, r *http.Request) {
		w.Write([]byte(`{"plugins":[
  {"id":"ocr","schema":3,"state":"enabled","permissions":[{"id":"library.read"}],"provides":[{"service":"document.parse","version":"1.0.0"}],"contributes":{"actions":[{"id":"parse_page","permission":"library.read"}]}},
  {"id":"cloud","schema":3,"state":"enabled","permissions":[{"id":"library.read"},{"id":"network"}],"provides":[{"service":"document.parse","version":"1.0.0"}],"contributes":{"actions":[{"id":"parse_page","permission":"library.read"}]}}
  ]}`))
	})
	mux.HandleFunc("POST /plugins/ocr/document-parse", func(w http.ResponseWriter, r *http.Request) {
		var input map[string]any
		if e := json.NewDecoder(r.Body).Decode(&input); e != nil || len(input) != 3 || input["version"] != "1.0.0" || input["png"] != "YWJj" {
			t.Error("unexpected OCR payload")
		}
		w.Write([]byte(`{"page":2,"markdown":"recognized"}`))
	})
	server := httptest.NewServer(mux)
	defer server.Close()
	u, _ := url.Parse(server.URL)
	port, _ := strconv.Atoi(u.Port())
	supervisor := &Supervisor{}
	supervisor.set(Status{State: "ready", Port: port})
	parsers := (&Plugins{Agent: supervisor}).DocumentParsers(t.Context())
	if len(parsers) != 1 || parsers[0].Provider.ID != "ocr/document.parse" {
		t.Fatal(parsers)
	}
	svc := parsers[0].Provider.Service
	if svc.Boundary != pluginfabric.BoundaryLocal || svc.Cost.Tier != pluginfabric.CostFree || len(svc.Permissions) != 1 || svc.Permissions[0] != "library.read" {
		t.Fatal(svc)
	}
	if text, e := parsers[0].Parse(t.Context(), 2, []byte("abc")); e != nil || text != "recognized" {
		t.Fatal(text, e)
	}
	if _, e := parsers[0].Parse(t.Context(), 1, []byte("abc")); e == nil {
		t.Fatal("accepted another page")
	}
}
