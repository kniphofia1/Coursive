package bootstrap

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/testfixture/v4"
)

func TestReadUpgradedAssistantWithoutProvider(t *testing.T) {
	agentDir, err := filepath.Abs("../../../agent")
	if err != nil {
		t.Fatal(err)
	}
	node, err := exec.LookPath("node")
	if err != nil {
		t.Skip("install Node for the host integration test")
	}
	if _, err = os.Stat(filepath.Join(agentDir, "node_modules", "@earendil-works", "pi-coding-agent")); err != nil {
		t.Skip("install agent dependencies")
	}
	root, data := v4.Build(t), t.TempDir()
	t.Setenv("COURSIVE_PLUGIN_INDEX", filepath.Join(data, "empty-index.json"))
	t.Setenv("COURSIVE_AGENT_PORT", "")
	putBytes(t, data, "empty-index.json", []byte(`{"plugins":[]}`))
	// On a desktop installation Pi's logs live outside the old library.
	old := "agent/sessions/device-1.jsonl"
	original := []byte(`{"type":"session","version":3,"id":"device:A/turn?#","timestamp":"2020-02-02T12:00:00Z","cwd":"/foreign"}
{"type":"message","id":"one","parentId":null,"timestamp":"2020-02-02T12:00:00Z","message":{"role":"user","content":"Question 😀 [source](coursive://lecture/L?t=2)","timestamp":42}}
{"type":"message","id":"two","parentId":"one","timestamp":"2020-02-02T12:00:01Z","message":{"role":"assistant","content":[{"type":"text","text":"Saved response"}],"timestamp":43}}
`)
	putBytes(t, data, old, original)
	for range 2 {
		func() {
			ctx, cancel := context.WithTimeout(t.Context(), 30*time.Second)
			defer cancel()
			done := make(chan error, 1)
			ready := make(chan Ready, 1)
			opts := Options{Library: root, DataDir: data, Addr: "127.0.0.1:0", Node: node, AgentScript: filepath.Join(agentDir, "src", "host.mjs")}
			go func() { done <- Run(ctx, opts, func(r Ready) { ready <- r }) }()
			var info Ready
			select {
			case info = <-ready:
			case err := <-done:
				t.Fatalf("early exit %v", err)
			case <-ctx.Done():
				t.Fatal("startup timeout")
			}
			defer func() {
				cancel()
				if err := <-done; err != nil {
					t.Error(err)
				}
			}()
			get := func(path string) string {
				t.Helper()
				for {
					req, _ := http.NewRequestWithContext(ctx, "GET", fmt.Sprintf("http://127.0.0.1:%d%s", info.Port, path), nil)
					req.Header.Set("Authorization", "Bearer "+info.Token)
					res, e := http.DefaultClient.Do(req)
					if e != nil {
						t.Fatal(e)
					}
					body, e := io.ReadAll(res.Body)
					res.Body.Close()
					if e != nil {
						t.Fatal(e)
					}
					if res.StatusCode == 200 {
						return string(body)
					}
					if res.StatusCode != 503 && res.StatusCode != 502 {
						t.Fatalf("host %d %s", res.StatusCode, body)
					}
					select {
					case <-ctx.Done():
						t.Fatal("host not ready")
					case <-time.After(100 * time.Millisecond):
					}
				}
			}
			var list []struct {
				ID, SpaceID string
				Messages    int
			}
			if err := json.Unmarshal([]byte(get("/agent/sessions")), &list); err != nil || len(list) != 1 || list[0].ID != "device:A/turn?#" || list[0].Messages != 2 || list[0].SpaceID == "" {
				t.Fatal("history index", err, list)
			}
			body := get("/agent/sessions/device%3AA%2Fturn%3F%23")
			for _, s := range []string{"Saved response", "Question 😀", "coursive://material/", "start_ms=2000"} {
				if !strings.Contains(body, s) {
					t.Fatalf("missing %s in %s", s, body)
				}
			}
		}()
	}
	got, e := os.ReadFile(filepath.Join(data, old))
	if e != nil || string(original) != string(got) {
		t.Fatal("original log was modified", e)
	}
}
