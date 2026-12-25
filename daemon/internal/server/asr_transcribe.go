package server

import (
	"context"
	"encoding/binary"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/asr"
)

// Fixed 16 kHz mono signed 16-bit PCM keeps local dictation independent of
// arbitrary file paths, media containers and remote resource resolution.
type dictationInput struct {
	PCM        []byte `json:"pcm"`
	AllowCloud bool   `json:"allow_cloud"`
}

type dictationPool interface {
	TranscribeLocal(context.Context, string, asr.Stage) ([]asr.Utterance, string, error)
	Transcribe(context.Context, string, asr.Stage) ([]asr.Utterance, string, error)
}

func (s *Server) transcribeVoice(_ http.ResponseWriter, r *http.Request) (any, error) {
	var in dictationInput
	if err := decode(r, &in); err != nil {
		return nil, err
	}
	if s.Jobs == nil || s.Jobs.ASR == nil {
		return nil, apiError{503, "语音服务未启动"}
	}
	pool := s.Jobs.ASR
	_, channels, _ := pool.Status()
	local := false
	for _, c := range channels {
		if c.Local && c.Enabled {
			local = true
		}
	}
	if !local && s.Local != nil {
		for _, m := range s.Local.Status().Models {
			if m.Installed {
				return nil, apiError{409, "请先在设置中启用已安装的本地语音模型"}
			}
		}
	}
	ctx, cancel := context.WithTimeout(r.Context(), 2*time.Minute)
	defer cancel()
	return dictate(ctx, pool, local, in)
}

func dictate(ctx context.Context, pool dictationPool, local bool, in dictationInput) (any, error) {
	n := len(in.PCM)
	if n < 3200 || n > 60*32000 || n%2 != 0 {
		return nil, badRequest("请录制 0.1 至 60 秒的语音")
	}
	run := pool.TranscribeLocal
	if !local {
		if !in.AllowCloud {
			return nil, apiError{412, "尚无本地语音模型。本次使用云端识别需要单独同意。"}
		}
		run = pool.Transcribe
	}
	dir, err := os.MkdirTemp("", "coursive-voice-*")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(dir)
	path := filepath.Join(dir, "voice.wav")
	h := make([]byte, 44, n+44)
	copy(h, "RIFF")
	copy(h[8:], "WAVEfmt ")
	copy(h[36:], "data")
	for at, value := range map[int]int{4: n + 36, 16: 16, 24: 16000, 28: 32000, 40: n} {
		binary.LittleEndian.PutUint32(h[at:], uint32(value))
	}
	h[20], h[22], h[32], h[34] = 1, 1, 2, 16
	if err = os.WriteFile(path, append(h, in.PCM...), 0600); err != nil {
		return nil, err
	}
	lines, _, err := run(ctx, path, func(string, float64) {})
	if err != nil {
		return nil, err
	}
	var words []string
	for _, line := range lines {
		words = append(words, strings.TrimSpace(line.Text))
	}
	return map[string]any{"text": strings.Join(words, " "), "local": local}, nil
}
