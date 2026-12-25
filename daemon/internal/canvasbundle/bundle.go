// Package canvasbundle reads and writes .coursive canvas packages: a zip of
// a canvas document, its copied files and conversations, with a manifest of
// SHA-256 digests. Extraction is confined to an empty staging root and checks
// the exact declared file set.
package canvasbundle

import (
	"archive/zip"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path"
	"strings"
)

const (
	Share            = "share"
	Private          = "private"
	Archive          = "archive"
	Schema           = "coursive/canvas-bundle@1"
	Limit      int64 = 10 << 30
	maxMembers       = 8192
)

var ErrInvalid = errors.New("无效的画布包")

type Manifest struct {
	Schema string            `json:"schema"`
	Mode   string            `json:"mode,omitempty"`
	Title  string            `json:"title"`
	Files  map[string]string `json:"sha256"`
}

// Member names are fixed by kind; memory, drafts and commits are reserved for
// packages that carry them and are ignored by readers that do not.
func allowedMember(name string) bool {
	if !fs.ValidPath(name) || len(name) > 1000 || strings.ContainsAny(name, "\\:\x00") {
		return false
	}
	for _, part := range strings.Split(name, "/") {
		if strings.HasPrefix(part, ".") {
			return false
		}
	}
	switch {
	case name == "document.json", name == "memory.json":
		return true
	case strings.HasPrefix(name, "assets/"):
		return true
	}
	for _, dir := range []string{"conversations/", "drafts/", "commits/"} {
		if rest, ok := strings.CutPrefix(name, dir); ok && !strings.Contains(rest, "/") && strings.HasSuffix(rest, ".json") {
			return true
		}
	}
	return false
}

type Writer struct {
	zip      *zip.Writer
	manifest Manifest
	size     int64
}

func NewWriter(w io.Writer, title, mode string) *Writer {
	return &Writer{zip: zip.NewWriter(w), manifest: Manifest{Schema: Schema, Mode: mode, Title: title, Files: map[string]string{}}}
}

func (b *Writer) Add(name string, r io.Reader) error {
	if !allowedMember(name) || len(b.manifest.Files) >= maxMembers || b.manifest.Files[name] != "" {
		return fmt.Errorf("%w：%s", ErrInvalid, name)
	}
	w, err := b.zip.Create(name)
	if err != nil {
		return err
	}
	hash := sha256.New()
	n, err := io.Copy(io.MultiWriter(w, hash), io.LimitReader(r, Limit-b.size+1))
	if err != nil {
		return err
	}
	b.size += n
	if b.size > Limit-(2<<20) {
		return fmt.Errorf("%w：超过 10 GiB", ErrInvalid)
	}
	b.manifest.Files[name] = hex.EncodeToString(hash.Sum(nil))
	return nil
}

func (m Manifest) validScope() bool {
	switch m.Mode {
	case Share:
		return len(m.Files) == 1 && m.Files["document.json"] != ""
	case Private, Archive:
		return true
	}
	return false
}

func (b *Writer) Finish() error {
	if !b.manifest.validScope() || b.manifest.Files["document.json"] == "" {
		return ErrInvalid
	}
	w, err := b.zip.Create("manifest.json")
	if err != nil {
		return err
	}
	raw, err := json.Marshal(b.manifest)
	if err != nil {
		return err
	}
	if len(raw) > 2<<20 {
		return ErrInvalid
	}
	if _, err = w.Write(raw); err != nil {
		return err
	}
	return b.zip.Close()
}

// Extract writes every declared member into dest, which must be empty, and
// verifies each digest.
func Extract(dest *os.Root, src io.ReaderAt, size int64) (Manifest, error) {
	var m Manifest
	if size <= 0 || size > Limit {
		return m, ErrInvalid
	}
	z, err := zip.NewReader(src, size)
	if err != nil {
		return m, ErrInvalid
	}
	if len(z.File) < 2 || len(z.File) > maxMembers+1 {
		return m, ErrInvalid
	}
	seen := map[string]bool{}
	var total uint64
	for _, f := range z.File {
		if seen[f.Name] || !f.Mode().IsRegular() || f.Name != "manifest.json" && !allowedMember(f.Name) {
			return m, ErrInvalid
		}
		seen[f.Name] = true
		if f.UncompressedSize64 > uint64(Limit)-total {
			return m, ErrInvalid
		}
		total += f.UncompressedSize64
		if f.Name == "manifest.json" {
			if f.UncompressedSize64 > 2<<20 {
				return m, ErrInvalid
			}
			r, err := f.Open()
			if err != nil {
				return m, err
			}
			b, err := io.ReadAll(io.LimitReader(r, (2<<20)+1))
			r.Close()
			if err != nil || json.Unmarshal(b, &m) != nil {
				return m, ErrInvalid
			}
		}
	}
	// Legacy v1 manifests did not record the scope. Never guess it from
	// the presence or absence of a video file.
	if m.Mode != "" && !m.validScope() {
		return m, ErrInvalid
	}
	if m.Schema != Schema || strings.TrimSpace(m.Title) == "" || len(m.Title) > 512 || len(m.Files)+1 != len(z.File) || m.Files["document.json"] == "" {
		return m, ErrInvalid
	}
	for _, f := range z.File {
		if f.Name == "manifest.json" {
			continue
		}
		digest, ok := m.Files[f.Name]
		if !ok || len(digest) != 64 {
			return m, ErrInvalid
		}
		if err = dest.MkdirAll(path.Dir(f.Name), 0o700); err != nil {
			return m, err
		}
		target, err := dest.OpenFile(f.Name, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0o600)
		if err != nil {
			return m, err
		}
		r, err := f.Open()
		if err != nil {
			target.Close()
			return m, err
		}
		hash := sha256.New()
		n, err := io.Copy(io.MultiWriter(target, hash), io.LimitReader(r, int64(f.UncompressedSize64)+1))
		if err = errors.Join(err, target.Close(), r.Close()); err != nil {
			return m, err
		}
		if n != int64(f.UncompressedSize64) || hex.EncodeToString(hash.Sum(nil)) != digest {
			return m, fmt.Errorf("%w：校验失败", ErrInvalid)
		}
	}
	return m, nil
}
