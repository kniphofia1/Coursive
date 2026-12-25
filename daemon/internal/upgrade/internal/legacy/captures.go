package legacy

import (
	"encoding/json"
	"fmt"
	"path"
	"strconv"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
)

// An attachment is immutable evidence of a particular selection. A later
// deletion of its source must never bind it to another card at that position.
func selectionKey(a object) string {
	id := str(a["objectId"])
	if id == "" {
		id = str(a["object_id"])
	}
	key, _ := json.Marshal([]any{id, a["kind"], a["document_id"], a["page"], a["fingerprint"], a["stroke_ids"], a["region"], a["ink_region"], a["start"], a["end"], a["quote"]})
	return string(key)
}

// Snapshot returns a verified original capture only for a missing target.
// Missing anchors without a corresponding capture still fail verification.
func (b *Board) Snapshot(a object) string {
	missing := !b.cards[str(a["objectId"])]
	for _, stroke := range list(a["stroke_ids"]) {
		if !b.strokes[str(stroke)] {
			missing = true
		}
	}
	if !missing {
		return ""
	}
	if capture := b.captures[selectionKey(a)]; capture != "" {
		return capture
	}
	return b.page(a)
}

func (b *Board) page(a object) string {
	if a["kind"] != "pdf" {
		return ""
	}
	return b.pages[str(a["document_id"])+"/page-"+fmt.Sprint(a["page"])+".png"]
}
func (b *Board) CapturedPage(a object) bool {
	return b.captures[selectionKey(a)] == "" && b.page(a) != ""
}

func (t *Tree) indexCaptures(files []Target) error {
	for _, item := range files {
		b := item.Board
		if b == nil || item.Role != "material" || !strings.HasPrefix(item.Name, b.Dir+"/study-assets/") || path.Ext(item.Name) != ".json" {
			continue
		}
		// A deleted PDF card can also be addressed by its saved document and
		// page. Never guess a page from another document or nearby selection.
		rel := strings.TrimPrefix(item.Name, b.Dir+"/study-assets/")
		if doc, file, ok := strings.Cut(rel, "/"); ok && strings.HasPrefix(file, "page-") {
			n, e := strconv.Atoi(strings.TrimSuffix(strings.TrimPrefix(file, "page-"), ".json"))
			base := path.Dir(item.Name)
			source := t.Paths[base+"/source.pdf"]
			pageName := "page-" + strconv.Itoa(n) + ".png"
			image := t.Paths[base+"/"+pageName]
			var page struct {
				File                 string
				Width, Height, Count int
			}
			if e == nil && n > 0 && source.ID != "" && image.ID != "" && spaces.Read(t.Root, item.Name, &page) == nil && page.Width > 0 && page.Height > 0 && page.Count >= n && (page.File == pageName || page.File == base+"/"+pageName) {
				if b.pages == nil {
					b.pages = map[string]string{}
				}
				b.pages[doc+"/"+pageName] = image.ID
			}
			continue
		}
		var meta struct {
			Resource  string
			SHA256    string
			Selection struct{ Sources []object }
		}
		if err := spaces.Read(t.Root, item.Name, &meta); err != nil {
			return err
		}
		image, ok := t.Paths[meta.Resource]
		if !ok || image.Hash != meta.SHA256 || image.SpaceID != b.Canvas.SpaceID || path.Dir(item.Name) != path.Dir(meta.Resource) || path.Ext(meta.Resource) != ".png" {
			continue
		}
		if b.captures == nil {
			b.captures = map[string]string{}
		}
		for _, a := range meta.Selection.Sources {
			key := selectionKey(a)
			if b.captures[key] == "" {
				b.captures[key] = image.ID
			}
		}
	}
	return nil
}
