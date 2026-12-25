package datasync

import (
	"archive/zip"
	"bytes"
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	dp "github.com/walkerkiller/coursive/daemon/internal/displayprofile"
)

func TestProfileScopeUsesOnlyCommittedImage(t *testing.T) {
	d := newDevice(t)
	dir := filepath.Join(d.Roots.Data, "profile")
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	image := []byte("GIF89a sample")
	name, _, err := dp.ImageName(image)
	if err != nil {
		t.Fatal(err)
	}
	p := dp.Default()
	p.Kind = "file"
	p.Value = name
	p.UpdatedAt = 1
	b, _ := json.Marshal(p)
	for k, v := range map[string][]byte{dp.Document: b, name: image, ".private": []byte("local"), "avatar-old.bmp": []byte("local")} {
		if err := os.WriteFile(filepath.Join(dir, k), v, 0600); err != nil {
			t.Fatal(err)
		}
	}
	files, err := d.Roots.ScanData()
	if err != nil || len(files) != 2 {
		t.Fatal(files, err)
	}
	for _, path := range []string{"data/profile/.private", "data/profile/other.bmp", "data/profile/inner/profile.json"} {
		if _, ok := d.Roots.Abs(path); ok {
			t.Fatal(path)
		}
	}
	if err := os.WriteFile(filepath.Join(dir, name), []byte("changed"), 0600); err != nil {
		t.Fatal(err)
	}
	if _, err := d.Roots.ScanData(); err == nil {
		t.Fatal("accepted changed avatar under immutable name")
	}
	if err := os.Remove(filepath.Join(dir, name)); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(filepath.Join(dir, dp.Document), filepath.Join(dir, name)); err != nil {
		t.Skipf("symlink unavailable: %v", err)
	}
	if _, err := d.Roots.ScanData(); err == nil {
		t.Fatal("accepted symlink")
	}
}

func TestBackupProfileRequiresVerifiedReferencedImage(t *testing.T) {
	image := []byte("GIF89a sample")
	name, _, _ := dp.ImageName(image)
	p := dp.Default()
	p.Kind = "file"
	p.Value = name
	p.UpdatedAt = 1
	doc, _ := json.Marshal(p)
	for _, v := range []struct {
		name string
		data []byte
	}{{"missing", nil}, {"different", []byte("GIF89a changed")}, {"oversize", make([]byte, dp.AvatarLimit+1)}} {
		t.Run(v.name, func(t *testing.T) {
			var buf bytes.Buffer
			w := zip.NewWriter(&buf)
			write := func(name string, data []byte) {
				entry, err := w.Create("data/profile/" + name)
				if err != nil {
					t.Fatal(err)
				}
				if _, err := entry.Write(data); err != nil {
					t.Fatal(err)
				}
			}
			write(dp.Document, doc)
			if v.data != nil {
				write(name, v.data)
			}
			if err := w.Close(); err != nil {
				t.Fatal(err)
			}
			r, err := zip.NewReader(bytes.NewReader(buf.Bytes()), int64(buf.Len()))
			if err != nil {
				t.Fatal(err)
			}
			if _, err := backupProfile(r.File); err == nil {
				t.Fatal("accepted invalid backup profile")
			}
		})
	}
}

// Runs in the native desktop jobs and through the Android document-provider bridge.
func TestThreePlatformConcurrentProfileAndImageCleanup(t *testing.T) {
	for _, mode := range []string{"folder", "WebDAV"} {
		t.Run(mode, func(t *testing.T) {
			nodes, _ := platformExchange(t, mode)
			a, b := nodes[0], nodes[1]
			image := "GIF89a sample"
			name, _, _ := dp.ImageName([]byte(image))
			p := dp.Default()
			p.Kind = "file"
			p.Value = name
			p.UpdatedAt = 1
			const doc = "data/profile/profile.json"
			asset := "data/profile/" + name
			save := func(d *device, p dp.Profile, age time.Duration) {
				data, err := json.Marshal(p)
				if err != nil {
					t.Fatal(err)
				}
				d.write(t, doc, string(data), age)
			}
			a.write(t, asset, image, 4*time.Hour)
			save(a, p, 4*time.Hour)
			settlePeers(t, nodes, []int{0, 1, 2})
			away := p
			away.Kind = "emoji"
			away.Value = "🌱"
			away.UpdatedAt = 2
			save(a, away, 2*time.Hour)
			if err := os.Remove(filepath.Join(a.Roots.Data, "profile", name)); err != nil {
				t.Fatal(err)
			}
			p.Nickname = "Cedar"
			p.UpdatedAt = 3
			save(b, p, time.Hour)
			settlePeers(t, nodes, []int{0, 1, 2})
			for _, node := range nodes {
				if node.read(asset) != image || !bytes.Contains([]byte(node.read(doc)), []byte("Cedar")) {
					t.Fatal("winning profile lost its photo")
				}
			}
		})
	}
}

func writePeerPhoto(t *testing.T, d *device, nickname string, version int64, age time.Duration) (string, string) {
	t.Helper()
	image := "GIF89a " + nickname
	name, _, err := dp.ImageName([]byte(image))
	if err != nil {
		t.Fatal(err)
	}
	p := dp.Default()
	p.Kind, p.Nickname, p.Value, p.UpdatedAt = "file", nickname, name, version
	doc, err := json.Marshal(p)
	if err != nil {
		t.Fatal(err)
	}
	d.write(t, "data/profile/"+name, image, age)
	d.write(t, profilePath, string(doc), age)
	return string(doc), "data/profile/" + name
}

