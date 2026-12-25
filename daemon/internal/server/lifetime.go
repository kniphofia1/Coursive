package server

import "context"

func (s *Server) spawn(f func()) {
	if s.Launch != nil {
		s.Launch(f)
		return
	}
	go f()
}
func (s *Server) lifetime() context.Context {
	if s.Ctx != nil {
		return s.Ctx
	}
	return context.Background()
}
func (s *Server) StopTimers() {
	s.obsidianMu.Lock()
	defer s.obsidianMu.Unlock()
	if s.obsidianTimer != nil {
		s.obsidianTimer.Stop()
	}
	if s.notionTimer != nil {
		s.notionTimer.Stop()
	}
}
