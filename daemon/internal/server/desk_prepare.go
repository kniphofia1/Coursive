package server

import (
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"net/url"
	"os"
	"os/exec"
	"path"
	"path/filepath"
	"reflect"
	"strconv"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/asr"
	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/mineru"
)

type deskPreparation struct {
	Course      string         `json:"course_id,omitempty"`
	Credential  [32]byte       `json:"-"`
	Size        int64          `json:"size"`
	Fingerprint string         `json:"sha256"`
	Provider    string         `json:"provider,omitempty"`
	Destination string         `json:"destination,omitempty"`
	Mode        string         `json:"-"`
	Options     mineru.Options `json:"-"`
}

func (s *Server) deskParser() canvas.MaterialParser {
	if s.bridge.parser != nil {
		return s.bridge.parser
	}
	if s.MinerU != nil {
		return s.MinerU
	}
	return nil
}
func (s *Server) describePreparation(ctx context.Context, q studyTaskInput) (*deskPreparation, error) {
	f, e := s.Lib.Boards.OpenFolderMaterial(ctx, q.Canvas, q.Path)
	if e != nil {
		return nil, materialError(e)
	}
	defer f.Close()
	fi, e := f.Stat()
	if e != nil {
		return nil, e
	}
	v := &deskPreparation{Size: fi.Size()}
	limit := canvas.LocalVideoLimit
	if q.Action == "mineru" {
		parser := s.deskParser()
		if parser == nil {
			return nil, apiError{503, "MinerU 不可用"}
		}
		st := parser.Status()
		summary, e := s.Lib.Boards.CanvasSummaryOf(ctx, q.Canvas)
		if e != nil {
			return nil, e
		}
		if q.Course != "" {
			if e = s.checkCourse(ctx, q.Canvas, q.Course); e != nil {
				return nil, e
			}
			v.Course = q.Course
		} else if len(summary.PackIDs) == 1 {
			v.Course = summary.PackIDs[0]
		}
		v.Provider = "MinerU"
		v.Destination = mineru.UploadRequestEndpoint(st.Mode)
		v.Mode = st.Mode
		v.Options = st.Options
		v.Credential = st.CredentialFingerprint
		limit = st.MaxBytes
		if v.Destination == "" {
			return nil, apiError{409, "未知的云服务目标"}
		}
	}
	if fi.Size() > limit {
		return nil, canvas.ErrStudyLimit
	}
	v.Fingerprint, e = deskFileHash(io.LimitReader(f, limit+1))
	return v, e
}
func (s *Server) checkPreparation(ctx context.Context, q studyTaskInput, approved *deskPreparation) error {
	current, e := s.describePreparation(ctx, q)
	if e != nil {
		return e
	}
	if approved == nil || !reflect.DeepEqual(*current, *approved) {
		return apiError{412, "原件或服务目标已变更，请重新提交"}
	}
	return nil
}

// The folder parser provides an immutable local snapshot. Check its bytes
// against the approval before even asking the provider for an upload ticket.
type reviewedDeskParser struct {
	canvas.MaterialParser
	expected *deskPreparation
}

