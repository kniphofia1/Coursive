package sources

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// Plugins of the index that the assistant host runs (agent tools, skills,
// views and actions, official or from the community). The daemon reads and
// verifies the index and downloads their artifacts along the same routes as
// source plugins; the host picks a version for its own plugin API, copies
// the unpacked package and asks the user's consent before installing it.
// Contract: docs/specs/0025-plugin-marketplace.md

// HostListing is a host-run plugin of the index.
type HostListing struct {
	ID         string        `json:"id"`
	Title      string        `json:"title"`
	Summary    string        `json:"summary"`
	Icon       string        `json:"icon"`
	Author     string        `json:"author"`
	Homepage   string        `json:"homepage"`
	Categories []string      `json:"categories"`
	Kinds      []string      `json:"kinds"`
	Official   bool          `json:"official"`
	Versions   []HostVersion `json:"versions"`
}

// HostVersion is a version the host may install; Engine is the plugin API
// range its manifest declares.
type HostVersion struct {
	Version   string `json:"version"`
	Engine    string `json:"engine"`
	Published string `json:"published,omitempty"`
}

// HostStaged is a verified, unpacked artifact the host copies from Dir.
type HostStaged struct {
	Files    map[string]string `json:"files,omitempty"`
	Token    string            `json:"token"`
	Dir      string            `json:"dir"`
	Version  string            `json:"version"`
	Official bool              `json:"official"`
}

// hostArtifact is the platform-independent artifact of v.
func hostArtifact(v IndexVersion) (Artifact, bool) {
	for _, a := range v.Artifacts {
		if a.Platform == "any" {
			return a, true
		}
	}
	return Artifact{}, false
}

// HostPlugins lists the index's plugins that have no source contribution,
// with the versions that ship one package for every platform, and the
// notice read returned.
func (m *Market) HostPlugins(ctx context.Context) ([]HostListing, string, error) {
	ix, notice, err := m.read(ctx)
	if err != nil {
		return nil, "", err
	}
	out := []HostListing{}
	for _, e := range ix.Plugins {
		if !idRE.MatchString(e.ID) || hasKind(e, "sources") {
			continue
		}
		l := HostListing{ID: e.ID, Title: e.Title, Summary: e.Summary, Icon: listedIcon(e.Icon), Author: e.Author, Homepage: e.Homepage,
			Categories: e.Categories, Kinds: e.Kinds, Official: e.Official, Versions: []HostVersion{}}
		for _, v := range e.Versions {
			if _, ok := hostArtifact(v); ok {
				l.Versions = append(l.Versions, HostVersion{Version: v.Version, Engine: v.Engine, Published: v.Published})
			}
		}
		if len(l.Versions) > 0 {
			out = append(out, l)
		}
	}
	return out, notice, nil
}

// StageHost downloads id@version, checks its size and SHA-256 and unpacks
// it. The package must name the same id and version as the index.
func (m *Market) StageHost(ctx context.Context, id, version string) (HostStaged, error) {
	ix, notice, err := m.read(ctx)
	if err != nil {
		return HostStaged{}, err
	}
	if notice == NoticeUnverified {
		return HostStaged{}, errorf(KindInvalid, "插件目录签名未通过校验，请刷新后重试")
	}
	var entry *IndexEntry
	for i := range ix.Plugins {
		if ix.Plugins[i].ID == id && !hasKind(ix.Plugins[i], "sources") {
			entry = &ix.Plugins[i]
		}
	}
	if entry == nil {
		return HostStaged{}, errorf(KindInvalid, "插件目录中没有 %s", id)
	}
	var art Artifact
	found := false
	for _, v := range entry.Versions {
		if v.Version == version {
			art, found = hostArtifact(v)
		}
	}
	if !found {
		return HostStaged{}, errorf(KindInvalid, "插件目录中没有「%s」%s", entry.Title, version)
	}
	body, err := m.fetch(ctx, art)
	if err != nil {
		return HostStaged{}, err
	}
	m.sweep()
	if err := os.MkdirAll(m.Staging, 0o700); err != nil {
		return HostStaged{}, err
	}
	dir, err := os.MkdirTemp(m.Staging, "host-")
	if err != nil {
		return HostStaged{}, err
	}
	fail := func(err error) (HostStaged, error) { os.RemoveAll(dir); return HostStaged{}, err }
	if err := untar(body, dir); err != nil {
		return fail(errorf(KindInvalid, "无法解包「%s」：%v", entry.Title, err))
	}
	root := dir
	if _, err := os.Stat(filepath.Join(root, "package.json")); err != nil {
		root = filepath.Join(dir, "package") // npm pack layout
	}
	var pkg struct {
		Version  string `json:"version"`
		Coursive struct {
			ID  string `json:"id"`
			API string `json:"api"`
		} `json:"coursive"`
	}
	b, err := os.ReadFile(filepath.Join(root, "package.json"))
	if err == nil {
		err = json.Unmarshal(b, &pkg)
	}
	if err != nil {
		return fail(errorf(KindInvalid, "「%s」的插件包缺少 package.json", entry.Title))
	}
	if pkg.Coursive.ID != id || pkg.Version != version {
		return fail(errorf(KindInvalid, "无法安装「%s」：插件包是 %s@%s，目录登记的是 %s@%s",
			entry.Title, pkg.Coursive.ID, pkg.Version, id, version))
	}
	// Bind every v3 file copied across the host boundary to this verified
	// archive. Neither staging nor the consent window is a trust boundary.
	var files map[string]string
	if pkg.Coursive.API != "" {
		files = map[string]string{}
		err = filepath.WalkDir(root, func(path string, d fs.DirEntry, err error) error {
			if err != nil || d.IsDir() {
				return err
			}
			name, e := filepath.Rel(root, path)
			if e != nil {
				return e
			}
			name = filepath.ToSlash(name)
			if !d.Type().IsRegular() || strings.Contains(name, "\\") {
				return errorf(KindInvalid, "不支持的插件文件")
			}
			data, e := os.ReadFile(path)
			if e != nil {
				return e
			}
			hash := sha256.Sum256(data)
			files[name] = hex.EncodeToString(hash[:])
			return nil
		})
		if err != nil {
			return fail(err)
		}
	}
	var t [12]byte
	rand.Read(t[:])
	token := hex.EncodeToString(t[:])
	m.mu.Lock()
	if m.staged == nil {
		m.staged = map[string]staged{}
	}
	m.staged[token] = staged{dir: dir, root: root, id: id, at: time.Now(), host: true}
	m.mu.Unlock()
	return HostStaged{Files: files, Token: token, Dir: root, Version: version, Official: entry.Official}, nil
}

// DropHost removes a staged host artifact once the host has copied it.
func (m *Market) DropHost(token string) {
	m.mu.Lock()
	s, ok := m.staged[token]
	if ok && s.host {
		delete(m.staged, token)
	}
	m.mu.Unlock()
	if ok && s.host {
		os.RemoveAll(s.dir)
	}
}
