package server

import (
	"encoding/json"
	"github.com/walkerkiller/coursive/daemon/internal/sources"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
)

func TestImportLinkStartsOnlySelectedSourceAndDoesNotExposeStream(t *testing.T) {
	root := t.TempDir()
	plugin := filepath.Join(root, "test")
	if err := os.Mkdir(plugin, 0700); err != nil {
		t.Fatal(err)
	}
	if b, err := exec.Command("go", "build", "-o", filepath.Join(plugin, "provider.exe"), "../sources/testdata/fakeprovider").CombinedOutput(); err != nil {
		t.Fatal(string(b), err)
	}
	manifest := `{"name":"fixture","version":"1.0.0","coursive":{"id":"demo","title":"Demo","permissions":["source"],"contributes":{"sources":[{"id":"main","title":"Lectures","protocol":"1","executable":{"` + sources.Platform() + `":"provider.exe"},"hosts":["media.example"],"capabilities":["url_import","subtitles"]}]}}}`
	if err := os.WriteFile(filepath.Join(plugin, "package.json"), []byte(manifest), 0600); err != nil {
		t.Fatal(err)
	}
	reg := &sources.Registry{Dir: filepath.Join(root, "plugins", "sources"), DataDir: filepath.Join(root, "state")}
	if err := reg.Load(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(reg.Stop)
	if _, err := reg.Install(plugin); err != nil {
		t.Fatal(err)
	}
	p, err := reg.Provider("demo/main")
	if err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(p.DataDir, 0700); err != nil {
		t.Fatal(err)
	}
	put := func(k, v string) {
		if err := os.WriteFile(filepath.Join(p.DataDir, k), []byte(v), 0600); err != nil {
			t.Fatal(err)
		}
	}
	put("mode", "links")
	put("cue", "Turn the page.")
	s := &Server{Sources: reg}
	call := func() (string, error) {
		r := httptest.NewRequest("POST", "/api/sources/links", strings.NewReader(`{"provider":"demo/main","url":"https://media.example/demo"}`))
		out, e := s.importLink(httptest.NewRecorder(), r)
		b, _ := json.Marshal(out)
		return string(b), e
	}
	got, e := call()
	if e != nil || !strings.Contains(got, "258000") || strings.Contains(got, "media.example") || strings.Contains(got, "audio") {
		t.Fatal(got, e)
	}
	put("revision", "missing")
	if _, e = call(); e == nil || !strings.Contains(e.Error(), "转写") {
		t.Fatal("silent download", e)
	}
	if _, e = reg.SetEnabled("demo", false); e != nil {
		t.Fatal(e)
	}
	if _, e = call(); e == nil {
		t.Fatal("disabled source")
	}
}
