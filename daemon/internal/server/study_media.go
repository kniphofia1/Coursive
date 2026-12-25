package server

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"sync"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
)

type studyMediaTask struct {
	recovery                    bool
	notebook                    bool
	owner                       *Server
	lecture, id, state, message string
	result                      any
	review                      *documentReview
	permit                      chan struct{}
	approveAll                  bool
	approvedHost                string
	document                    bool
	cancel                      context.CancelFunc
}

var studyMediaTasks = struct {
	sync.Mutex
	jobs map[string]*studyMediaTask
}{jobs: map[string]*studyMediaTask{}}

func (s *Server) studyMedia(w http.ResponseWriter, r *http.Request) (any, error) {
	var q struct {
		ObjectID   string `json:"object_id"`
		From       int64  `json:"from_ms"`
		To         int64  `json:"to_ms"`
		Frame      bool   `json:"frame"`
		Transcribe bool   `json:"transcribe"`
	}
	if r.Method != "POST" {
		studyMediaTasks.Lock()
		defer studyMediaTasks.Unlock()
		j := studyMediaTasks.jobs[r.PathValue("media")]
		if j == nil || j.owner != s || j.lecture != r.PathValue("id") || j.notebook != canvas.IsStandalone(r.Context(), r.PathValue("id")) {
			return nil, apiError{404, "片段任务不存在，请重试"}
		}
		if r.Method == "DELETE" {
			j.cancel()
			j.state = "cancelled"
		}
		response := map[string]any{"id": j.id, "state": j.state, "message": j.message, "result": j.result}
		if j.state == "running" && j.review != nil {
			response["review"] = *j.review
		}
		return response, nil
	}
	if e := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&q); e != nil || q.ObjectID == "" || q.From < 0 || q.To <= q.From || q.To-q.From > 180000 || q.To > 7*24*3600*1000 {
		return nil, badRequest("请选择不超过 180 秒的视频区间")
	}
	studyMediaTasks.Lock()
	defer studyMediaTasks.Unlock()
	job, ctx, e := s.newMediaJobLocked(r, 150*time.Second, "读取选定的短片段")
	if e != nil {
		return nil, e
	}
	id, cancel := job.id, job.cancel
	s.studyMediaWorkers.Go(func() {
		defer cancel()
		result, e := s.Lib.Boards.PrepareStudyClip(ctx, job.lecture, q.ObjectID, q.From, q.To, q.Frame, q.Transcribe, func(ctx context.Context, f *os.File, temp string) (canvas.StudyMediaClip, error) {
			var out canvas.StudyMediaClip
			from, to := float64(q.From)/1000, float64(q.To)/1000
			var nativeSource string
			if s.Lib.Media != nil {
				staged, err := s.Lib.Media.StageClip(ctx, f, temp)
				if err != nil {
					return out, err
				}
				nativeSource = staged
			}
			frame := func(output string) error {
				if s.Lib.Media != nil {
					return s.Lib.Media.Frame(ctx, nativeSource, output, from)
				}
				return clipFFmpeg(ctx, f, from, "-frames:v", "1", "-vf", "scale=640:-2", "-y", output)
			}
			extract := func(output string) error {
				if s.Lib.Media != nil {
					return s.Lib.Media.Audio(ctx, nativeSource, output, from, to)
				}
				return clipFFmpeg(ctx, f, from, "-t", fmt.Sprintf("%.3f", to-from), "-vn", "-ac", "1", "-ar", "16000", "-y", output)
			}
			if q.Frame {
				if e := frame(filepath.Join(temp, "frame.png")); e == nil {
					out.ImagePath = "frame.png"
				} else if !q.Transcribe {
					return out, e
				}
			}
			if q.Transcribe {
				if s.Jobs == nil || s.Jobs.ASR == nil {
					return out, fmt.Errorf("请配置可用的转录服务")
				}
				_, channels, _ := s.Jobs.ASR.Status()
				ready := false
				for _, c := range channels {
					if c.Enabled {
						ready = true
					}
				}
				if !ready {
					return out, fmt.Errorf("请在设置中启用一个转录服务或本地语音模型")
				}
				audio := filepath.Join(temp, "clip.wav")
				if e := extract(audio); e != nil {
					return out, e
				}
				us, _, e := s.Jobs.ASR.Transcribe(ctx, audio, nil)
				if e != nil {
					return out, fmt.Errorf("片段转录失败，请检查转录服务后重试")
				}
				for _, u := range us {
					out.Text += fmt.Sprintf("[%d–%d ms] %s\n", q.From+u.StartMs, q.From+u.EndMs, u.Text)
				}
			}
			out.Availability = "timestamped_transcript"
			if out.Text == "" {
				out.Availability = "frame_only; transcript unavailable"
			}
			return out, nil
		})
		studyMediaTasks.Lock()
		defer studyMediaTasks.Unlock()
		if ctx.Err() != nil {
			job.state = "cancelled"
			job.message = "片段任务已取消或超时"
		} else if e != nil {
			job.state = "error"
			job.message = e.Error()
		} else {
			job.state = "done"
			job.message = "片段已缓存"
			job.result = result
		}
	})
	return map[string]any{"id": id, "state": "running"}, nil
}

