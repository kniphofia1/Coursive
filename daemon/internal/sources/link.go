package sources

import (
	"context"
	"errors"
	"net"
	"net/url"
	"slices"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
)

type ResolvedLink struct {
	MediaRef string   `json:"media_ref"`
	Title    string   `json:"title"`
	Audio    *Address `json:"audio,omitempty"`
	Video    *Address `json:"video,omitempty"`
}
type Track struct {
	ID       string `json:"id"`
	Language string `json:"language"`
	Revision string `json:"revision"`
}
type captionCache struct {
	ref   string
	track Track
	at    time.Time
	cues  []pluginfabric.Cue
}

func (p *Provider) ImportsLinks() bool {
	return slices.Contains(p.declaration.Capabilities, CapURLImport)
}

func (p *Provider) approvedHost(raw string) bool {
	u, err := url.Parse(raw)
	if err != nil || u.Scheme != "https" || u.User != nil || u.Hostname() == "" || (u.Port() != "" && u.Port() != "443") || net.ParseIP(u.Hostname()) != nil {
		return false
	}
	host := strings.ToLower(u.Hostname())
	if host == "localhost" || strings.HasSuffix(host, ".localhost") || strings.HasSuffix(host, ".") || strings.Contains(host, ":") {
		return false
	}
	for _, h := range p.declaration.Hosts {
		h = strings.ToLower(h)
		if host == h || (strings.HasPrefix(h, "*.") && strings.HasSuffix(host, h[1:])) {
			return true
		}
	}
	return false
}

// Only the provider chosen by the user receives the link. The second form
// refreshes addresses by stable ID without persisting the original URL.
func (p *Provider) ResolveLink(ctx context.Context, link, ref string) (ResolvedLink, error) {
	var m ResolvedLink
	if !p.ImportsLinks() {
		return m, errorf(KindInvalid, "来源未声明链接导入")
	}
	if err := p.require(ctx, CapURLImport); err != nil {
		return m, err
	}
	params := map[string]string{"media_ref": ref}
	if ref == "" {
		if len(link) == 0 || len(link) > 2048 || (!pluginfabric.ValidMediaRef(link) && !p.approvedHost(link)) {
			return m, errorf(KindInvalid, "无法识别链接或来源域名")
		}
		params = map[string]string{"url": link}
		var out struct {
			Matched bool `json:"matched"`
		}
		if err := p.Call(ctx, "url.match", params, &out); err != nil {
			return m, err
		}
		if !out.Matched {
			return m, errorf(KindInvalid, "无法匹配此链接")
		}
	} else if !pluginfabric.ValidMediaRef(ref) || link != "" {
		return m, errorf(KindInvalid, "无效媒体标识")
	}
	if err := p.Call(ctx, "url.resolve", params, &m); err != nil {
		return m, err
	}
	if !pluginfabric.ValidMediaRef(m.MediaRef) || ref != "" && ref != m.MediaRef || strings.TrimSpace(m.Title) == "" || len(m.Title) > 960 {
		return m, errorf(KindInvalid, "无法确认媒体信息")
	}
	return m, nil
}

// Re-list before every reuse. Only one bounded entry survives per provider,
// and only while the same session, track and content revision are current.
func (p *Provider) Captions(ctx context.Context, ref string) ([]pluginfabric.Cue, error) {
	if !slices.Contains(p.declaration.Capabilities, CapSubtitles) {
		return nil, nil
	}
	has, err := p.offers(ctx, CapSubtitles)
	if err != nil || !has {
		return nil, err
	}
	p.mu.Lock()
	epoch := p.authEpoch
	p.mu.Unlock()
	var list struct {
		Tracks []Track `json:"tracks"`
	}
	if err := p.Call(ctx, "subtitles.list", map[string]string{"media_ref": ref}, &list); err != nil {
		return nil, err
	}
	if len(list.Tracks) == 0 {
		p.mu.Lock()
		p.captions = nil
		p.mu.Unlock()
		return nil, nil
	}
	track := list.Tracks[0]
	for _, t := range list.Tracks {
		if strings.HasPrefix(strings.ToLower(t.Language), "en") {
			track = t
			break
		}
	}
	if track.ID == "" || len(track.ID) > 256 || len(track.Revision) > 256 || len(track.Language) > 64 {
		return nil, errorf(KindInvalid, "无法识别字幕轨道")
	}
	p.mu.Lock()
	hit := p.captions
	current := p.authEpoch == epoch
	p.mu.Unlock()
	if !current {
		return nil, errorf(KindAuthRequired, "来源登录已变更，请重试")
	}
	if hit != nil && track.Revision != "" && hit.track == track && hit.ref == ref && time.Since(hit.at) < 10*time.Minute {
		return slices.Clone(hit.cues), nil
	}
	var out struct {
		Revision string             `json:"revision"`
		Cues     []pluginfabric.Cue `json:"cues"`
	}
	if err := p.Call(ctx, "subtitles.fetch", map[string]string{"media_ref": ref, "track_id": track.ID}, &out); err != nil {
		return nil, err
	}
	if (out.Revision != "" && out.Revision != track.Revision) || !(pluginfabric.Transcript{Provider: p.ID, MediaRef: ref, Cues: out.Cues}).Valid() {
		return nil, errorf(KindInvalid, "字幕已变化或时间轴无效，请重试")
	}
	p.mu.Lock()
	defer p.mu.Unlock()
	if p.authEpoch != epoch {
		return nil, errorf(KindAuthRequired, "来源登录已变更，请重试")
	}
	p.captions = &captionCache{ref, track, time.Now(), slices.Clone(out.Cues)}
	return out.Cues, nil
}

// ResolveVideo limits URL matching to enabled importers for the declared
// origin. Provider references are opaque and never sent to another plugin.
func (r *Registry) ResolveVideo(ctx context.Context, link, provider, ref string) (*Provider, ResolvedLink, error) {
	var failure *Error
	for _, p := range r.Providers() {
		if !p.ImportsLinks() || provider != "" && p.ID != provider || link != "" && !p.approvedHost(link) {
			continue
		}
		if active, e := r.Provider(p.ID); e != nil || active != p {
			continue
		}
		m, e := p.ResolveLink(ctx, link, ref)
		if e == nil && m.Video != nil {
			return p, m, nil
		}
		if ctx.Err() != nil {
			return nil, ResolvedLink{}, ctx.Err()
		}
		// Another approved importer may succeed. Keep the actionable reason
		// if none can supply a complete recording.
		var se *Error
		if failure == nil && errors.As(e, &se) && (se.Kind == KindRateLimited || se.Kind == KindAuthRequired) {
			failure = se
		}
	}
	if failure != nil {
		return nil, ResolvedLink{}, failure
	}
	return nil, ResolvedLink{}, errorf(KindUnavailable, "未找到能提供完整视频的来源，请检查插件或选择本机视频")
}
