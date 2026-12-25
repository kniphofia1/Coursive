package server

import (
	"net/http"
	"os"
)

func (s *Server) resolveLink(_ http.ResponseWriter, r *http.Request) (any, error) {
	link := r.URL.Query().Get("uri")
	if link == "" || len(link) > 16384 {
		return nil, badRequest("链接无效")
	}
	root, e := os.OpenRoot(s.Lib.Root)
	if e != nil {
		return nil, e
	}
	defer root.Close()
	result, e := s.Lib.Native.Snapshot().Resolve(root, link)
	if e != nil {
		return nil, apiError{404, "找不到链接对应的资料"}
	}
	return result, nil
}
func (s *Server) materialFile(w http.ResponseWriter, r *http.Request) {
	g := s.Lib.Native.Snapshot()
	m, ok := g.Materials[r.PathValue("id")]
	if !ok {
		http.NotFound(w, r)
		return
	}
	space := g.Spaces[m.SpaceID]
	f, handled, e := s.Lib.Boards.OpenSpaceFile(space.Dir() + "/" + m.Path)
	if !handled || e != nil {
		http.NotFound(w, r)
		return
	}
	defer f.Close()
	info, e := f.Stat()
	if e != nil || !info.Mode().IsRegular() {
		http.NotFound(w, r)
		return
	}
	serveContent(w, r, info.Name(), info.ModTime(), f)
}
