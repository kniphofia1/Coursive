package server

import (
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
)

type bindingRequest struct {
	Action    string `json:"action"`
	Object    string `json:"object_id"`
	Path      string `json:"path"`
	Offset    int64  `json:"offset_ms"`
	Subtitles string `json:"srt"`
}

// Resolve only references already saved on this canvas. No caller-provided
// provider addresses, credentials, local file reads or stream URLs are returned.
func (s *Server) mediaBinding(w http.ResponseWriter, r *http.Request) (any, error) {
	ctx, id := r.Context(), r.PathValue("id")
	var q bindingRequest
	upload := r.URL.Query().Get("upload") == "1"
	if upload {
		q.Action = "match"
		q.Object = r.URL.Query().Get("object_id")
		var err error
		q.Offset, err = strconv.ParseInt(r.URL.Query().Get("offset_ms"), 10, 64)
		if err != nil {
			return nil, badRequest("时间偏移无效")
		}
	} else if err := decode(r, &q); err != nil {
		return nil, err
	}
	boards := s.Lib.Boards
	d, e := boards.StudyCanvas(ctx, id)
	if e != nil {
		return nil, studyError(e)
	}
	var refs []canvas.MediaRef
	var card *canvas.StudyObject
	for i := range d.Objects {
		c := &d.Objects[i]
		if c.MediaRef == nil || !c.MediaRef.Valid() {
			continue
		}
		if q.Object == "" || q.Object == c.ID {
			refs = append(refs, *c.MediaRef)
		}
		if q.Object == c.ID {
			card = c
		}
	}
	if len(refs) == 0 {
		return nil, badRequest("未找到可重连的视频")
	}
	if card != nil && card.Type == "video" && (q.Action == "restore" || upload && r.URL.Query().Get("restore") == "1") {
		return s.restoreCard(w, r, *card.MediaRef, upload)
	}
	if q.Action == "match" {
		// Android content providers are readable only by the app. Stream a
		// private, disposable cache copy instead of importing a second material.
		if upload {
			dir := filepath.Join(s.Lib.Root, ".cache", "bound-video")
			if e = os.MkdirAll(dir, 0700); e != nil {
				return nil, e
			}
			f, e := os.CreateTemp(dir, "picked-*.mp4")
			if e != nil {
				return nil, e
			}
			q.Path = f.Name()
			_, err := io.Copy(f, http.MaxBytesReader(w, r.Body, 8<<30))
			if errors.Join(err, f.Close()) != nil {
				os.Remove(q.Path)
				return nil, badRequest("无法缓存所选视频")
			}
		}
		n, e := boards.BindVideos(ctx, refs, q.Path, q.Offset)
		if upload && (e != nil || n == 0) {
			os.Remove(q.Path)
		}
		if e != nil {
			return nil, badRequest("无法匹配所选视频，请检查文件和访问权限")
		}
		return map[string]int{"matched": n}, nil
	}
	if card == nil {
		return nil, badRequest("请选择视频")
	}
	m := *card.MediaRef
	switch q.Action {
	case "forget":
		return ok(), boards.ForgetVideo(ctx, m)
	case "subtitles":
		t := pluginfabric.Transcript{MediaRef: m.ID}
		if q.Subtitles != "" {
			if len(q.Subtitles) > 2<<20 {
				return nil, studyError(canvas.ErrStudyLimit)
			}
			for _, line := range courses.ParseSRT(q.Subtitles) {
				t.Cues = append(t.Cues, pluginfabric.Cue{Start: line.StartMs, End: line.EndMs, Text: line.Text})
			}
		} else if m.Kind == "provider" && s.Sources != nil {
			p, err := s.Sources.Provider(m.Provider)
			if err == nil && p.SignedIn() {
				if l, e := s.St.Lecture(ctx, m.ID); e == nil {
					if owner, e := s.source(ctx, l.CourseID); e == nil && owner == p {
						rows, e := s.St.Segments(ctx, m.ID, 0, 0)
						if e != nil {
							return nil, e
						}
						for _, row := range rows {
							t.Cues = append(t.Cues, pluginfabric.Cue{Start: row.StartMs, End: row.EndMs, Text: row.Text})
						}
					}
				} else if p.ImportsLinks() {
					t.Provider = m.Provider
					t.Cues, err = p.Captions(ctx, m.ID)
					if err != nil {
						return nil, badRequest("当前来源没有可用的字幕")
					}
				}
			}
		}
		if !t.Valid() {
			return nil, badRequest("未找到可用转写，请选择本机 SRT 字幕")
		}
		return t, nil
	case "resolve":
		if f, offset, e := boards.BoundVideo(ctx, m); e == nil {
			f.Close()
			return map[string]any{"kind": "bound", "offset_ms": offset}, nil
		}
		if card.Path != "" || card.OriginalPath != "" {
			if f, e := boards.StudyVideoSource(ctx, id, card.ID); e == nil {
				f.Close()
				return map[string]string{"kind": "asset"}, nil
			}
		}
		if m.Kind == "provider" && s.Sources != nil {
			if l, e := s.St.Lecture(ctx, m.ID); e == nil {
				if p, e := s.source(ctx, l.CourseID); e == nil && p.ID == m.Provider && p.SignedIn() {
					return map[string]string{"kind": "lecture", "lecture_id": l.ID}, nil
				}
			} else if p, e := s.Sources.Provider(m.Provider); e == nil && p.ImportsLinks() && p.SignedIn() && strings.Contains(m.Provider, "/") {
				return map[string]string{"kind": "link"}, nil
			}
		}
		if m.Kind == "public" {
			return map[string]string{"kind": "public"}, nil
		}
		return map[string]string{"kind": "transcript"}, nil
	}
	return nil, badRequest("无效的视频操作")
}
