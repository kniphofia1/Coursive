package datasync

import (
	"cmp"
	"encoding/json"
	"errors"
	"maps"
	"math"
	"slices"
)

type operation struct {
	Entry
	Clock map[string]uint64 `json:"clock"`
}

func compareOperation(a, b operation) int {
	if c := cmp.Compare(max(a.MTime, a.Deleted), max(b.MTime, b.Deleted)); c != 0 {
		return c
	}
	if (a.Deleted != 0) != (b.Deleted != 0) {
		if a.Deleted != 0 {
			return 1
		}
		return -1
	}
	return cmp.Compare(a.Hash, b.Hash)
}

func operations(e folderEntry) []operation {
	if len(e.Frontier) > 0 {
		return e.Frontier
	}
	if len(e.Clock) == 0 {
		return nil
	}
	return []operation{{e.Entry, e.Clock}}
}

func dominates(a, b map[string]uint64) bool {
	for k, n := range b {
		if a[k] < n {
			return false
		}
	}
	return true
}
func joinClock(a, b map[string]uint64) map[string]uint64 {
	out := map[string]uint64{}
	for k, n := range a {
		out[k] = n
	}
	for k, n := range b {
		if n > out[k] {
			out[k] = n
		}
	}
	return out
}

func combine(a, b folderEntry) folderEntry {
	// Most paths have a single causal winner. Keep the returned clock private
	// because the next local edit may increment it in place.
	if len(a.Frontier) == 0 && len(b.Frontier) == 0 {
		switch {
		case len(a.Clock) == 0 && len(b.Clock) == 0:
			return folderEntry{}
		case len(b.Clock) == 0:
			return folderEntry{Entry: a.Entry, Clock: maps.Clone(a.Clock)}
		case len(a.Clock) == 0:
			return folderEntry{Entry: b.Entry, Clock: maps.Clone(b.Clock)}
		}
		ab, ba := dominates(a.Clock, b.Clock), dominates(b.Clock, a.Clock)
		if ab && (!ba || compareOperation(operation{a.Entry, a.Clock}, operation{b.Entry, b.Clock}) >= 0) {
			return folderEntry{Entry: a.Entry, Clock: maps.Clone(a.Clock)}
		}
		if ba {
			return folderEntry{Entry: b.Entry, Clock: maps.Clone(b.Clock)}
		}
	}
	candidates := append(slices.Clone(operations(a)), operations(b)...)
	frontier := make([]operation, 0, len(candidates))
	for i, v := range candidates {
		covered := false
		for j, other := range candidates {
			if i == j || !dominates(other.Clock, v.Clock) {
				continue
			}
			if !dominates(v.Clock, other.Clock) || compareOperation(other, v) > 0 || compareOperation(other, v) == 0 && j < i {
				covered = true
				break
			}
		}
		if !covered {
			frontier = append(frontier, v)
		}
	}
	if len(frontier) == 0 {
		return folderEntry{}
	}
	slices.SortFunc(frontier, func(a, b operation) int {
		if c := compareOperation(b, a); c != 0 {
			return c
		}
		return cmp.Compare(clockKey(a.Clock), clockKey(b.Clock))
	})
	e := folderEntry{Entry: frontier[0].Entry}
	for _, v := range frontier {
		e.Clock = joinClock(e.Clock, v.Clock)
	}
	if len(frontier) > 1 {
		e.Frontier = frontier
	}
	return e
}

func clockKey(c map[string]uint64) string { b, _ := json.Marshal(c); return string(b) }

func validateClocks(e folderEntry) error {
	valid := func(c map[string]uint64) bool {
		if len(c) == 0 {
			return false
		}
		for id, n := range c {
			if id == "" || n == 0 || n == math.MaxUint64 {
				return false
			}
		}
		return true
	}
	if !valid(e.Clock) {
		return errors.New("设备清单缺少有效的版本向量")
	}
	for _, op := range e.Frontier {
		if !valid(op.Clock) {
			return errors.New("并发记录版本向量无效")
		}
	}
	return nil
}
