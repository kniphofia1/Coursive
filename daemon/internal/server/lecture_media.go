package server

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"slices"
	"strconv"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/sources"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

// playStream is a stream as the player gets it: never with headers.
type playStream struct {
	ID       string `json:"id"`
	Kind     string `json:"kind,omitempty"`
	Label    string `json:"label"`
	URL      string `json:"url"`
	Thumb    string `json:"thumb,omitempty"`
	Duration int64  `json:"duration,omitempty"`
}

func (s *Server) media(_ http.ResponseWriter, r *http.Request) (any, error) {
	ctx, id := r.Context(), r.PathValue("id")
	l, err := s.St.Lecture(ctx, id)
	if err != nil {
		return nil, err
	}
	localStream := s.localVideoStream(r, id)
	localResult := func() (any, error) {
		return map[string]any{"streams": []playStream{*localStream}, "duration": l.DurationS,
			"allow_drag": true, "local_path": "", "relayed": false}, nil
	}
	if store.IsLocalCourse(l.CourseID) {
		if localStream == nil {
			source, err := url.Parse(l.URL)
			external := ""
			if err == nil && source.Hostname() != "" && source.User == nil && (source.Scheme == "http" || source.Scheme == "https") {
				external = source.String()
			}
			if external != "" || l.Segments > 0 || slices.Contains(l.Assets, "transcript") {
				return map[string]any{"streams": []playStream{}, "duration": l.DurationS, "transcript_only": true, "source_url": external}, nil
			}
			return nil, apiError{404, "无法播放：本地视频文件不存在，请重新导入"}
		}
		return localResult()
	}
	fallback := func(e error) (any, error) {
		if localStream != nil {
			return localResult()
		}
		if l.Segments > 0 || slices.Contains(l.Assets, "transcript") {
			return map[string]any{"streams": []playStream{}, "duration": l.DurationS, "transcript_only": true}, nil
		}
		return nil, e
	}
	p, err := s.source(ctx, l.CourseID)
	if err != nil || !p.SignedIn() {
		if localStream != nil {
			return localResult()
		}
		if err != nil {
			return fallback(err)
		}
	}
	m, err := p.Media(ctx, l.CourseID, id)
	if err != nil {
		return fallback(err)
	}
	if len(m.Streams) == 0 && (localStream != nil || l.Segments > 0 || slices.Contains(l.Assets, "transcript")) {
		return fallback(nil)
	}
	thumb := ""
	if len(m.Streams) > 0 {
		thumb = m.Streams[0].Thumb
	}
	s.St.SetLectureMedia(ctx, id, m.Duration, thumb)
	local := ""
	if as, err := s.St.Assets(ctx, id); err == nil {
		for _, a := range as {
			if a.Kind == "video" {
				if _, err := os.Stat(s.Lib.Boards.Abs(a.Path)); err == nil {
					local = s.Lib.Boards.Abs(a.Path)
				}
			}
		}
	}
	relay := relayed(m)
	if relay {
		// The streams need headers, which stay in the daemon: the player
		// gets daemon's relay instead (see relayStream).
		s.relayed.put(id, m)
	}
	streams := make([]playStream, len(m.Streams))
	for i, st := range m.Streams {
		streams[i] = playStream{ID: st.ID, Kind: st.Kind, Label: st.Label, URL: st.URL, Thumb: st.Thumb, Duration: st.Duration}
		if relay {
			streams[i].URL = fmt.Sprintf("/api/lectures/%s/streams/%d", id, i)
		}
	}
	return map[string]any{"streams": streams, "duration": m.Duration, "allow_drag": m.Seekable,
		"local_path": local, "relayed": relay}, nil
}

// Downloaded video remains readable after the source signs out. The existing
// authenticated /files endpoint confines it to the library and supports Range.
func (s *Server) localVideoStream(r *http.Request, id string) *playStream {
	assets, err := s.St.Assets(r.Context(), id)
	if err != nil {
		return nil
	}
	root, err := os.OpenRoot(s.Lib.Root)
	if err != nil {
		return nil
	}
	defer root.Close()
	for _, a := range assets {
		if a.Kind != "video" {
			continue
		}
		info, err := root.Stat(a.Path)
		if err != nil || !info.Mode().IsRegular() {
			continue
		}
		parts := strings.Split(filepath.ToSlash(a.Path), "/")
		for i := range parts {
			parts[i] = url.PathEscape(parts[i])
		}
		return &playStream{ID: "local", Label: "本机录像", URL: fmt.Sprintf("http://%s/files/%s?token=%s", r.Host, strings.Join(parts, "/"), s.Token)}
	}
	return nil
}

