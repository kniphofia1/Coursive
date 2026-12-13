package pluginfabric

import (
	"bytes"
	"context"
	"crypto/sha256"
	"errors"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
	"sync"
	"time"
	"unicode/utf8"
)

type Utterance struct {
	Text     string `json:"text"`
	Language string `json:"language,omitempty"`
}

var speechTag = regexp.MustCompile(`^[a-zA-Z]{2,3}(-[a-zA-Z0-9]{2,8}){0,2}$`)

func (u Utterance) Valid() bool {
	return strings.TrimSpace(u.Text) != "" && utf8.RuneCountInString(u.Text) <= 500 && !strings.ContainsAny(u.Text, "\x00") && (u.Language == "" || speechTag.MatchString(u.Language))
}

type SpeechResult struct {
	Status string `json:"status"`
	Audio  []byte `json:"audio,omitempty"`
	Cached bool   `json:"cached,omitempty"`
}
type OfflineVoice func(context.Context, Utterance) ([]byte, error)

// Speech keeps a bounded, process-local clip cache. A deployment can bind
// an installed sherpa-onnx synthesizer without changing the wire protocol.
type Speech struct {
	Neural OfflineVoice
	System OfflineVoice
	mu     sync.Mutex
	clips  map[[32]byte][]byte
	order  [][32]byte
	bytes  int
}

const clipLimit = 4 << 20

func (s *Speech) Speak(ctx context.Context, u Utterance) SpeechResult {
	unavailable := SpeechResult{Status: "unavailable"}
	if !u.Valid() || ctx.Err() != nil {
		return unavailable
	}
	u.Text = strings.TrimSpace(u.Text)
	key := sha256.Sum256([]byte(u.Language + "\x00" + u.Text))
	s.mu.Lock()
	clip := s.clips[key]
	s.mu.Unlock()
	if clip != nil {
		return SpeechResult{Status: "ready", Audio: bytes.Clone(clip), Cached: true}
	}
	ctx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	for _, voice := range []OfflineVoice{s.Neural, s.System} {
		if voice == nil || ctx.Err() != nil {
			continue
		}
		audio, err := voice(ctx, u)
		if err != nil || ctx.Err() != nil || len(audio) < 12 || len(audio) > clipLimit {
			continue
		}
		s.mu.Lock()
		if s.clips == nil {
			s.clips = make(map[[32]byte][]byte)
		}
		if s.clips[key] == nil {
			for len(s.order) >= 64 || s.bytes+len(audio) > 16<<20 {
				old := s.order[0]
				s.order = s.order[1:]
				s.bytes -= len(s.clips[old])
				delete(s.clips, old)
			}
			s.clips[key] = bytes.Clone(audio)
			s.order = append(s.order, key)
			s.bytes += len(audio)
		}
		s.mu.Unlock()
		return SpeechResult{Status: "ready", Audio: audio}
	}
	if runtime.GOOS == "android" || runtime.GOOS == "ios" {
		return SpeechResult{Status: "native"}
	}
	return unavailable
}

func SpeechProvider() Provider {
	return Provider{ID: "core/offline-voice", Service: Service{ID: "speech.speak", Version: "1", Title: "本机离线发音", Owner: BuiltinOwner, Scope: ScopeSelection, Boundary: BoundaryLocal, Cost: Cost{Tier: CostFree}, Availability: Availability{State: StateReady}, Input: Schema{Ref: "coursive/speech.speak.input@1", Fields: []Field{{Name: "text", Type: "string", Required: true}, {Name: "language", Type: "string"}}}, Output: Schema{Ref: "coursive/speech.speak.output@1", Fields: []Field{{Name: "status", Type: "string", Required: true}}}}}
}

// SystemVoice takes text on stdin only. No user-supplied code, executable,
// output path, SSML, or remote voice is accepted.
func SystemVoice(ctx context.Context, u Utterance) ([]byte, error) {
	if !u.Valid() {
		return nil, errors.New("invalid speech request")
	}
	dir, err := os.MkdirTemp("", "coursive-voice-*")
	if err != nil {
		return nil, err
	}
	defer os.RemoveAll(dir)
	path := filepath.Join(dir, "speech.wav")
	var cmd *exec.Cmd
	switch runtime.GOOS {
	case "darwin":
		path = filepath.Join(dir, "speech.aiff")
		args := []string{"-o", path}
		if u.Language != "" {
			out, e := exec.CommandContext(ctx, "/usr/bin/say", "-v", "?").Output()
			if e != nil {
				return nil, e
			}
			lang := strings.ToLower(strings.Split(u.Language, "-")[0]) + "_"
			for _, line := range strings.Split(string(out), "\n") {
				fields := strings.Fields(strings.SplitN(line, "#", 2)[0])
				if len(fields) > 1 && strings.HasPrefix(strings.ToLower(fields[len(fields)-1]), lang) {
					args = append(args, "-v", strings.Join(fields[:len(fields)-1], " "))
					break
				}
			}
			if len(args) == 2 {
				return nil, errors.New("voice unavailable")
			}
		}
		cmd = exec.CommandContext(ctx, "/usr/bin/say", args...)
	case "linux":
		name, err := exec.LookPath("espeak-ng")
		if err != nil {
			name = "espeak"
		}
		args := []string{"--stdin", "-w", path}
		if u.Language != "" {
			args = append(args, "-v", strings.ToLower(u.Language))
		}
		cmd = exec.CommandContext(ctx, name, args...)
	case "windows":
		const script = `Add-Type -AssemblyName System.Speech
$s = New-Object System.Speech.Synthesis.SpeechSynthesizer
[Console]::InputEncoding = [Text.Encoding]::UTF8
if ($env:VOICE_LANG) { $v=$s.GetInstalledVoices() | Where-Object { $_.Enabled -and $_.VoiceInfo.Culture.TwoLetterISOLanguageName -eq $env:VOICE_LANG } | Select-Object -First 1; if (!$v) {exit 1}; $s.SelectVoice($v.VoiceInfo.Name) }
$s.SetOutputToWaveFile($env:VOICE_PATH)
$s.Speak([Console]::In.ReadToEnd())
$s.Dispose()`
		cmd = exec.CommandContext(ctx, "powershell.exe", "-NoProfile", "-NonInteractive", "-Command", script)
		cmd.Env = append(os.Environ(), "VOICE_PATH="+path, "VOICE_LANG="+strings.Split(u.Language, "-")[0])
	default:
		return nil, errors.New("use native app voice")
	}
	cmd.Stdin = strings.NewReader(strings.ReplaceAll(u.Text, "[[", "[ ["))
	if err := cmd.Run(); err != nil {
		return nil, err
	}
	info, err := os.Stat(path)
	if err != nil || info.Size() > clipLimit {
		return nil, errors.New("voice output unavailable")
	}
	return os.ReadFile(path)
}
