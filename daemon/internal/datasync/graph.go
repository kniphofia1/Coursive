package datasync

import (
	"fmt"
	"io"
	"maps"
	"os"
	"path"
	"slices"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
)

// A successful graph validation depends on the complete owner set, each
// structural document and transcript digest, and the referenced materials.
// Recheck material hash and size constraints on every projection.
type graphReceipt struct {
	Inputs    map[string]string
	Materials map[string]Entry
}

func (r graphReceipt) checkMaterials(files map[string]folderEntry) error {
	for name, m := range r.Materials {
		entry, ok := files[name]
		if (!ok || entry.Deleted != 0) && isVideo(name) {
			continue
		}
		if !ok || entry.Deleted != 0 || entry.Hash != m.Hash || entry.Size != m.Size {
			return fmt.Errorf("unresolved material %s", name)
		}
	}
	return nil
}

func validateGraph(id string, files map[string]folderEntry, source func(string) (string, error), cache *folderCache) error {
	records := map[string]map[string]bool{}
	for p, v := range files {
		if v.Deleted != 0 || !strings.HasPrefix(p, "library/spaces/") {
			continue
		}
		parts := strings.Split(strings.TrimPrefix(p, "library/"), "/")
		if !libraryFile(strings.Join(parts, "/"), true) {
			return fmt.Errorf("invalid graph path %s", p)
		}
		add := func(dir, key string) {
			if records[dir] == nil {
				records[dir] = map[string]bool{}
			}
			records[dir][key] = true
		}
		add("spaces", parts[1])
		if parts[2] == "canvases" || parts[2] == "conversations" {
			add(strings.Join(parts[:3], "/"), parts[3])
		}
	}
	receipt := graphReceipt{Inputs: map[string]string{}, Materials: map[string]Entry{}}
	for dir, keys := range records {
		for key := range keys {
			leaves := []string{"space.json"}
			switch path.Base(dir) {
			case "canvases":
				leaves = []string{"canvas.json"}
			case "conversations":
				leaves = []string{"conversation.json", "turns.jsonl", "tree.json"}
			}
			for _, leaf := range leaves {
				name := path.Join("library", dir, key, leaf)
				v, ok := files[name]
				if ok && v.Deleted == 0 {
					receipt.Inputs[name] = v.Hash
				} else {
					receipt.Inputs[name] = ""
				}
			}
		}
	}
	if cache != nil && cache.Graph.Inputs != nil && maps.Equal(cache.Graph.Inputs, receipt.Inputs) {
		return cache.Graph.checkMaterials(files)
	}
	walk := func(dir, leaf string, fn func(string) error) error {
		var names []string
		for k := range records[dir] {
			names = append(names, path.Join(dir, k, leaf))
		}
		slices.Sort(names)
		for _, name := range names {
			if err := fn(name); err != nil {
				return fmt.Errorf("%s: %w", name, err)
			}
		}
		return nil
	}
	read := func(name string, out any) error {
		p := "library/" + name
		if v, ok := files[p]; !ok || v.Deleted != 0 {
			return fmt.Errorf("missing owner %s", p)
		}
		abs, err := source(p)
		if err != nil {
			return err
		}
		return ReadFolderIndex(abs, out)
	}
	g, err := spaces.Validate(spaces.Format{LibraryID: id, Version: spaces.Version}, read, walk)
	if err != nil {
		return err
	}
	for _, m := range g.Materials {
		name := "library/" + g.Spaces[m.SpaceID].Dir() + "/" + m.Path
		receipt.Materials[name] = Entry{Hash: m.Hash, Size: m.Size}
	}
	if err := receipt.checkMaterials(files); err != nil {
		return err
	}
	for _, c := range g.Conversations {
		file := "tree.json"
		if c.Kind == "assistant" {
			file = "turns.jsonl"
		}
		name := "library/" + c.Dir(g.Format, g.Spaces[c.SpaceID]) + "/" + file
		if v, ok := files[name]; !ok || v.Deleted != 0 {
			return fmt.Errorf("missing conversation %s", name)
		}
		if c.Kind == "assistant" {
			abs, err := source(name)
			if err != nil {
				return err
			}
			f, err := os.Open(abs)
			if err != nil {
				return err
			}
			raw, err := io.ReadAll(io.LimitReader(f, spaces.AssistantLimit+1))
			f.Close()
			if err != nil {
				return err
			}
			if err = spaces.ValidateAssistantLog(c.ID, raw); err != nil {
				return fmt.Errorf("invalid transcript %s: %w", name, err)
			}
		}
	}
	if cache != nil {
		cache.Graph = receipt
	}
	return nil
}
