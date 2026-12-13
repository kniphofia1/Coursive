package server

import (
	"net/http"

	"github.com/walkerkiller/coursive/daemon/internal/agent"
	pf "github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
)

func (s *Server) pluginCatalog(_ http.ResponseWriter, r *http.Request) (any, error) {
	return (&agent.Plugins{Agent: s.Agent, Builtins: s.PluginProviders}).Resolved(r.Context())
}

// Only advertise capabilities the daemon can establish locally. Never put
// credentials, endpoints or the contents of the course library in a fact.
func (s *Server) PluginProviders() []pf.Provider {
	ready := pf.Availability{State: pf.StateReady}
	off := pf.Availability{State: pf.StateDisabled, Reason: "本机未配置或未启用"}
	f := pf.BuiltinFacts{LocalASR: off, CloudASR: off, TranscriptSearch: off, CanvasPreview: off}
	if s.Lib != nil {
		f.CanvasPreview = ready
	}
	if s.St != nil {
		f.TranscriptSearch = ready
	}
	if s.Local != nil {
		status := s.Local.Status()
		if status.Supported && status.Engine["installed"] == true {
			for _, m := range status.Models {
				if m.Installed {
					f.LocalASR = ready
					break
				}
			}
		}
	}
	parse := off
	if s.MinerU != nil {
		parse = ready
	}
	return append(pf.BuiltinProviders(f), pf.MinerUProvider(parse), pf.SpeechProvider())
}
