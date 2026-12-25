package canvasfiles

import (
	"bytes"
	"encoding/json"
	"os"
	"slices"
	"strings"
)

// Missing optional v5 extensions mean "unobserved" on an older writer.
// Null is an explicit reset. Never copy fields across an entity replacement.
func inheritExtensions(row, old document, ink bool) {
	if old == nil || stringField(row, "id") != stringField(old, "id") {
		return
	}
	if !ink {
		if stringField(row, "type") != stringField(old, "type") || stringField(row, "path") != stringField(old, "path") {
			return
		}
		if row["media_ref"] == nil && old["media_ref"] != nil {
			row["media_ref"] = old["media_ref"]
		}
		if old["media_ref"] != nil && !bytes.Equal(old["media_ref"], []byte("null")) && bytes.Equal(row["media_ref"], old["media_ref"]) && row["transcript"] == nil && old["transcript"] != nil {
			row["transcript"] = old["transcript"]
		}
		return
	}
	if old["brush"] == nil || stringField(row, "tool") != stringField(old, "tool") {
		return
	}
	var src, dst document
	if json.Unmarshal(old["brush"], &src) != nil {
		return
	}
	if row["brush"] == nil {
		if src["taper_start"] != nil || src["taper_end"] != nil || src["velocity_pressure"] != nil {
			row["brush"] = old["brush"]
		}
		return
	}
	if json.Unmarshal(row["brush"], &dst) != nil || dst == nil || stringField(src, "family") != stringField(dst, "family") {
		return
	}
	changed := false
	for _, key := range []string{"taper_start", "taper_end", "velocity_pressure"} {
		if dst[key] == nil && src[key] != nil {
			dst[key] = src[key]
			changed = true
		}
	}
	if changed {
		row["brush"], _ = json.Marshal(dst)
	}
}

// Each ink blob can contain several strokes with different winning writers.
// Resolve extensions by entity key after unpacking the batch.
func concurrentExtensions(root *os.Root, frontier map[string][]string, index map[string]revision, owners map[string]string) func(string, document) error {
	remaining := 2 * DocumentLimit
	inkCache := map[string]map[string]document{}
	return func(key string, row document) error {
		if len(frontier[key]) < 2 {
			return nil
		}
		peers := slices.Clone(frontier[key])
		slices.SortFunc(peers, func(a, b string) int {
			if a == b {
				return 0
			}
			if index[a].winsOver(index[b]) {
				return -1
			}
			return 1
		})
		for _, id := range peers {
			hash := index[id].Parts[key]
			if id == owners[key] || hash == "" {
				continue
			}
			ink := strings.HasPrefix(key, "ink/")
			if ink && inkCache[hash] != nil {
				inheritExtensions(row, inkCache[hash][key], true)
				continue
			}
			data, err := readVerifiedPart(root, key, hash)
			if err != nil {
				return err
			}
			remaining -= len(data)
			if remaining < 0 {
				return ErrInvalid
			}
			if ink {
				batch, err := readRows[document](data, "strokes")
				if err != nil || len(batch) > maxInkBatch {
					return ErrInvalid
				}
				inkCache[hash] = map[string]document{}
				for _, stroke := range batch {
					inkCache[hash]["ink/"+digest([]byte(stringField(stroke, "id")))] = stroke
				}
				inheritExtensions(row, inkCache[hash][key], true)
			} else {
				var prior record
				if json.Unmarshal(data, &prior) != nil || prior.Value == nil || readCard(prior.Value) != nil {
					return ErrInvalid
				}
				inheritExtensions(row, prior.Value, false)
			}
		}
		return nil
	}
}
