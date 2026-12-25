package spaces

import (
	"errors"
	"io/fs"
	"net/url"
	"os"
	"strings"
)

type Destination struct {
	URI        string `json:"uri"`
	Kind       string `json:"kind"`
	SpaceID    string `json:"spaceId"`
	CanvasID   string `json:"canvasId,omitempty"`
	ObjectID   string `json:"objectId,omitempty"`
	MaterialID string `json:"materialId,omitempty"`
	CourseID   string `json:"courseId,omitempty"`
	LectureID  string `json:"lectureId,omitempty"`
	Path       string `json:"path,omitempty"`
}

// Split escaped segments before unescaping, so encoded slashes remain part
// of a single opaque identity. Never use a URL segment as a filesystem path.
func segments(u *url.URL) (string, string, error) {
	first, rest, _ := strings.Cut(strings.TrimPrefix(u.EscapedPath(), "/"), "/")
	id, err := url.PathUnescape(first)
	if err != nil {
		return "", "", err
	}
	object, err := url.PathUnescape(rest)
	return id, object, err
}

func (g *Graph) Resolve(root *os.Root, raw string) (Destination, error) {
	var out Destination
	var codec LinkCodec
	if err := Read(root, AliasesFile, &codec); err != nil && !errors.Is(err, fs.ErrNotExist) {
		return out, err
	}
	raw = strings.TrimSpace(raw)
	if strings.HasPrefix(raw, "coursive-app://") {
		raw = "coursive://" + strings.TrimPrefix(raw, "coursive-app://")
	}
	link, err := codec.Resolve(raw)
	if err != nil {
		return out, ErrGraph
	}
	u, err := url.Parse(link)
	if err != nil {
		return out, err
	}
	id, obj, err := segments(u)
	if err != nil || !validID(id) {
		return out, ErrGraph
	}
	out.URI = link
	out.Kind = u.Host
	switch u.Host {
	case "term", "card":
		return g.resolveCard(root, u, id, obj)
	case "space":
		out.SpaceID = g.Spaces[id].ID
	case "canvas":
		b, ok := g.Canvases[id]
		if !ok {
			return out, fs.ErrNotExist
		}
		out.SpaceID, out.CanvasID, out.ObjectID = b.SpaceID, id, obj
		if src, ok := g.Source(b); ok {
			out.LectureID = src.LectureID
		}
	case "material":
		m, ok := g.Materials[id]
		if !ok {
			return out, fs.ErrNotExist
		}
		s := g.Spaces[m.SpaceID]
		out.SpaceID, out.MaterialID, out.Path = s.ID, m.ID, s.Dir()+"/"+m.Path
		for _, src := range s.Sources {
			if src.LectureID == "" {
				out.CourseID = src.CourseID
				continue
			}
			b, ok := g.Canvases[src.CanvasID]
			if ok && (strings.HasPrefix(out.Path, b.SourceDir(s)+"/") || codec.Aliases["lecture/"+src.LectureID] == URI("material", id)) {
				out.LectureID, out.CanvasID = src.LectureID, b.ID
			}
		}
	default:
		return out, ErrGraph
	}
	if out.SpaceID == "" {
		return out, fs.ErrNotExist
	}
	for _, src := range g.Spaces[out.SpaceID].Sources {
		if src.LectureID == "" {
			out.CourseID = src.CourseID
			break
		}
	}
	return out, nil
}
