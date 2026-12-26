package server

import (
	"crypto/sha256"
	"encoding/json"
	"fmt"
	"os"
	"slices"
	"testing"
)

func TestPublicToolSnapshot(t *testing.T) {
	raw, err := os.ReadFile("../../../agent/src/tool-registry/public.snapshot.json")
	if err != nil {
		t.Fatal(err)
	}
	if fmt.Sprintf("%x", sha256.Sum256(raw)) != "dfb7ab8fbe0f1badeec845b4474e421afae1cf5cc805d520a64944a842013a1e" {
		t.Fatal("public MCP contract changed")
	}
}

func TestSchemaParity(t *testing.T) {
	raw, err := os.ReadFile("../../../agent/src/tool-registry/public.snapshot.json")
	if err != nil {
		t.Fatal(err)
	}
	var contract struct {
		Scoped []string
		App    []struct {
			Name        string
			InputSchema struct {
				Properties map[string]json.RawMessage
				Required   []string
			}
		}
	}
	if err = json.Unmarshal(raw, &contract); err != nil {
		t.Fatal(err)
	}
	if !slices.Equal(contract.Scoped, []string{"canvas_map", "source_slice", "locate", "propose"}) || len(contract.App) != 34 || len(deskPolicies) != 34 {
		t.Fatal("public surface changed")
	}
	for _, tool := range contract.App {
		n, p := tool.Name, tool.InputSchema.Properties
		if (n != "locate" && toolCapability(n) == 0) || (p["task_id"] != nil) != trackedWrite(n) || (trackedWrite(n) && p["request_id"] == nil) || (toolCapability(n) == workspaceContent && p["canvas_id"] == nil) {
			t.Errorf("capability or receipt mismatch: %s", n)
		}
		for _, arg := range tool.InputSchema.Required {
			if p[arg] == nil {
				t.Errorf("%s missing %s", n, arg)
			}
		}
	}
}
