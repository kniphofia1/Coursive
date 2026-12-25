package datasync

import (
	"bufio"
	"bytes"
	"crypto/sha256"
	"encoding/json"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

const pool = "agent/attachments/"
const blobs = pool + "blobs/"

var digestName = regexp.MustCompile("^[a-f0-9]{64}$")
var digestToken = regexp.MustCompile("[a-f0-9]{64}")
var shardName = regexp.MustCompile("^[a-f0-9]{2}$")

func validAttachmentPath(rel string) bool {
	suffix, ok := strings.CutPrefix(rel, blobs)
	if !ok {
		return false
	}
	prefix, id, ok := strings.Cut(suffix, "/")
	return ok && digestName.MatchString(id) && prefix == id[:2]
}

// Drafts and the orphan clock are device-local. Only immutable blobs travel.
func (r Roots) AttachmentDraft(thread string, next []byte) (json.RawMessage, error) {
	if thread == "" || len(thread) > 512 {
		return nil, fs.ErrInvalid
	}
	dir := filepath.Join(r.Data, pool, "drafts")
	if err := safeWorkingPath(dir, r.Data); err != nil {
		return nil, err
	}
	if err := os.MkdirAll(dir, 0700); err != nil {
		return nil, err
	}
	root, err := os.OpenRoot(dir)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	name := fmt.Sprintf("%x.json", sha256.Sum256([]byte(thread)))
	if next != nil {
		return next, filecommit.PrivateBytes(root, name, next)
	}
	if err = safeWorkingPath(filepath.Join(dir, name), r.Data); err != nil {
		return nil, err
	}
	b, err := root.ReadFile(name)
	if errors.Is(err, os.ErrNotExist) {
		return json.RawMessage("[]"), nil
	}
	if err != nil || len(b) > 65536 || !json.Valid(b) {
		return nil, fs.ErrInvalid
	}
	return b, nil
}

// Start the grace period at the first complete, unreferenced observation.
// Include inactive branches and keep ambiguous matches. An unreadable log
// or draft aborts the entire sweep. Never walk or unlink library originals.
func (r Roots) collectAttachments(now time.Time) error {
	base := filepath.Join(r.Data, pool)
	if err := safeWorkingPath(base, r.Data); err != nil {
		return err
	}
	root, err := os.OpenRoot(base)
	if err != nil {
		return err
	}
	defer root.Close()
	used, err := r.attachmentReferences("")
	if err != nil {
		return err
	}
	old := map[string]int64{}
	if b, e := root.ReadFile(".orphans.json"); e == nil {
		if json.Unmarshal(b, &old) != nil {
			return fs.ErrInvalid
		}
	} else if !errors.Is(e, fs.ErrNotExist) {
		return e
	}
	next := map[string]int64{}
	err = fs.WalkDir(root.FS(), "blobs", func(p string, d fs.DirEntry, e error) error {
		if e != nil {
			return e
		}
		if d.IsDir() || !d.Type().IsRegular() || !validAttachmentPath(pool+p) || used[d.Name()] {
			return nil
		}
		st, e := d.Info()
		if e != nil {
			return e
		}
		first, seen := old[d.Name()]
		if !seen || first <= 0 || first > now.Unix() || st.ModTime().Unix() > first {
			first = now.Unix()
		}
		if now.Sub(time.Unix(first, 0)) >= 7*24*time.Hour {
			return root.Remove(p)
		}
		next[d.Name()] = first
		return nil
	})
	if err != nil {
		return err
	}
	b, _ := json.Marshal(next)
	return filecommit.PrivateBytes(root, ".orphans.json", b)
}

func (r Roots) attachmentReferences(canvas string) (map[string]bool, error) {
	used := map[string]bool{}
	if canvas == "" {
		if err := r.retainConversations(used); err != nil {
			return nil, err
		}
	}
	for _, rel := range []string{"agent/bot", pool + "drafts"} {
		if canvas != "" && rel != pool+"drafts" {
			continue
		}
		dir := filepath.Join(r.Data, rel)
		if err := safeWorkingPath(dir, r.Data); err != nil {
			return nil, err
		}
		err := filepath.WalkDir(dir, func(p string, d fs.DirEntry, e error) error {
			if p == dir && errors.Is(e, os.ErrNotExist) {
				return nil
			}
			if e != nil {
				return e
			}
			if d.IsDir() {
				return nil
			}
			if !d.Type().IsRegular() {
				return fs.ErrInvalid
			}
			if !strings.HasSuffix(p, ".jsonl") && !strings.HasSuffix(p, ".json") {
				return nil
			}
			f, e := os.Open(p)
			if e != nil {
				return e
			}
			defer f.Close()
			if rel == pool+"drafts" {
				var refs []struct {
					Owner  string
					Sha256 string
					Source string
				}
				if json.NewDecoder(f).Decode(&refs) != nil {
					return fs.ErrInvalid
				}
				for _, ref := range refs {
					if ref.Owner == canvas && ref.Source != "library" {
						used[ref.Sha256] = true
					}
				}
				return nil
			}
			return retainLogFiles(f, strings.HasSuffix(p, ".jsonl"), used)
		})
		if err != nil {
			return nil, err
		}
	}

	return used, nil
}

// Check every branch, including conversations in archived and trashed
// Spaces. A missing transcript stops collection before deleting any blobs.
func (r Roots) retainConversations(used map[string]bool) error {
	root, err := os.OpenRoot(r.Library)
	if err != nil {
		return err
	}
	defer root.Close()
	g, err := spaces.Open(root)
	if err != nil {
		return err
	}
	for _, c := range g.Conversations {
		if c.Kind != "assistant" {
			continue
		}
		name := c.Dir(g.Format, g.Spaces[c.SpaceID]) + "/turns.jsonl"
		f, e := vault.OpenFile(root, name)
		if e != nil {
			return e
		}
		e = retainLogFiles(f, true, used)
		f.Close()
		if e != nil {
			return e
		}
	}
	return nil
}

func retainLogFiles(f *os.File, lines bool, used map[string]bool) error {
	// Detach markers are local to one SDK log and one run. A copy on
	// another branch or in another session independently retains the blob.
	runs := map[string]map[string]bool{}
	scan := bufio.NewScanner(f)
	scan.Buffer(nil, spaces.AssistantLimit)
	for scan.Scan() {
		line := bytes.TrimSpace(scan.Bytes())
		if len(line) == 0 {
			continue
		}
		if lines && !json.Valid(line) {
			return fs.ErrInvalid
		}
		refs := used
		if lines {
			var entry struct {
				Type       string
				CustomType string
				Data       json.RawMessage
			}
			if json.Unmarshal(line, &entry) != nil {
				return fs.ErrInvalid
			}
			if entry.Type == "custom" && (entry.CustomType == "coursive.run" || entry.CustomType == "coursive.detach") {
				var data struct {
					RunID string
					Hash  string
				}
				if json.Unmarshal(entry.Data, &data) != nil {
					return fs.ErrInvalid
				}
				if entry.CustomType == "coursive.detach" {
					if !digestName.MatchString(data.Hash) || data.RunID == "" {
						return fs.ErrInvalid
					}
					delete(runs[data.RunID], data.Hash)
					continue
				}
				if data.RunID != "" {
					if runs[data.RunID] != nil {
						return fs.ErrInvalid
					}
					refs = map[string]bool{}
					runs[data.RunID] = refs
				}
			}
		}
		for _, id := range digestToken.FindAllString(string(line), -1) {
			refs[id] = true
		}
	}
	for _, refs := range runs {
		for id := range refs {
			used[id] = true
		}
	}
	return scan.Err()
}

// Explicit deletion checks local references again under the same lock as
// draft publication and GC. A canvas must also check its own sidecars.
func (s *Service) DeleteAttachment(id, canvas string, canvasDelete func() error) error {
	if !digestName.MatchString(id) || (canvas != "") != (canvasDelete != nil) {
		return fs.ErrInvalid
	}
	s.attachmentMu.Lock()
	defer s.attachmentMu.Unlock()
	used, err := s.Roots.attachmentReferences(canvas)
	if err != nil {
		return err
	}
	if used[id] {
		return fs.ErrExist
	}
	if canvasDelete != nil {
		return canvasDelete()
	}
	dir := filepath.Join(s.Roots.Data, blobs, id[:2])
	if err = safeWorkingPath(dir, s.Roots.Data); err != nil {
		return err
	}
	root, err := os.OpenRoot(dir)
	if err != nil {
		return err
	}
	defer root.Close()
	st, err := root.Lstat(id)
	if err != nil {
		return err
	}
	if !st.Mode().IsRegular() {
		return fs.ErrInvalid
	}
	return root.Remove(id)
}

func (s *Service) SaveAttachmentDraft(thread string, body []byte) (json.RawMessage, error) {
	s.attachmentMu.Lock()
	defer s.attachmentMu.Unlock()
	return s.Roots.AttachmentDraft(thread, body)
}

func (s *Service) sweepAttachments(now time.Time) error {
	s.attachmentMu.Lock()
	defer s.attachmentMu.Unlock()
	if now.Before(s.nextAttachmentSweep) {
		return nil
	}
	s.nextAttachmentSweep = now.Add(12 * time.Hour)
	if _, err := os.Lstat(filepath.Join(s.Roots.Data, blobs)); errors.Is(err, os.ErrNotExist) {
		return nil
	} else if err != nil {
		return err
	}
	return s.Roots.collectAttachments(now)
}