func (p reviewedDeskParser) Parse(ctx context.Context, file, out string, stage mineru.Progress) (int, string, error) {
	f, e := os.Open(file)
	if e != nil {
		return 0, "", e
	}
	sum, e := deskFileHash(f)
	f.Close()
	if e != nil || sum != p.expected.Fingerprint {
		return 0, "", apiError{412, "待上传副本与同意指纹不符"}
	}
	return p.MaterialParser.Parse(ctx, file, out, stage)
}
func (s *Server) runPreparation(ctx context.Context, a *appAction, q studyTaskInput) (map[string]any, error) {
	if q.Action != "mineru" {
		return s.prepareLocalTranscript(ctx, q, a.Prepare)
	}
	expected := a.Prepare
	var permitted string
	gate := func(ctx context.Context, raw string) error {
		u, e := url.Parse(raw)
		if e != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil || u.Fragment != "" {
			return errors.New("上传目标无效")
		}
		if permitted != "" && permitted != raw {
			return errors.New("上传目标发生变化")
		}
		if permitted == "" {
			s.bridge.mu.Lock()
			if a.State != "pending" || !s.hasPreparationGrant(a) || ctx.Err() != nil {
				s.bridge.mu.Unlock()
				return context.Canceled
			}
			if s.rememberedCloud(expected) {
				permitted = raw
				s.bridge.mu.Unlock()
				return s.checkPreparation(ctx, q, expected)
			}
			a.Phase = "upload"
			a.Challenge = rand.Text()
			// The query authenticates the one-use URL. Present the exact object path;
			// hold the complete signed URL privately and pin it on every retry.
			display := *u
			display.RawQuery = ""
			display.ForceQuery = false
			a.Upload = display.String()
			c := make(chan struct{})
			a.permit = c
			s.publishAction(a)
			s.bridge.mu.Unlock()
			select {
			case <-ctx.Done():
				return ctx.Err()
			case <-c:
			}
			permitted = raw
		}
		s.bridge.mu.Lock()
		live := a.State == "pending" && s.hasPreparationGrant(a)
		s.bridge.mu.Unlock()
		if !live {
			return context.Canceled
		}
		if e := ctx.Err(); e != nil {
			return e
		}
		return s.checkPreparation(ctx, q, expected)
	}
	guarded := mineru.ReviewUpload(ctx, expected.Mode, expected.Options, expected.Credential, gate)
	info, e := s.Lib.Boards.PrepareFolderPDF(guarded, q.Canvas, q.Path, reviewedDeskParser{s.deskParser(), expected})
	if e != nil {
		return nil, e
	}
	s.notifyDeskFolder(q.Canvas)
	return map[string]any{"path": q.Path, "sha256": expected.Fingerprint, "pages": info.Pages, "state": info.State}, nil
}
func (s *Server) prepareLocalTranscript(ctx context.Context, q studyTaskInput, expected *deskPreparation) (map[string]any, error) {
	var engine asr.Engine
	if s.bridge.localSpeech != nil {
		engine = s.bridge.localSpeech
	} else {
		if s.Local == nil {
			return nil, errors.New("请在设置中安装本地语音识别模型")
		}
		_, model, threads := s.localASROptions(ctx)
		rec, e := s.Local.Recognizer(model, threads)
		if e != nil {
			return nil, e
		}
		engine = rec
	}
	dir, e := os.MkdirTemp("", "coursive-desk-asr-")
	if e != nil {
		return nil, e
	}
	defer os.RemoveAll(dir)
	f, e := s.Lib.Boards.OpenFolderMaterial(ctx, q.Canvas, q.Path)
	if e != nil {
		return nil, e
	}
	defer f.Close()
	source := filepath.Join(dir, "material"+path.Ext(q.Path))
	copy, e := os.OpenFile(source, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
	if e != nil {
		return nil, e
	}
	h := sha256.New()
	n, e := io.Copy(io.MultiWriter(copy, h), io.LimitReader(f, expected.Size+1))
	e = errors.Join(e, copy.Close())
	if e != nil {
		return nil, e
	}
	if n != expected.Size || hex.EncodeToString(h.Sum(nil)) != expected.Fingerprint {
		return nil, apiError{412, "本地资料已变更"}
	}
	args := []string{"-nostdin", "-loglevel", "error", "-protocol_whitelist", "file,pipe", "-format_whitelist", "mov,matroska,webm,mp3,wav,ogg,aac,flac"}
	offset := int64(0)
	if len(q.Range) == 2 {
		offset = q.Range[0]
		args = append(args, "-ss", strconv.FormatFloat(float64(offset)/1000, 'f', 3, 64))
	}
	args = append(args, "-i", source)
	if len(q.Range) == 2 {
		args = append(args, "-t", strconv.FormatFloat(float64(q.Range[1]-offset)/1000, 'f', 3, 64))
	}
	audio := filepath.Join(dir, "clip.wav")
	args = append(args, "-vn", "-ac", "1", "-ar", "16000", "-c:a", "pcm_s16le", audio)
	if e = exec.CommandContext(ctx, "ffmpeg", args...).Run(); e != nil {
		return nil, errors.New("无法在本机解码这段音频，请检查 ffmpeg 和选区")
	}
	lines, e := engine.Transcribe(ctx, audio, func(string, float64) {})
	if e != nil {
		return nil, e
	}
	var body strings.Builder
	for i, line := range lines {
		fmt.Fprintf(&body, "%d\n%s --> %s\n%s\n\n", i+1, deskSRT(line.StartMs+offset), deskSRT(line.EndMs+offset), line.Text)
	}
	if body.Len() == 0 {
		return nil, errors.New("所选范围没有识别出语音")
	}
	if e = s.checkPreparation(ctx, q, expected); e != nil {
		return nil, e
	}
	suffix := expected.Fingerprint[:12]
	if len(q.Range) == 2 {
		suffix += fmt.Sprintf("-%d-%d", offset, q.Range[1])
	}
	out := strings.TrimSuffix(q.Path, path.Ext(q.Path)) + ".asr-" + suffix + ".srt"
	item, e := s.Lib.Boards.UploadDeskTranscript(ctx, q.Canvas, out, strings.NewReader(body.String()))
	created := e == nil
	if errors.Is(e, canvas.ErrStudyConflict) {
		saved, readErr := s.Lib.Boards.OpenFolderMaterial(ctx, q.Canvas, out)
		if readErr == nil {
			sum, readErr := deskFileHash(saved)
			saved.Close()
			if readErr == nil && sum == digest([]byte(body.String())) {
				e = nil
			}
		}
	}
	if e != nil {
		return nil, e
	}
	s.notifyDeskFolder(q.Canvas)
	return map[string]any{"path": out, "created": created, "entry_version": item.DeskVersion, "sha256": digest([]byte(body.String())), "source_sha256": expected.Fingerprint, "segments": len(lines), "engine": "sherpa-onnx"}, nil
}
func deskSRT(ms int64) string {
	d := time.Duration(ms) * time.Millisecond
	return fmt.Sprintf("%02d:%02d:%02d,%03d", int64(d/time.Hour), int64(d/time.Minute)%60, int64(d/time.Second)%60, ms%1000)
}
