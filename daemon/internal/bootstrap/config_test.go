package bootstrap

import (
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
)

// Fail at net.Listen so the test stops after config publication, before opening any library.
func TestStartupPreservesConfiguration(t *testing.T) {
	for _, raw := range []string{`{"library_root":"truncated`, "null", `{"library_root":null}`, `{"library_root":12}`, `{"library_root":"old","future":9007199254740993}`} {
		t.Run(raw, func(t *testing.T) {
			dir := t.TempDir()
			file := filepath.Join(dir, "config.json")
			if err := os.WriteFile(file, []byte(raw), 0644); err != nil {
				t.Fatal(err)
			}
			opts := Options{DataDir: dir, Library: t.TempDir(), Addr: "bad address"}
			if err := Run(t.Context(), opts, func(Ready) { t.Fatal("unexpected startup") }); err == nil {
				t.Fatal("expected config or address failure")
			}
			got, err := os.ReadFile(file)
			if err != nil {
				t.Fatal(err)
			}
			if strings.Contains(raw, "future") {
				var out map[string]json.RawMessage
				if json.Unmarshal(got, &out) != nil || string(out["future"]) != "9007199254740993" || string(out["library_root"]) != `"`+opts.Library+`"` {
					t.Fatal("lost a field during library selection")
				}
				info, err := os.Stat(file)
				if err != nil || runtime.GOOS != "windows" && info.Mode().Perm()&0077 != 0 {
					t.Fatal("configuration is not private")
				}
			} else if string(got) != raw {
				t.Fatal("startup overwrote damaged library configuration")
			}
		})
	}
}
