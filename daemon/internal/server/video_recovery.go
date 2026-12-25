package server

import (
	"bufio"
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/sources"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

type videoProgress func(done, total int64)
type recoveryReader struct {
	ctx         context.Context
	input       io.Reader
	done, total int64
	notify      videoProgress
}

func (r *recoveryReader) Read(p []byte) (int, error) {
	if e := r.ctx.Err(); e != nil {
		return 0, e
	}
	n, e := r.input.Read(p)
	r.done += int64(n)
	r.notify(r.done, r.total)
	return n, e
}

func (s *Server) startRecovery(r *http.Request, run func(context.Context, videoProgress) error) (any, error) {
	studyMediaTasks.Lock()
	defer studyMediaTasks.Unlock()
	job, ctx, e := s.newMediaJobLocked(r, 2*time.Hour, "正在连接视频来源")
	if e != nil {
		return nil, e
	}
	job.recovery = true
	s.studyMediaWorkers.Add(1)
	go func() {
		defer s.studyMediaWorkers.Done()
		defer job.cancel()
		e := run(ctx, func(done, total int64) {
			studyMediaTasks.Lock()
			defer studyMediaTasks.Unlock()
			if job.state == "running" {
				job.message = "正在缓存视频"
				job.result = map[string]int64{"done": done, "total": total}
			}
		})
		studyMediaTasks.Lock()
		defer studyMediaTasks.Unlock()
		if job.state != "running" {
			return
		}
		if e != nil {
			job.state = "failed"
			job.message = recoveryFailure(e)
			return
		}
		job.state = "done"
		job.message = ""
		if s.Bus != nil {
			s.Bus.Publish("lecture_changed", map[string]string{"id": job.lecture})
		}
		if s.Data != nil && s.Ctx != nil {
			s.Data.Soon(s.Ctx)
		}
	}()
	return map[string]string{"id": job.id}, nil
}

func recoveryFailure(err error) string {
	var se *sources.Error
	if errors.As(err, &se) {
		switch se.Kind {
		case sources.KindRateLimited:
			if se.RetryAfterSec > 0 {
				return fmt.Sprintf("视频来源暂时限制了访问。请在 %d 秒后重试，或选择本机视频。", se.RetryAfterSec)
			}
			return "视频来源暂时限制了访问。请稍后重试，或选择本机视频。"
		case sources.KindAuthRequired:
			return "请在来源插件中登录后重试，或选择本机视频。"
		}
	}
	return "恢复失败，请检查来源插件、登录状态或选择本机视频"
}

func (s *Server) recoveryStatus(_ http.ResponseWriter, r *http.Request) (any, error) {
	studyMediaTasks.Lock()
	defer studyMediaTasks.Unlock()
	j := studyMediaTasks.jobs[r.PathValue("task")]
	if j == nil || !j.recovery || j.owner != s {
		return nil, apiError{404, "视频恢复任务不存在"}
	}
	if r.Method == "DELETE" && j.state == "running" {
		j.cancel()
		j.state = "cancelled"
	}
	return map[string]any{"state": j.state, "message": j.message, "progress": j.result}, nil
}

func (s *Server) restoreLecture(w http.ResponseWriter, r *http.Request) (any, error) {
	id := r.PathValue("id")
	l, e := s.St.Lecture(r.Context(), id)
	if e != nil {
		return nil, e
	}
	if s.localVideoStream(r, id) != nil {
		return ok(), nil
	}
	if r.URL.Query().Get("upload") == "1" {
		e = s.publishRecording(r.Context(), id, http.MaxBytesReader(w, r.Body, sources.MaxLinkVideoBytes), r.ContentLength, func(int64, int64) {})
		return ok(), e
	}
	return s.startRecovery(r, func(ctx context.Context, notify videoProgress) error {
		if !store.IsLocalCourse(l.CourseID) {
			if s.Jobs == nil {
				return canvas.ErrStudyInvalid
			}
			return s.Jobs.RecoverVideo(ctx, l.CourseID, id, notify)
		}
		return s.fetchRecording(ctx, l.URL, "", "", func(input io.Reader, n int64) error { return s.publishRecording(ctx, id, input, n, notify) })
	})
}

func (s *Server) fetchRecording(ctx context.Context, link, provider, ref string, storeVideo func(io.Reader, int64) error) error {
	if s.Sources == nil || link == "" && ref == "" {
		return canvas.ErrStudyInvalid
	}
	p, m, e := s.Sources.ResolveVideo(ctx, link, provider, ref)
	if e != nil {
		return e
	}
	res, e := p.OpenLink(ctx, m.Video, "")
	if e != nil {
		return e
	}
	defer res.Body.Close()
	if res.ContentLength > sources.MaxLinkVideoBytes {
		return canvas.ErrStudyLimit
	}
	return storeVideo(res.Body, res.ContentLength)
}

func writeRecording(ctx context.Context, out *os.File, src io.Reader, total int64, notify videoProgress) error {
	defer out.Close()
	if total > sources.MaxLinkVideoBytes {
		return canvas.ErrStudyLimit
	}
	if err := ctx.Err(); err != nil {
		return err
	}
	// Some providers return login pages with a 200 status. Never bind one.
	buffered := bufio.NewReader(src)
	header, e := buffered.Peek(12)
	if e != nil {
		return e
	}
	if !bytes.Equal(header[4:8], []byte("ftyp")) && !bytes.HasPrefix(header, []byte{0x1a, 0x45, 0xdf, 0xa3}) {
		return badRequest("无法识别视频格式")
	}
	reader := &recoveryReader{ctx: ctx, input: buffered, total: total, notify: notify}
	n, e := io.Copy(out, io.LimitReader(reader, sources.MaxLinkVideoBytes+1))
	if e != nil {
		return e
	}
	if n == 0 || n > sources.MaxLinkVideoBytes || total >= 0 && n != total {
		return io.ErrUnexpectedEOF
	}
	if e = ctx.Err(); e != nil {
		return e
	}
	if e = out.Sync(); e != nil {
		return e
	}
	return out.Close()
}

func (s *Server) publishRecording(ctx context.Context, id string, src io.Reader, total int64, notify videoProgress) error {
	return s.Lib.Courses.DownloadVideo(ctx, id, courses.LectureVideoMetadata{Stream: "local"}, func(dest string, publish func(string) error) error {
		if _, e := os.Lstat(dest); e == nil {
			return publish(dest)
		} else if !os.IsNotExist(e) {
			return e
		}
		part := dest + ".part"
		f, e := os.OpenFile(part, os.O_CREATE|os.O_WRONLY|os.O_EXCL, 0600)
		if e != nil {
			return e
		}
		if e = writeRecording(ctx, f, src, total, notify); e != nil {
			os.Remove(part)
			return e
		}
		return publish(part)
	})
}

func (s *Server) restoreCard(w http.ResponseWriter, r *http.Request, m canvas.MediaRef, upload bool) (any, error) {
	save := func(ctx context.Context, src io.Reader, n int64, notify videoProgress) error {
		dir := filepath.Join(s.Lib.Root, ".cache", "bound-video")
		if e := os.MkdirAll(dir, 0700); e != nil {
			return e
		}
		file, e := os.CreateTemp(dir, "recover-*.mp4")
		if e != nil {
			return e
		}
		keep := false
		defer func() {
			if !keep {
				os.Remove(file.Name())
			}
		}()
		if e = writeRecording(ctx, file, src, n, notify); e != nil {
			return e
		}
		f, e := os.Open(file.Name())
		if e != nil {
			return e
		}
		fp, e := canvas.FingerprintVideo(ctx, f)
		f.Close()
		if e != nil {
			return e
		}
		ref := m
		if ref.SHA256 != "" && ref.SHA256 != fp.SHA256 {
			return errors.New("视频与原始指纹不匹配")
		}
		ref.SHA256 = fp.SHA256
		count, e := s.Lib.Boards.BindVideos(ctx, []canvas.MediaRef{ref}, file.Name(), 0)
		if e != nil {
			return e
		}
		if count != 1 {
			return canvas.ErrStudyInvalid
		}
		keep = true
		return nil
	}
	if upload {
		return ok(), save(r.Context(), http.MaxBytesReader(w, r.Body, sources.MaxLinkVideoBytes), r.ContentLength, func(int64, int64) {})
	}
	return s.startRecovery(r, func(ctx context.Context, notify videoProgress) error {
		var link, provider, ref string
		switch m.Kind {
		case "provider":
			if l, e := s.St.Lecture(ctx, m.ID); e == nil {
				p, e := s.source(ctx, l.CourseID)
				if e != nil || p.ID != m.Provider || s.Jobs == nil {
					return canvas.ErrStudyInvalid
				}
				return s.Jobs.RecoverVideo(ctx, l.CourseID, l.ID, notify)
			}
			provider, ref = m.Provider, m.ID
		case "public":
			switch m.Provider {
			case "bilibili":
				link = fmt.Sprintf("https://www.bilibili.com/video/%s?p=%d", m.ID, max(1, m.Part))
			case "youtube":
				link = "https://www.youtube.com/watch?v=" + m.ID
			}
		}
		return s.fetchRecording(ctx, link, provider, ref, func(src io.Reader, n int64) error { return save(ctx, src, n, notify) })
	})
}