// slides returns downloaded slides, or the remote list (indexed without
// files) so the player can show slides while streaming.
func (s *Server) slides(_ http.ResponseWriter, r *http.Request) (any, error) {
	ctx, id := r.Context(), r.PathValue("id")
	var sl []store.Slide
	var err error
	if r.URL.Query().Get("local") == "1" {
		sl, err = s.St.Slides(ctx, id)
	} else {
		sl, err = s.lectureSlides(ctx, id)
	}
	if err != nil {
		return nil, err
	}
	type out struct {
		store.Slide
		Abs string `json:"abs,omitempty"`
	}
	res := make([]out, len(sl))
	for i, x := range sl {
		res[i] = out{Slide: x}
		if x.Path != "" {
			res[i].Abs = s.Lib.Boards.Abs(x.Path)
		}
	}
	return res, nil
}

// lectureSlides returns the indexed slides, fetching the remote list (and
// indexing it without files) the first time.
func (s *Server) lectureSlides(ctx context.Context, id string) ([]store.Slide, error) {
	sl, err := s.St.Slides(ctx, id)
	if err != nil {
		return nil, err
	}
	if len(sl) == 0 && !isScheduled(ctx) {
		l, err := s.St.Lecture(ctx, id)
		if err != nil {
			return nil, err
		}
		if store.IsLocalCourse(l.CourseID) {
			return sl, nil
		}
		snaps, err := s.remoteSlides(ctx, l.CourseID, id)
		if err != nil {
			return nil, err
		}
		for i, sn := range snaps {
			sl = append(sl, store.Slide{Idx: i + 1, TSec: sn.TSec, IsKey: sn.Key, RemoteURL: sn.URL})
		}
		if len(sl) > 0 {
			if err := s.St.SeedRemoteSlides(ctx, id, sl); err != nil {
				return nil, err
			}
			return s.St.Slides(ctx, id)
		}
	}
	return sl, nil
}

// remoteSlides lists a lecture's slides from its source and keeps their
// headers in memory for slideImage.
func (s *Server) remoteSlides(ctx context.Context, course, lecture string) ([]sources.Slide, error) {
	p, err := s.source(ctx, course)
	if err != nil {
		return nil, err
	}
	snaps, err := p.Slides(ctx, course, lecture)
	if err != nil {
		return nil, err
	}
	hs := map[string]map[string]string{}
	for _, sn := range snaps {
		if len(sn.Headers) > 0 {
			hs[sn.URL] = sn.Headers
		}
	}
	s.slideHeaders.Store(lecture, hs)
	return snaps, nil
}

// slideHeader returns the headers a remote slide image needs.
func (s *Server) slideHeader(ctx context.Context, lecture, u string) http.Header {
	v, ok := s.slideHeaders.Load(lecture)
	if !ok {
		if l, err := s.St.Lecture(ctx, lecture); err == nil {
			s.remoteSlides(ctx, l.CourseID, lecture)
		}
		// Public slides need no headers. A cache miss maps to a nil header map.
		v, _ = s.slideHeaders.Load(lecture)
	}
	hs, _ := v.(map[string]map[string]string)
	return sources.Address{Headers: hs[u]}.Header()
}

var slideClient = &http.Client{Timeout: 30 * time.Second}

// slideImage serves one slide: the downloaded file, or the source's image
// fetched on the fly (for the assistant and for notes that embed slides).
func (s *Server) slideImage(w http.ResponseWriter, r *http.Request) {
	ctx, id := r.Context(), r.PathValue("id")
	idx, _ := strconv.Atoi(r.PathValue("idx"))
	sl, err := s.lectureSlides(ctx, id)
	if err != nil {
		writeErr(w, err)
		return
	}
	for _, x := range sl {
		if x.Idx != idx {
			continue
		}
		w.Header().Set("Cache-Control", "private, max-age=86400")
		if x.Path != "" {
			if isScheduled(ctx) {
				if s.serveCourseImage(w, r, x.Path) {
					return
				}
			} else if abs := s.Lib.Boards.Abs(x.Path); fileExists(abs) {
				serveFile(w, r, abs)
				return
			}
		}
		if !strings.HasPrefix(x.RemoteURL, "https://") && !strings.HasPrefix(x.RemoteURL, "http://") {
			break
		}
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, x.RemoteURL, nil)
		if err != nil {
			// A signed slide URL can include credentials. Never echo a parse error.
			writeErr(w, apiError{http.StatusBadGateway, "无法获取 PPT 图片"})
			return
		}
		req.Header = s.slideHeader(ctx, id, x.RemoteURL)
		res, err := slideClient.Do(req)
		if err != nil {
			writeErr(w, apiError{http.StatusBadGateway, "无法获取 PPT 图片"})
			return
		}
		defer res.Body.Close()
		if res.StatusCode != http.StatusOK {
			writeErr(w, apiError{http.StatusBadGateway, fmt.Sprintf("无法获取 PPT 图片：HTTP %d", res.StatusCode)})
			return
		}
		if ct := res.Header.Get("Content-Type"); ct != "" {
			w.Header().Set("Content-Type", ct)
		}
		io.Copy(w, io.LimitReader(res.Body, 20<<20))
		return
	}
	writeErr(w, apiError{http.StatusNotFound, "没有这张 PPT"})
}

func fileExists(p string) bool {
	st, err := os.Stat(p)
	return err == nil && !st.IsDir()
}
