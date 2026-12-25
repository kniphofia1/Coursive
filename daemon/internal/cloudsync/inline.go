package cloudsync

import (
	"bytes"
	"encoding/json"
	"io"
	"strings"
)

// InlineAppend is optional. It describes exactly one conditional head
// replacement. Receivers verify both tags, including the entire resulting
// head, before using any bytes. A missed notification costs a normal pull.
type InlineAppend struct {
	Before      int64
	Name, Prior string
	Added       map[string]json.RawMessage
	State       json.RawMessage `json:"state,omitempty"`
	Objects     map[string][]byte
}

// Keep one bounded append in memory per active namespace, never a history.
// No mutable records, removals, initial snapshots or media are inlined.
func (h *Handler) inlineAppend(prefix, name string, before int64, old, next []byte) *InlineAppend {
	if !strings.HasPrefix(name, "devices/") || len(old) == 0 || len(next) > 8<<20 || len(old) > 8<<20 || bytes.Equal(old, next) {
		return nil
	}
	type head struct {
		Files map[string]json.RawMessage
		State json.RawMessage `json:"state,omitempty"`
	}
	var a, b head
	if json.Unmarshal(old, &a) != nil || json.Unmarshal(next, &b) != nil || len(b.Files) <= len(a.Files) || len(b.Files)-len(a.Files) > 48 || len(b.State) > 64<<10 {
		return nil
	}
	for p, v := range a.Files {
		if !bytes.Equal(v, b.Files[p]) {
			return nil
		}
		delete(b.Files, p)
	}
	patch := &InlineAppend{Before: before, Name: name, Prior: etag(old), Added: b.Files, State: b.State, Objects: map[string][]byte{}}
	remaining := 256 << 10
	for p, v := range b.Files {
		remaining -= len(p) + len(v)
		var e struct {
			Hash string `json:"sha256"`
			Size int64
		}
		if !strings.Contains(p, "/study-parts/") || json.Unmarshal(v, &e) != nil || !namespace.MatchString(e.Hash) || e.Size <= 0 || e.Size > int64(remaining) {
			return nil
		}
		key := prefix + "/objects/" + e.Hash
		st, err := h.Root.Lstat(key)
		if err != nil || !st.Mode().IsRegular() || st.Size() != e.Size {
			return nil
		}
		r, err := h.Root.Open(key)
		if err != nil {
			return nil
		}
		data, err := io.ReadAll(io.LimitReader(r, e.Size+1))
		r.Close()
		if err != nil || int64(len(data)) != e.Size || etag(data) != "\""+e.Hash+"\"" {
			return nil
		}
		patch.Objects[e.Hash] = data
		remaining -= len(data)
	}
	return patch
}
