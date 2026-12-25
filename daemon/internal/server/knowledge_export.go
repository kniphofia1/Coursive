package server

import (
	"context"
	"encoding/json"
	"log/slog"
	"net/http"
	"path/filepath"
	"time"

	publisher "github.com/walkerkiller/coursive/daemon/internal/export"
)

func (s *Server) export(_ http.ResponseWriter, r *http.Request) (any, error) {
	var in struct {
		Root string `json:"root"`
	}
	if err := decode(r, &in); err != nil {
		return nil, err
	}
	if in.Root == "" || !filepath.IsAbs(in.Root) {
		return nil, badRequest("请提供绝对路径")
	}
	n, err := s.Lib.Exports.ExportSkill(r.Context(), in.Root)
	return map[string]any{"exported": n, "root": in.Root}, err
}

// obsidianTarget reads the saved Obsidian export settings.
func (s *Server) obsidianTarget(ctx context.Context) (vault, folder string, auto bool) {
	kv, err := s.St.Settings(ctx)
	if err != nil {
		return "", "", false
	}
	json.Unmarshal(kv["obsidian.vault"], &vault)
	json.Unmarshal(kv["obsidian.folder"], &folder)
	json.Unmarshal(kv["obsidian.auto"], &auto)
	return vault, folder, auto
}

// knowledgeScope reads what the Obsidian and Notion exports carry
// (setting knowledge.scope). An unreadable value exports everything.
func (s *Server) knowledgeScope(ctx context.Context) publisher.KnowledgeScope {
	var scope publisher.KnowledgeScope
	if kv, err := s.St.Settings(ctx); err == nil {
		json.Unmarshal(kv["knowledge.scope"], &scope)
		json.Unmarshal(kv["obsidian.mermaid"], &scope.ObsidianMermaid)
	}
	return scope
}

// exportObsidian refreshes the Obsidian export, into the vault named in the
// body or else the saved one.
func (s *Server) exportObsidian(_ http.ResponseWriter, r *http.Request) (any, error) {
	var in struct {
		Vault  string `json:"vault"`
		Folder string `json:"folder"`
	}
	if err := decode(r, &in); err != nil {
		return nil, err
	}
	if in.Vault == "" {
		// A manual export is independent of the automatic export toggle.
		in.Vault, in.Folder, _ = s.obsidianTarget(r.Context())
	}
	if _, err := s.Lib.Exports.ObsidianRoot(in.Vault, in.Folder); err != nil {
		return nil, badRequest(err.Error())
	}
	return s.Lib.Exports.ExportObsidian(r.Context(), in.Vault, in.Folder, s.knowledgeScope(r.Context()))
}

// exportObsidianSoon refreshes the Obsidian export shortly after notes
// change, when automatic export is on. Bursts of saves export once; while
// an export runs, further changes queue a single follow-up instead of
// piling up goroutines. Settings are read when the export starts, so
// turning automatic export off or changing the vault takes effect at once.
func (s *Server) exportObsidianSoon() {
	if _, _, auto := s.obsidianTarget(context.Background()); !auto {
		return
	}
	s.obsidianMu.Lock()
	defer s.obsidianMu.Unlock()
	if s.obsidianRunning {
		s.obsidianPending = true
		return
	}
	if s.obsidianTimer != nil {
		s.obsidianTimer.Stop()
	}
	s.obsidianTimer = time.AfterFunc(3*time.Second, func() { s.spawn(s.runObsidianExport) })
}

func (s *Server) runObsidianExport() {
	s.obsidianMu.Lock()
	if s.obsidianRunning {
		s.obsidianPending = true
		s.obsidianMu.Unlock()
		return
	}
	s.obsidianRunning = true
	s.obsidianMu.Unlock()

	ctx, cancel := context.WithTimeout(s.lifetime(), 5*time.Minute)
	if vault, folder, auto := s.obsidianTarget(ctx); auto && vault != "" {
		res, err := s.Lib.Exports.ExportObsidian(ctx, vault, folder, s.knowledgeScope(ctx))
		event := map[string]any{"result": res}
		if err != nil {
			slog.Warn("obsidian export", "err", err)
			event["error"] = err.Error()
		}
		s.Bus.Publish("obsidian_exported", event)
	}
	cancel()

	s.obsidianMu.Lock()
	s.obsidianRunning = false
	again := s.obsidianPending
	s.obsidianPending = false
	s.obsidianMu.Unlock()
	if again {
		s.exportObsidianSoon()
	}
}