func (s *Server) studyMediaFile(w http.ResponseWriter, r *http.Request) {
	f, e := s.Lib.Boards.StudyVideoSource(r.Context(), r.PathValue("id"), r.PathValue("object"))
	if e != nil {
		http.Error(w, "视频文件不可用", 404)
		return
	}
	defer f.Close()
	st, e := f.Stat()
	if e != nil {
		http.Error(w, "视频文件不可用", 404)
		return
	}
	serveContent(w, r, st.Name(), st.ModTime(), f)
}

func clipFFmpeg(ctx context.Context, f *os.File, from float64, args ...string) error {
	// Windows has no /dev/fd and Go does not support ExtraFiles there.
	// FFmpeg's fd protocol seeks the validated file supplied on standard input.
	input := "/dev/fd/3"
	if runtime.GOOS == "windows" {
		input = "fd:"
	} else if runtime.GOOS == "android" {
		input = "/proc/self/fd/3"
	}

	if _, e := f.Seek(0, 0); e != nil {
		return e
	}
	args = append([]string{"-v", "error", "-ss", fmt.Sprintf("%.3f", from), "-i", input}, args...)
	cmd := exec.CommandContext(ctx, "ffmpeg", args...)
	if runtime.GOOS == "windows" {
		cmd.Stdin = f
	} else {
		cmd.ExtraFiles = []*os.File{f}
	}
	if e := cmd.Run(); e != nil {
		return fmt.Errorf("视频片段提取失败或已取消")
	}
	return nil
}

// WaitStudyMedia waits after the HTTP server has stopped admitting new work.
func (s *Server) WaitStudyMedia() { s.studyMediaWorkers.Wait() }

func (s *Server) newMediaJobLocked(r *http.Request, timeout time.Duration, message string) (*studyMediaTask, context.Context, error) {
	active := 0
	for _, j := range studyMediaTasks.jobs {
		if j.owner == s && j.state == "running" {
			active++
		}
	}
	if active >= 2 {
		return nil, nil, apiError{429, "已有两个任务正在处理"}
	}
	for id, j := range studyMediaTasks.jobs {
		if len(studyMediaTasks.jobs) >= 16 && j.state != "running" {
			delete(studyMediaTasks.jobs, id)
		}
	}
	b := make([]byte, 16)
	if _, e := rand.Read(b); e != nil {
		return nil, nil, e
	}
	id := hex.EncodeToString(b)
	base := s.Ctx
	if base == nil {
		base = context.Background()
	}
	notebook := canvas.IsStandalone(r.Context(), r.PathValue("id"))
	if notebook {
		base = canvas.StandaloneContext(base, r.PathValue("id"))
	}
	ctx, cancel := context.WithTimeout(base, timeout)
	job := &studyMediaTask{notebook: notebook, owner: s, lecture: r.PathValue("id"), id: id, state: "running", message: message, result: canvas.StudyMediaClip{}, cancel: cancel}
	studyMediaTasks.jobs[id] = job
	return job, ctx, nil
}
