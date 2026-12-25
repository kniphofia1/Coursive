package legacy

import (
	"encoding/json"
	"fmt"
	"path"
	"strings"
)

// Bind inventories after media deduplication, including lecture-relative
// names. Missing downloads remain provider records without a local path.
func (t *Tree) bindSources() error {
	owners := map[string]string{}
	for dir, b := range t.Boards {
		owners[b.Canvas.ID] = dir
	}
	for _, s := range t.DistinctSpaces() {
		for i, src := range s.Sources {
			if src.LectureID == "" {
				continue
			}
			dir := owners[src.CanvasID]
			val, err := decode(src.Metadata)
			if err != nil {
				return err
			}
			meta, ok := val.(object)
			if !ok || dir == "" {
				return fmt.Errorf("invalid source %q", src.LectureID)
			}
			resolve := func(rel string) string {
				if m, ok := t.Paths[path.Join(dir, rel)]; ok && m.SpaceID == s.ID {
					return m.Path
				}
				if m, ok := t.Paths[rel]; ok && m.SpaceID == s.ID {
					return m.Path
				}
				return ""
			}
			var files []any
			for _, v := range list(meta["files"]) {
				// An entry the old app could not read either lists nothing.
				item, ok := v.(object)
				if !ok {
					continue
				}
				rel := str(item["path"])
				if rel == "" {
					continue
				}
				if mapped := resolve(rel); mapped != "" {
					item["path"] = mapped
					files = append(files, item)
					continue
				}
				if str(item["kind"]) == "slides" {
					for _, f := range t.Files {
						if strings.HasPrefix(f.Name, path.Join(dir, rel)+"/") && Media(f.Name) {
							files = append(files, object{"kind": "slide", "path": resolve(f.Name), "bytes": f.Size})
						}
					}
				}
			}
			meta["files"] = files
			var notes []string
			for _, v := range list(meta["notes"]) {
				if mapped := resolve(str(v)); mapped != "" {
					notes = append(notes, mapped)
				}
			}
			meta["notes"] = notes
			if rel := str(meta["timeline"]); rel != "" {
				meta["timeline"] = resolve(rel)
			}
			s.Sources[i].Metadata, err = json.Marshal(meta)
			if err != nil {
				return err
			}
		}
	}
	return nil
}
