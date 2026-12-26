package canvasfiles

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"maps"
	"os"
	"path"
	"slices"
	"sort"
	"strings"
	"sync"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

type change struct {
	Origin        string            `json:"origin,omitempty"`
	UpdatedAt     int64             `json:"updated_at,omitempty"`
	SchemaVersion int               `json:"schemaVersion,omitempty"`
	Version       int               `json:"version,omitempty"`
	Parents       []string          `json:"parents"`
	Parts         map[string]string `json:"parts"`
}
type revision struct {
	id string
	change
	height int
}
type View struct {
	Document   []byte
	Heads      []string
	Token      string
	Incomplete bool
	parts      map[string]string
	projected  map[string][]byte
}

func validKey(key string) bool {
	kind, id, ok := strings.Cut(key, "/")
	if !ok {
		return false
	}
	switch kind {
	case "board":
		return id == "state"
	case "orders":
		return id == "ink" || id == "cards" || id == "edges" || id == "plugins" || id == "decisions" || id == "presentations"
	case "ink", "cards", "edges", "plugins", "decisions", "presentations":
		return validHash(id)
	}
	return false
}

func readFile(root *os.Root, name string, limit int64) ([]byte, error) {
	st, err := root.Lstat(name)
	if err != nil {
		return nil, err
	}
	if !st.Mode().IsRegular() || st.Size() > limit {
		return nil, ErrInvalid
	}
	f, err := root.Open(name)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	b, err := io.ReadAll(io.LimitReader(f, limit+1))
	if int64(len(b)) > limit {
		return nil, ErrInvalid
	}
	return b, err
}

func readVerifiedPart(root *os.Root, key, hash string) ([]byte, error) {
	if !validHash(hash) {
		return nil, ErrInvalid
	}
	b, err := readFile(root, blobPath(key, hash), DocumentLimit)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	if err != nil || digest(b) != hash {
		return nil, ErrIncomplete
	}
	return b, nil
}

// publish uses the content hash as the final name. Replicas can deliver a
// change record before a blob; readers continue at the last complete revision.
func publish(root *os.Root, name string, data []byte) error {
	dir := path.Dir(name)
	if err := vault.At(root).MkdirAll(dir, 0700); err != nil {
		return err
	}
	if prior, err := readFile(root, name, DocumentLimit*2); err == nil {
		if !bytes.Equal(data, prior) {
			return fmt.Errorf("%w: %s", ErrConflict, name)
		}
		return nil
	} else if !errors.Is(err, os.ErrNotExist) {
		return err
	}
	err := filecommit.PrivateBytes(root, name, data)
	var renameErr *os.LinkError
	if errors.As(err, &renameErr) {
		if prior, e := readFile(root, name, DocumentLimit*2); e == nil && bytes.Equal(data, prior) {
			return nil
		}
	}
	return err
}

// Immutable blobs can flush together. Limit open files even on a large import,
// and wait for every write in the batch before returning an error or committing.
func publishBlobs(root *os.Root, blobs map[string][]byte) error {
	for batch := range slices.Chunk(slices.Collect(maps.Keys(blobs)), 4) {
		var writes sync.WaitGroup
		errs := make([]error, len(batch))
		for i, name := range batch {
			writes.Go(func() { errs[i] = publish(root, name, blobs[name]) })
		}
		writes.Wait()
		if err := errors.Join(errs...); err != nil {
			return err
		}
	}
	return nil
}

