package server

import (
	"bytes"
	"crypto/hmac"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"reflect"
	"slices"

	board "github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

// Only the foreground owner changes the policy. Persist it beside the local
// pairing descriptor, outside the transferable course library.
type deskTrustPolicy struct {
	Cloud  map[string]string `json:"cloud,omitempty"`
	Mode   string            `json:"mode"`
	Canvas string            `json:"canvas,omitempty"`
	Course string            `json:"course,omitempty"`
}

type signedDeskPolicy struct {
	Policy json.RawMessage `json:"policy"`
	MAC    []byte          `json:"mac"`
}

func readDeskTrust(path string) (deskTrustPolicy, error) {
	conservative := deskTrustPolicy{Mode: "ask"}
	file, err := os.Open(path)
	if errors.Is(err, os.ErrNotExist) {
		return conservative, nil
	}
	if err != nil {
		return conservative, err
	}
	defer file.Close()
	data, err := io.ReadAll(io.LimitReader(file, 8193))
	if err != nil {
		return conservative, err
	}
	if len(data) > 8192 {
		return conservative, nil
	}
	var envelope signedDeskPolicy
	dec := json.NewDecoder(bytes.NewReader(data))
	dec.DisallowUnknownFields()
	if dec.Decode(&envelope) != nil || len(envelope.MAC) != 32 || dec.Decode(new(any)) != io.EOF {
		return conservative, nil
	}
	mac, err := vault.DeskPolicyMAC(envelope.Policy)
	if err != nil || !hmac.Equal(mac, envelope.MAC) {
		return conservative, nil
	}
	var p deskTrustPolicy
	if json.Unmarshal(envelope.Policy, &p) != nil {
		return conservative, nil
	}
	switch p.Mode {
	case "canvas", "full":
		return p, nil
	}
	return conservative, nil
}

// Caller holds bridge.mu. Publish a new policy only after the atomic write.
func (b *appBridge) saveTrust(p deskTrustPolicy) error {
	data, err := json.Marshal(p)
	if err != nil {
		return err
	}
	mac, err := vault.DeskPolicyMAC(data)
	if err != nil {
		return err
	}
	envelope, err := json.Marshal(signedDeskPolicy{data, mac})
	if err != nil {
		return err
	}
	if len(envelope) > 8192 {
		return board.ErrStudyLimit
	}
	if err = filecommit.WriteFile(b.trustPath, envelope, 0600); err != nil {
		return err
	}
	b.trust = p
	return nil
}

// Caller holds bridge.mu. Both owner revocation entry points invalidate the same authority.
func (s *Server) changeDeskTrust(p deskTrustPolicy) error {
	b := &s.bridge
	if err := b.saveTrust(p); err != nil {
		return err
	}
	s.revokeDeskAuthority()
	b.audit.record("trust_policy", p.Canvas, p.Mode, "")
	return nil
}

func (s *Server) revokeDeskAuthority() {
	b := &s.bridge
	s.clearBridgeGrantsLocked()
	if s.Jobs != nil {
		if err := s.Jobs.RevokeDeskDownloads(s.Ctx); err != nil {
			b.audit.record("revoke_downloads", "", "failed", "下载队列取消失败")
		}
	}
	for _, a := range b.actions {
		if a.State == "pending" {
			a.State = "expired"
			if a.cancel != nil {
				a.cancel()
			}
			s.publishAction(a)
		}
	}
}

// The installed policy and its key can disappear while a session is live.
func (s *Server) refreshDeskPolicy() {
	b := &s.bridge
	if b.trust.Mode == "" || b.trust.Mode == "ask" {
		return
	}
	p, e := readDeskTrust(b.trustPath)
	if e != nil || !reflect.DeepEqual(p, b.trust) {
		b.trust = deskTrustPolicy{Mode: "ask"}
		s.revokeDeskAuthority()
	}
}
func (s *Server) deskTrustSettings(w http.ResponseWriter, r *http.Request) (any, error) {
	b := &s.bridge
	b.mu.Lock()
	defer b.mu.Unlock()
	if !b.enabled {
		return nil, apiError{503, "本机助手连接未启动"}
	}
	s.refreshDeskPolicy()
	canvas := s.focusCanvas(s.activeDesk())
	if b.trust.Canvas != "" {
		canvas = b.trust.Canvas
	}
	var courses []string
	if canvas != "" {
		if summary, err := s.Lib.Boards.CanvasSummaryOf(r.Context(), canvas); err == nil {
			courses = summary.PackIDs
		}
	}
	if r.Method == http.MethodPut {
		var q struct {
			Mode   string `json:"mode"`
			Course string `json:"course,omitempty"`
		}
		if err := deskBody(w, r, &q); err != nil {
			return nil, err
		}
		p := b.trust
		p.Mode = q.Mode
		switch q.Mode {
		case "ask", "full":
			if q.Course != "" {
				return nil, board.ErrStudyInvalid
			}
			if q.Mode == "ask" {
				p = deskTrustPolicy{Mode: "ask"}
			}
		case "canvas":
			if b.trust.Mode == "full" && q.Course == "" && slices.Contains(courses, p.Course) {
				q.Course = p.Course
			}
			if q.Course != "" && !slices.Contains(courses, q.Course) {
				return nil, apiError{403, "课程超出当前画布的范围"}
			}
			p.Canvas, p.Course = canvas, q.Course
		default:
			return nil, board.ErrStudyInvalid
		}
		if err := s.changeDeskTrust(p); err != nil {
			return nil, err
		}
	}
	recent, err := b.audit.entries()
	if err != nil {
		return nil, err
	}
	return map[string]any{"policy": b.trust, "courses": courses, "recent": recent}, nil
}

func (s *Server) loadDeskTrust(file string) error {
	b := &s.bridge
	b.trustPath = filepath.Join(filepath.Dir(file), "external-assistant-trust.json")
	if err := b.audit.open(filepath.Join(filepath.Dir(file), "desk-write-audit.jsonl")); err != nil {
		return err
	}
	policy, err := readDeskTrust(b.trustPath)
	b.trust = policy
	return err
}
