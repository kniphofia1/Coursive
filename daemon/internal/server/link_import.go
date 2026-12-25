package server

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/asr"
	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
	"github.com/walkerkiller/coursive/daemon/internal/sources"
)

func (s *Server) linkProviders(_ http.ResponseWriter, _ *http.Request) (any, error) {
	out := []map[string]string{}
	for _, p := range s.Sources.Providers() {
		if p.ImportsLinks() {
			out = append(out, map[string]string{"id": p.ID, "title": p.Title})
		}
	}
	return out, nil
}

func (s *Server) importLink(w http.ResponseWriter, r *http.Request) (any, error) {
	var q struct {
		Provider string `json:"provider"`
		URL      string `json:"url"`
		Cloud    bool   `json:"allow_cloud"`
		Cache    bool   `json:"cache_video"`
	}
	if json.NewDecoder(http.MaxBytesReader(w, r.Body, 8192)).Decode(&q) != nil {
		return nil, badRequest("无法读取链接")
	}
	p, e := s.Sources.Provider(q.Provider)
	if e != nil {
		return nil, e
	}
	ctx, cancel := context.WithTimeout(r.Context(), 30*time.Minute)
	defer cancel()
	m, e := p.ResolveLink(ctx, strings.TrimSpace(q.URL), "")
	if e != nil {
		return nil, e
	}
	t := pluginfabric.Transcript{Provider: p.ID, MediaRef: m.MediaRef}
	t.Cues, e = p.Captions(ctx, m.MediaRef)
	if e != nil {
		return nil, e
	}
	if len(t.Cues) == 0 {
		if m.Audio == nil {
			return nil, badRequest("没有可用字幕或纯音频流")
		}
		t.Cues, e = s.transcribeLink(ctx, p, m.Audio, q.Cloud)
		if e != nil {
			return nil, e
		}
	}
	if !t.Valid() {
		return nil, badRequest("字幕为空、过长或时间轴有误")
	}
	if q.Cache {
		if m.Video == nil {
			return nil, badRequest("来源未提供完整视频，请取消缓存后再试")
		}
		t.VideoDigest, e = p.CacheVideo(ctx, m)
		if e != nil {
			return nil, e
		}
	}
	if current, err := s.Sources.Provider(p.ID); err != nil || current != p {
		return nil, badRequest("来源已停用或变更")
	}
	return map[string]any{"title": m.Title, "transcript": t}, nil
}

func (s *Server) transcribeLink(ctx context.Context, p *sources.Provider, a *sources.Address, cloud bool) ([]pluginfabric.Cue, error) {
	if s.Jobs == nil || s.Jobs.ASR == nil {
		return nil, badRequest("没有字幕，请先配置转写服务")
	}
	pool := s.Jobs.ASR
	// Status returns attempt history as its third value, not a current error.
	_, channels, _ := pool.Status()
	if err := checkLinkASR(channels, cloud); err != nil {
		return nil, err
	}
	dir, e := os.MkdirTemp("", "coursive-link-")
	if e != nil {
		return nil, badRequest("无法准备音频")
	}
	defer os.RemoveAll(dir)
	file, e := os.CreateTemp(dir, "stream-")
	if e != nil {
		return nil, badRequest("无法保存音频")
	}
	e = p.DownloadAudio(ctx, a, file)
	closeErr := file.Close()
	if e != nil {
		return nil, e
	}
	mp3 := filepath.Join(dir, "speech.mp3")
	if closeErr != nil || asr.ExtractAudio(ctx, file.Name(), "", mp3) != nil {
		return nil, badRequest("无法转换音频，请检查音频格式和 FFmpeg")
	}
	run := pool.TranscribeLocal
	if cloud {
		run = pool.Transcribe
	}
	us, _, e := run(ctx, mp3, nil)
	if e != nil {
		return nil, badRequest("无法转写音频，请检查语音模型和转写设置")
	}
	cues := make([]pluginfabric.Cue, 0, len(us))
	for _, u := range us {
		cues = append(cues, pluginfabric.Cue{Start: u.StartMs, End: u.EndMs, Text: u.Text})
	}
	return cues, nil
}

func checkLinkASR(channels []asr.ChannelStatus, cloud bool) error {
	if len(channels) == 0 {
		return apiError{http.StatusServiceUnavailable, "转写服务未初始化，请检查服务状态"}
	}
	var failure string
	for _, c := range channels {
		if !c.Enabled || !cloud && !c.Local {
			continue
		}
		switch c.State {
		case "ready", "busy":
			return nil
		case "cooling":
			failure = "转写渠道出错，正在冷却，请稍后重试"
		case "quota":
			failure = "转写渠道额度已用完，请稍后重试"
		default:
			failure = "转写渠道状态异常，请检查转写设置"
		}
	}
	if failure != "" {
		return apiError{http.StatusServiceUnavailable, failure}
	}
	return badRequest("没有字幕，请启用本地语音模型或允许使用已配置的云端转写")
}

// The player receives only a token-protected local URL. Resolve afresh for
// each seek so short-lived addresses and provider headers stay in the daemon.
func (s *Server) linkStream(w http.ResponseWriter, r *http.Request) {
	q := r.URL.Query()
	p, e := s.Sources.Provider(q.Get("provider"))
	if e != nil {
		writeErr(w, e)
		return
	}
	ref := q.Get("media_ref")
	if !pluginfabric.ValidMediaRef(ref) {
		writeErr(w, badRequest("无效媒体标识"))
		return
	}
	w.Header().Set("Cache-Control", "private, no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	if digest := q.Get("video_sha256"); digest != "" {
		f, e := p.CachedVideo(ref, digest)
		if e != nil {
			writeErr(w, e)
			return
		}
		defer f.Close()
		serveContent(w, r, "video.mp4", time.Time{}, f)
		return
	}
	ctx, cancel := context.WithTimeout(r.Context(), 30*time.Minute)
	defer cancel()
	deadline, _ := ctx.Deadline()
	controller := http.NewResponseController(w)
	if controller.SetWriteDeadline(deadline) == nil {
		defer controller.SetWriteDeadline(time.Time{})
	}
	m, e := p.ResolveLink(ctx, "", ref)
	if e != nil {
		writeErr(w, e)
		return
	}
	a, limit := m.Video, sources.MaxLinkVideoBytes
	if a == nil {
		a, limit = m.Audio, sources.MaxLinkAudioBytes
	}
	res, e := p.OpenLink(ctx, a, r.Header.Get("Range"))
	if e != nil {
		writeErr(w, e)
		return
	}
	serveLinkStream(w, res, limit)
}

func serveLinkStream(w http.ResponseWriter, res *http.Response, limit int64) {
	defer res.Body.Close()
	if res.ContentLength > limit {
		writeErr(w, apiError{http.StatusBadGateway, "媒体流超过大小限制"})
		return
	}
	for _, k := range []string{"Content-Length", "Content-Range", "Accept-Ranges"} {
		if v := res.Header.Get(k); v != "" {
			w.Header().Set(k, v)
		}
	}
	mime := res.Header.Get("Content-Type")
	if !strings.HasPrefix(mime, "audio/") && !strings.HasPrefix(mime, "video/") {
		mime = "application/octet-stream"
	}
	w.Header().Set("Content-Type", mime)
	w.WriteHeader(res.StatusCode)
	io.Copy(w, io.LimitReader(res.Body, limit))
}