func history(root *os.Root) ([]revision, bool, error) {
	dir, err := root.Open("changes")
	if errors.Is(err, os.ErrNotExist) {
		return nil, false, nil
	}
	if err != nil {
		return nil, false, err
	}
	defer dir.Close()
	entries, err := dir.ReadDir(65537)
	if err != nil && err != io.EOF {
		return nil, false, err
	}
	if len(entries) > 65536 {
		return nil, false, ErrInvalid
	}
	nodes := map[string]revision{}
	children := map[string][]string{}
	pending := map[string]int{}
	queue := []string{}
	delayed := false
	for _, entry := range entries {
		name := entry.Name()
		id := strings.TrimSuffix(name, ".json")
		if name == id || !validHash(id) {
			continue
		}
		b, e := readFile(root, "changes/"+name, 4<<20)
		if e != nil {
			return nil, false, e
		}
		var c change
		if digest(b) != id || json.Unmarshal(b, &c) != nil || (c.Origin != "" && !validHash(c.Origin)) || (c.SchemaVersion < 1 && c.Version != 1) || len(c.Parts) > 50000 || len(c.Parents) > 4096 {
			delayed = true
			continue
		}
		seen := map[string]bool{}
		for _, parent := range c.Parents {
			if !validHash(parent) || seen[parent] {
				return nil, false, ErrInvalid
			}
			seen[parent] = true
			children[parent] = append(children[parent], id)
		}
		for key, h := range c.Parts {
			if !validKey(key) || h != "" && !validHash(h) {
				return nil, false, ErrInvalid
			}
		}
		nodes[id] = revision{id: id, change: c}
		pending[id] = len(c.Parents)
		if len(c.Parents) == 0 {
			queue = append(queue, id)
		}
	}
	out := make([]revision, 0, len(nodes))
	for i := 0; i < len(queue); i++ {
		node := nodes[queue[i]]
		out = append(out, node)
		for _, id := range children[node.id] {
			child := nodes[id]
			child.height = max(child.height, node.height+1)
			nodes[id] = child
			pending[id]--
			if pending[id] == 0 {
				queue = append(queue, id)
			}
		}
	}
	sort.Slice(out, func(i, j int) bool {
		if out[i].height != out[j].height {
			return out[i].height < out[j].height
		}
		return out[i].id < out[j].id
	})
	return out, delayed || len(nodes) != len(out), nil
}

// Ancestor membership is only tested between writers of the same part.
func ancestor(index map[string]revision, id string, node revision) bool {
	height := index[id].height
	pending := append([]string(nil), node.Parents...)
	seen := map[string]bool{}
	for len(pending) > 0 {
		last := len(pending) - 1
		p := pending[last]
		pending = pending[:last]
		if p == id {
			return true
		}
		if !seen[p] && index[p].height > height {
			seen[p] = true
			pending = append(pending, index[p].Parents...)
		}
	}
	return false
}

// ReadAt projects the specified revision and its ancestors. An empty request
// merges all complete heads. Concurrent versions remain readable by ID.
func ReadAt(root *os.Root, target string) (View, error) {
	nodes, delayed, err := history(root)
	if err != nil {
		return View{}, err
	}
	chosen := map[string]bool{}
	if target != "" {
		if !validHash(target) {
			return View{}, ErrInvalid
		}
		chosen[target] = true
		found := false
		for i := len(nodes) - 1; i >= 0; i-- {
			n := nodes[i]
			if !chosen[n.id] {
				continue
			}
			if n.id == target {
				found = true
			}
			for _, p := range n.Parents {
				chosen[p] = true
			}
		}
		if !found {
			return View{}, ErrIncomplete
		}
	}
	index := make(map[string]revision, len(nodes))
	for _, n := range nodes {
		index[n.id] = n
	}
	excluded := map[string]bool{}
	for {
		parts := map[string]string{}
		owners := map[string]string{}
		tips := map[string]bool{}
		frontier := map[string][]string{}
		for _, n := range nodes {
			if target != "" && !chosen[n.id] {
				continue
			}
			for _, p := range n.Parents {
				if excluded[p] {
					excluded[n.id] = true
					break
				}
			}
			if excluded[n.id] {
				continue
			}
			for _, p := range n.Parents {
				delete(tips, p)
			}
			tips[n.id] = true
			for key := range n.Parts {
				prior := frontier[key]
				kept := prior[:0]
				for _, id := range prior {
					if !ancestor(index, id, n) {
						kept = append(kept, id)
					}
				}
				frontier[key] = append(kept, n.id)
			}
		}
		for key, ids := range frontier {
			winner := index[ids[0]]
			for _, id := range ids[1:] {
				other := index[id]
				if other.winsOver(winner) {
					winner = other
				}
			}
			owners[key] = winner.id
			if hash := winner.Parts[key]; hash != "" {
				parts[key] = hash
			}
		}
		if len(tips) == 0 {
			if delayed || len(excluded) > 0 {
				return View{}, ErrIncomplete
			}
			return View{}, nil
		}
		var failed string
		projected := map[string][]byte{}
		doc, e := decode(parts, func(key, h string) ([]byte, error) {
			b, e := readVerifiedPart(root, key, h)
			if e == nil && strings.HasPrefix(key, "cards/") && len(frontier[key]) > 1 {
				merged, err := projectResponses(root, key, b, frontier[key], index, nodes)
				if errors.Is(err, ErrIncomplete) {
					delayed = true
				} else if err != nil {
					return nil, err
				} else if !bytes.Equal(merged, b) {
					projected[key] = merged
					b = merged
				}
			}
			if !errors.Is(e, ErrIncomplete) {
				return b, e
			}
			ownerKey := key
			if strings.HasPrefix(key, "bodies/") {
				ownerKey = "cards/" + strings.TrimPrefix(key, "bodies/")
			}
			failed = owners[ownerKey]
			return nil, ErrIncomplete
		}, concurrentExtensions(root, frontier, index, owners))
		if errors.Is(e, ErrIncomplete) && target == "" && failed != "" && !excluded[failed] {
			excluded[failed] = true
			delayed = true
			continue
		}
		if e != nil {
			return View{}, e
		}
		heads := make([]string, 0, len(tips))
		for h := range tips {
			heads = append(heads, h)
		}
		sort.Strings(heads)
		return View{Document: doc, Heads: heads, Token: digest([]byte(strings.Join(heads, "\n"))), Incomplete: delayed, parts: parts, projected: projected}, nil
	}
}

