package spaces

import (
	"encoding/json"
	"errors"
	"github.com/walkerkiller/coursive/daemon/internal/canvasfiles"
	"io/fs"
	"net/url"
	"os"
	"strings"
)

// Look up logical identities only on explicit navigation. Portable library
// links must work before a local search index has been built.
func (g *Graph) resolveCard(root *os.Root, u *url.URL, id, slug string) (Destination, error) {
	var result Destination
	if strings.ContainsAny(id+slug, "/\\\r\n") || (u.Host == "term") != (slug != "") || strings.HasSuffix(u.Path, "/") {
		return result, ErrGraph
	}
	scope := u.Query().Get("canvas_id")
	for _, b := range g.Canvases {
		if scope != "" && scope != b.ID {
			continue
		}
		s, ok := g.Spaces[b.SpaceID]
		if !ok {
			return Destination{}, ErrGraph
		}
		board, e := root.OpenRoot(b.Dir(s))
		if e != nil {
			return Destination{}, e
		}
		v, e := canvasfiles.Current(board)
		board.Close()
		if errors.Is(e, fs.ErrNotExist) {
			continue
		}
		if e != nil || v.Incomplete {
			return Destination{}, ErrGraph
		}
		if len(v.Document) == 0 {
			continue
		}
		var d struct {
			Objects []struct {
				ID    string `json:"id"`
				Scope string `json:"term_scope"`
				Slug  string `json:"term_slug"`
			} `json:"objects"`
		}
		if json.Unmarshal(v.Document, &d) != nil {
			return Destination{}, ErrGraph
		}
		for _, o := range d.Objects {
			match := u.Host == "card" && o.ID == id || u.Host == "term" && o.Scope == id && o.Slug == slug
			if !match {
				continue
			}
			if result.CanvasID != "" || !validID(o.ID) {
				return Destination{}, ErrGraph
			}
			result = Destination{Kind: "canvas", SpaceID: b.SpaceID, CanvasID: b.ID, ObjectID: o.ID, URI: URI("canvas", b.ID, o.ID)}
			if src, ok := g.Source(b); ok {
				result.LectureID = src.LectureID
				result.CourseID = src.CourseID
			}
		}
	}
	if result.CanvasID == "" {
		return result, fs.ErrNotExist
	}
	return result, nil
}