func TestThreePlatformProfileLegacyAdoption(t *testing.T) {
	for _, mode := range []string{"folder", "WebDAV"} {
		for _, first := range []int{0, 1} {
			t.Run(fmt.Sprintf("%s/first%d", mode, first), func(t *testing.T) {
				peers, _ := platformExchange(t, mode)
				seed, seedAsset := writePeerPhoto(t, peers[0], "Legacy", dp.AdoptedVersion, 0)
				real, asset := writePeerPhoto(t, peers[1], "Real edit", time.Now().Add(-90*24*time.Hour).UnixMilli(), 90*24*time.Hour)
				peers[first].sync(t)
				if first == 0 {
					peers[2].sync(t)
					if peers[2].read(profilePath) != seed || peers[2].read(seedAsset) != "GIF89a Legacy" {
						t.Fatal("empty exchange failed to adopt legacy photo")
					}
				}
				settlePeers(t, peers, []int{1 - first, first, 2})
				for _, d := range peers {
					if d.read(profilePath) != real || d.read(asset) != "GIF89a Real edit" {
						t.Fatal("legacy profile displaced the real edit", d.read(profilePath))
					}
				}
			})
		}
	}
}

func TestThreePlatformDamagedAvatarIsolated(t *testing.T) {
	for _, damage := range []string{"missing", "invalid"} {
		t.Run(damage, func(t *testing.T) {
			peers, _ := platformExchange(t, "folder")
			a, b := peers[0], peers[1]
			doc, asset := writePeerPhoto(t, a, "Peer", 42, 0)
			settlePeers(t, peers, []int{0, 1, 2})
			old := a.cfg.Base[asset]
			if damage == "missing" {
				abs, _ := a.Roots.Abs(asset)
				if err := os.Remove(abs); err != nil {
					t.Fatal(err)
				}
			} else {
				a.write(t, asset, "wrong bytes", 0)
			}
			const note = "library/" + testContent + "notes/during-repair.md"
			a.write(t, note, "new note", 0)
			res, err := a.Sync(t.Context())
			if err == nil || !res.Partial || a.cfg.Base[asset] != old {
				t.Fatal(res, err, a.cfg.Base[asset], old)
			}
			b.sync(t)
			if b.read(note) != "new note" || b.read(profilePath) != doc || b.read(asset) != "GIF89a Peer" {
				t.Fatal("unrelated note or healthy peer profile lost")
			}
			if !a.Estimate().ProfileOmitted {
				t.Fatal("missing estimate warning")
			}
			var buf bytes.Buffer
			if err := a.Export(t.Context(), &buf, false); err != nil {
				t.Fatal(err)
			}
			z, err := zip.NewReader(bytes.NewReader(buf.Bytes()), int64(buf.Len()))
			if err != nil {
				t.Fatal(err)
			}
			found := false
			for _, f := range z.File {
				if strings.HasPrefix(f.Name, "data/profile/") {
					t.Fatal(f.Name)
				}
				if f.Name == note {
					found = true
				}
			}
			if !found {
				t.Fatal("backup did not include note")
			}
			preview, err := b.Receive(t.Context(), &buf)
			if err != nil || !preview.ProfileOmitted {
				t.Fatal(preview, err)
			}
			if _, err := b.Restore(t.Context(), preview.ID, "overwrite"); err != nil || b.read(profilePath) != doc || b.read(asset) != "GIF89a Peer" {
				t.Fatal("omitted profile changed on restore", err)
			}
			a.write(t, asset, "GIF89a Peer", 0)
			if r := a.sync(t); r.Partial || a.Estimate().ProfileOmitted {
				t.Fatal(r)
			}
		})
	}
}

func TestThreePlatformRefusesImplicitV3Upgrade(t *testing.T) {
	peers, dir := platformExchange(t, "folder")
	a, b := peers[0], peers[1]
	const note = "library/" + testContent + "notes/pre-upgrade.md"
	a.write(t, note, "before", 0)
	a.sync(t)
	markerPath := filepath.Join(dir, "library.json")
	manifestPath := filepath.Join(dir, "devices", a.cfg.DeviceID+".json")
	load := func(path string) map[string]any {
		t.Helper()
		raw, err := os.ReadFile(path)
		if err != nil {
			t.Fatal(err)
		}
		var fields map[string]any
		if err := json.Unmarshal(raw, &fields); err != nil {
			t.Fatal(err)
		}
		return fields
	}
	for _, path := range []string{markerPath, manifestPath} {
		fields := load(path)
		fields["version"] = 3
		raw, err := json.Marshal(fields)
		if err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, raw, 0600); err != nil {
			t.Fatal(err)
		}
	}
	id := load(markerPath)["id"]
	writePeerPhoto(t, b, "New", 42, 0)
	if _, e := b.Sync(t.Context()); e == nil {
		t.Fatal("version 3 accepted as a native marker")
	}
	marker := load(markerPath)
	if marker["version"] != float64(3) || marker["id"] != id || b.read(note) != "<missing>" {
		t.Fatal(marker)
	}
}