func Save(root *os.Root, base View, raw []byte) (View, error) {
	return save(root, base, raw, "")
}

func save(root *os.Root, base View, raw []byte, decisionID string, patches ...DeskPatch) (View, error) {
	return saveAt(root, base, raw, time.Now().UnixMilli(), decisionID, patches...)
}

// SaveRevision preserves the origin timestamp when replaying a linear revision.
func SaveRevision(root *os.Root, base View, raw []byte, updatedAt int64) (View, error) {
	return saveAt(root, base, raw, updatedAt, "")
}

func saveAt(root *os.Root, base View, raw []byte, updatedAt int64, decisionID string, patches ...DeskPatch) (View, error) {
	current, err := ReadAt(root, "")
	if err != nil {
		return View{}, err
	}
	if current.Incomplete {
		return View{}, ErrIncomplete
	}
	if current.Token != base.Token {
		return View{}, ErrConflict
	}
	s, err := encode(raw, current, decisionID != "")
	if err != nil {
		return View{}, err
	}
	if decisionID != "" {
		if err = preserveDeskParts(s, current, raw, decisionID, func(key, hash string) ([]byte, error) {
			if data := current.projected[key]; data != nil && current.parts[key] == hash {
				return data, nil
			}
			return readVerifiedPart(root, key, hash)
		}, patches...); err != nil {
			return View{}, err
		}
	}
	delta := map[string]string{}
	for k, v := range s.parts {
		prior := current.parts[k]
		// A normal save compares against the displayed answers, including
		// explicit deletions that happen to recreate the old winning blob.
		if data := current.projected[k]; data != nil && decisionID == "" {
			prior = digest(data)
		}
		if prior != v {
			delta[k] = v
		}
	}
	for k := range current.parts {
		if _, ok := s.parts[k]; !ok {
			delta[k] = ""
		}
	}
	if len(delta) == 0 {
		return current, nil
	}
	blobs := make(map[string][]byte, len(delta))
	for key, hash := range delta {
		if hash == "" {
			continue
		}
		name := blobPath(key, hash)
		data := s.files[name]
		blobs[name] = data
		if strings.HasPrefix(key, "cards/") {
			var r record
			if err := json.Unmarshal(data, &r); err != nil {
				return View{}, err
			}
			if r.Body != "" {
				bodyKey := "bodies/" + strings.TrimPrefix(key, "cards/")
				bodyName := blobPath(bodyKey, r.Body)
				if body, staged := s.files[bodyName]; staged {
					blobs[bodyName] = body
				} else if _, err := readVerifiedPart(root, bodyKey, r.Body); err != nil {
					return View{}, err
				}
			}
		}
	}
	if err := publishBlobs(root, blobs); err != nil {
		return View{}, err
	}
	manifest, err := json.Marshal(change{UpdatedAt: updatedAt, SchemaVersion: SchemaVersion, Parents: current.Heads, Parts: delta})
	if err != nil {
		return View{}, err
	}
	id := digest(manifest)
	if err := publish(root, "changes/"+id+".json", manifest); err != nil {
		return View{}, err
	}
	return ReadAt(root, id)
}
