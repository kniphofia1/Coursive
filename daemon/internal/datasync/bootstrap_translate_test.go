package datasync

import (
	"bytes"
	"encoding/json"
	"errors"
	"reflect"
	"testing"
)

func TestTranslateKeepsOfflineDelta(t *testing.T) {
	s, _ := folderFixture(t)
	routes := noteMapping()
	local := noteMapping()
	const localOnly = "library/notes/mine.md"
	const mine = nativeNote + ".mine"
	const data = "data/agent/usage.jsonl"
	local.Paths[localOnly] = Route{Target: mine, Before: sum(nil), After: sum([]byte("mine")), Size: 4}
	delete(local.Paths, legacyNote)
	s.Mapping = &local
	keep := folderEntry{Entry: Entry{Hash: sum([]byte("old")), Size: 3}, Clock: map[string]uint64{"first": 2}}
	base := folderBase{Version: 4, Library: testLineage, Files: map[string]folderEntry{
		data: keep, legacyNote: keep, localOnly: keep, "library/removed.md": keep,
		nativeNote + ".unmapped": keep, "data/agent/keys.json": keep, "../invalid": keep,
	}}
	routes.Paths["library/absent"] = Route{Target: nativeNote + ".absent", Before: keep.Hash, After: sum(nil)}
	base.Files["library/absent"] = keep
	if err := s.translate(&base, routes, map[string]string{nativeNote: routes.Paths[legacyNote].After, mine: local.Paths[localOnly].After}); err != nil {
		t.Fatal(err)
	}
	repacked := keep
	repacked.Hash, repacked.Size = routes.Paths[legacyNote].After, 4
	want := map[string]folderEntry{data: keep, nativeNote: repacked, mine: keep}
	if base.Version != folderVersion || !reflect.DeepEqual(base.Files, want) {
		t.Fatalf("translated base: %+v", base)
	}
}

func TestTranslateRejectsCollisions(t *testing.T) {
	for _, mode := range []string{"routes", "native", "ambiguous alias"} {
		t.Run(mode, func(t *testing.T) {
			s, _ := folderFixture(t)
			mapping := noteMapping()
			route := mapping.Paths[legacyNote]
			other := "library/notes/second.md"
			if mode == "native" {
				other = "data/agent/usage.jsonl"
				route.Target = other
				mapping.Paths[legacyNote] = route
			} else {
				second := route
				second.Before = sum([]byte("two"))
				if mode == "routes" {
					second.After = sum([]byte("else"))
				}
				mapping.Paths[other] = second
			}
			base := folderBase{Version: 4, Library: testLineage, Files: map[string]folderEntry{
				legacyNote: {Entry: Entry{Hash: route.Before, Size: 3}, Clock: map[string]uint64{"first": 1}},
				other:      {Entry: Entry{Hash: sum([]byte("two")), Size: 3}, Clock: map[string]uint64{"other": 2}},
			}}
			before, _ := json.Marshal(base)
			err := s.translate(&base, mapping, map[string]string{route.Target: route.After})
			after, _ := json.Marshal(base)
			if !errors.Is(err, errLineage) || !bytes.Equal(before, after) {
				t.Fatalf("collision mutated baseline: %s, %v", after, err)
			}
		})
	}
}

func TestTranslateVerifiedAliases(t *testing.T) {
	for _, target := range []string{"library/" + testContent + "shared.mp4", "library/" + testSpace + "space.json"} {
		t.Run(target, func(t *testing.T) {
			s, _ := folderFixture(t)
			output := sum([]byte("shared"))
			mapping := MigrationMap{Library: testLineage, Paths: map[string]Route{}}
			base := folderBase{Version: 4, Library: testLineage, Files: map[string]folderEntry{}}
			for n, key := range []string{"first", "second"} {
				source := "library/" + key
				input := output
				if !IsMedia(target) {
					input = sum([]byte(key))
				}
				mapping.Paths[source] = Route{Target: target, Before: input, After: output, Size: 6}
				base.Files[source] = folderEntry{Entry: Entry{Hash: input, MTime: int64(20 - n)}, Clock: map[string]uint64{key: 1}}
			}
			s.Mapping = &mapping
			if err := s.translate(&base, mapping, map[string]string{target: output}); err != nil {
				t.Fatal(err)
			}
			want := folderEntry{Entry: Entry{Hash: output, Size: 6, MTime: 20}, Clock: map[string]uint64{"first": 1, "second": 1}}
			if len(base.Files) != 1 || !reflect.DeepEqual(base.Files[target], want) {
				t.Fatalf("lost alias: %+v", base)
			}
		})
	}
}
