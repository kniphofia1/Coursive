package canvasfiles

import (
	"context"
	"encoding/json"
	"fmt"
	"io/fs"
	"os"
	"slices"
	"strings"
	"unicode/utf8"
)

// PartRewrite receives a verified split record. Markdown bodies are UTF-8,
// all other records are JSON. Never rewrite an entity's logical identity.
type PartRewrite func(key string, data []byte) ([]byte, error)

// Repack rewrites immutable blobs and translates every parent in topological
// order. Keeping the original delta boundaries preserves concurrent deletes,
// drafts, and edits which are hidden by the current merged projection.
func Repack(ctx context.Context, src, dst *os.Root, rewrite PartRewrite) (map[string]string, error) {
	nodes, incomplete, err := history(src)
	if err != nil {
		return nil, err
	}
	if incomplete || len(nodes) == 0 {
		return nil, ErrIncomplete
	}
	if prior, e := fs.ReadDir(dst.FS(), "."); e != nil || len(prior) != 0 {
		if e != nil {
			return nil, e
		}
		return nil, ErrConflict
	}
	revisions := make(map[string]string, len(nodes))
	blobs := map[string]string{}
	for _, node := range nodes {
		if err = ctx.Err(); err != nil {
			return nil, err
		}
		next := node.change
		next.Origin = node.orderKey()
		next.Parents = slices.Clone(node.Parents)
		for i, parent := range node.Parents {
			if revisions[parent] == "" {
				return nil, ErrIncomplete
			}
			next.Parents[i] = revisions[parent]
		}
		slices.Sort(next.Parents)
		next.Parts = map[string]string{}
		for key, h := range node.Parts {
			if err = ctx.Err(); err != nil {
				return nil, err
			}
			if h == "" {
				next.Parts[key] = ""
				continue
			}
			name := blobPath(key, h)
			if blobs[name] == "" {
				hash, e := rewriteBlob(src, dst, key, h, rewrite)
				if e != nil {
					return nil, fmt.Errorf("revision %s part %s: %w", node.id, key, e)
				}
				blobs[name] = hash
			}
			next.Parts[key] = blobs[name]
		}
		b, e := json.Marshal(next)
		if e != nil {
			return nil, e
		}
		id := digest(b)
		if err = publish(dst, "changes/"+id+".json", b); err != nil {
			return nil, err
		}
		revisions[node.id] = id
	}
	v, err := ReadAt(dst, "")
	if err != nil {
		return nil, err
	}
	if v.Incomplete {
		return nil, ErrIncomplete
	}
	return revisions, nil
}

func rewriteBlob(src, dst *os.Root, key, hash string, rewrite PartRewrite) (string, error) {
	raw, err := readVerifiedPart(src, key, hash)
	if err != nil {
		return "", err
	}
	if strings.HasPrefix(key, "cards/") {
		var rec document
		if err = json.Unmarshal(raw, &rec); err != nil {
			return "", err
		}
		if _, ok := rec["body"]; ok {
			body := stringField(rec, "body")
			if !validHash(body) {
				return "", ErrInvalid
			}
			bodyKey := "bodies/" + strings.TrimPrefix(key, "cards/")
			newHash, e := rewriteBlob(src, dst, bodyKey, body, rewrite)
			if e != nil {
				return "", e
			}
			putString(rec, "body", newHash)
			raw, err = json.Marshal(rec)
			if err != nil {
				return "", err
			}
		}
	}
	if rewrite != nil {
		raw, err = rewrite(key, raw)
		if err != nil {
			return "", err
		}
	}
	if len(raw) > DocumentLimit || !utf8.Valid(raw) || (!strings.HasPrefix(key, "bodies/") && !json.Valid(raw)) {
		return "", ErrInvalid
	}
	out := digest(raw)
	return out, publish(dst, blobPath(key, out), raw)
}

// Equal-clock conflicts retain their original deterministic winner even
// when rewriting material links changes the addressing hashes.
func (r revision) orderKey() string {
	if r.Origin != "" {
		return r.Origin
	}
	return r.id
}

func (r revision) winsOver(other revision) bool {
	if r.UpdatedAt != other.UpdatedAt {
		return r.UpdatedAt > other.UpdatedAt
	}
	if r.orderKey() != other.orderKey() {
		return r.orderKey() > other.orderKey()
	}
	return r.id > other.id
}
