package sources

import (
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

// hostMarket writes a local index with a source plugin and a community
// assistant plugin whose 0.1.0 package is art.
func hostMarket(t *testing.T, art []byte) *Market {
	t.Helper()
	dir := t.TempDir()
	os.WriteFile(filepath.Join(dir, "tutor.tgz"), art, 0o644)
	sum := sha256.Sum256(art)
	ix := map[string]any{"schemaVersion": 1, "plugins": []any{
		map[string]any{"id": "fake", "title": "Fake", "kinds": []string{"sources"}, "official": true,
			"versions": []any{map[string]any{"version": "1.0.0", "engine": "^2.0.0", "artifacts": []any{map[string]any{"platform": "any", "url": "fake.tgz", "sha256": strings.Repeat("0", 64), "size": 1}}}}},
		map[string]any{"id": "tutor", "title": "Tutor", "icon": "school", "author": "someone", "categories": []string{"tutor"}, "kinds": []string{"agent", "skills"}, "official": false,
			"versions": []any{
				map[string]any{"version": "0.1.0", "engine": "^3.0.0", "published": "2026-11-24", "artifacts": []any{map[string]any{"platform": "any", "url": "tutor.tgz", "sha256": hex.EncodeToString(sum[:]), "size": len(art)}}},
				map[string]any{"version": "0.0.9", "engine": "^3.0.0", "artifacts": []any{map[string]any{"platform": Platform(), "url": "x.tgz", "sha256": strings.Repeat("0", 64), "size": 1}}},
			}},
	}}
	b, _ := json.Marshal(ix)
	os.WriteFile(filepath.Join(dir, "index.json"), b, 0o644)
	return &Market{Index: filepath.Join(dir, "index.json"), Staging: filepath.Join(t.TempDir(), ".staging")}
}

func TestHostPluginsListAndStageCommunityPackages(t *testing.T) {
	pkg := `{"name":"coursive-plugin-tutor","version":"0.1.0","coursive":{"id":"tutor","api":"^3.0.0"}}`
	m := hostMarket(t, tgz(t, map[string]string{"package/package.json": pkg, "package/agent.mjs": "export default () => {}"}))
	ls, _, err := m.HostPlugins(t.Context())
	if err != nil || len(ls) != 1 || ls[0].ID != "tutor" || ls[0].Official || len(ls[0].Versions) != 1 || ls[0].Versions[0].Version != "0.1.0" || ls[0].Versions[0].Engine != "^3.0.0" {
		t.Fatalf("host plugins = %+v, %v", ls, err)
	}
	if _, err := m.StageHost(t.Context(), "fake", "1.0.0"); err == nil {
		t.Fatal("a source plugin is not staged for the host")
	}
	if _, err := m.StageHost(t.Context(), "tutor", "0.0.9"); err == nil {
		t.Fatal("a version without a package for every platform is not staged")
	}
	st, err := m.StageHost(t.Context(), "tutor", "0.1.0")
	if err != nil {
		t.Fatal(err)
	}
	if b, err := os.ReadFile(filepath.Join(st.Dir, "package.json")); err != nil || string(b) != pkg || st.Official {
		t.Fatalf("staged = %+v, %q, %v", st, b, err)
	}
	if _, err := m.Install(st.Token); err == nil {
		t.Fatal("a host package must not install as a source plugin")
	}
	if _, err := os.Stat(st.Dir); err != nil {
		t.Fatalf("a refused install dropped the host's package: %v", err)
	}
	m.DropHost(st.Token)
	if entries, _ := os.ReadDir(m.Staging); len(entries) != 0 {
		t.Fatalf("staging left behind: %d entries", len(entries))
	}
}

func TestHostStageRefusesMismatchedPackages(t *testing.T) {
	for name, files := range map[string]map[string]string{
		"other id":      {"package/package.json": `{"version":"0.1.0","coursive":{"id":"other"}}`},
		"other version": {"package/package.json": `{"version":"0.2.0","coursive":{"id":"tutor"}}`},
		"no manifest":   {"package/agent.mjs": "x"},
		"link":          {"package/package.json@": "/etc/passwd"},
	} {
		t.Run(name, func(t *testing.T) {
			m := hostMarket(t, tgz(t, files))
			if _, err := m.StageHost(t.Context(), "tutor", "0.1.0"); err == nil {
				t.Fatal("staged a package that does not match the index")
			}
			if entries, _ := os.ReadDir(m.Staging); len(entries) != 0 {
				t.Fatal("refused package left staging behind")
			}
		})
	}
}

func TestV3SignedIndexAndTamperedArtifact(t *testing.T) {
	art := tgz(t, map[string]string{"package/package.json": `{"version":"0.1.0","coursive":{"api":"^3.1.0","id":"tutor"}}`, "package/index.mjs": "export default ()=>{}"})
	local := hostMarket(t, art)
	body, err := os.ReadFile(local.Index)
	if err != nil {
		t.Fatal(err)
	}
	key := newSigner(t)
	origin := &indexServer{}
	ts := httptest.NewServer(origin)
	defer ts.Close()
	sig := key.sign(body, "fixture")
	origin.set(body, sig, false)
	remote := &Market{IndexURL: ts.URL + "/index.json", Keys: []string{key.key}, Cache: t.TempDir(), Staging: t.TempDir()}
	ls, notice, err := remote.HostPlugins(t.Context())
	if err != nil || notice != "" || len(ls) != 1 || ls[0].ID != "tutor" {
		t.Fatal(ls, notice, err)
	}
	origin.set(append(body, ' '), sig, false)
	remote.ixAt = time.Time{}
	if _, err := remote.StageHost(t.Context(), "tutor", "0.1.0"); err == nil || !strings.Contains(err.Error(), "签名") {
		t.Fatal("bad signature or stale cache allowed", err)
	}
	stage, err := local.StageHost(t.Context(), "tutor", "0.1.0")
	if err != nil || len(stage.Files) != 2 || len(stage.Files["index.mjs"]) != 64 {
		t.Fatal(stage, err)
	}
	local.DropHost(stage.Token)
	art[len(art)/2] ^= 1
	if err := os.WriteFile(filepath.Join(filepath.Dir(local.Index), "tutor.tgz"), art, 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := local.StageHost(t.Context(), "tutor", "0.1.0"); err == nil {
		t.Fatal("tampered v3 archive accepted")
	}
}
