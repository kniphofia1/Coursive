package jobs

import (
	"context"
	"errors"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/asr"
	"github.com/walkerkiller/coursive/daemon/internal/dl"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

var ErrTranscriptConflict = errors.New("已有普通转写任务，请先检查任务列表")

type localRecognition func(context.Context, string, asr.Stage) ([]asr.Utterance, string, error)

func (m *Manager) runDeskTranscript(ctx context.Context, j store.Job, p progressFn) error {
	if m.ASR == nil {
		return errors.New("请先配置本地语音识别")
	}
	return m.transcribeOnly(ctx, j, p, m.ASR.TranscribeLocal)
}

func (m *Manager) transcribeOnly(ctx context.Context, j store.Job, p progressFn, recognize localRecognition) (failure error) {
	if _, _, _, err := m.Lib.EnsureLecture(ctx, j.LectureID); err != nil {
		return err
	}
	dir, err := os.MkdirTemp("", "coursive-asr-")
	if err != nil {
		return err
	}
	defer func() { failure = errors.Join(failure, os.RemoveAll(dir)) }()
	audio := filepath.Join(dir, "audio.mp3")
	if src := m.localVideo(ctx, j.LectureID); src != "" {
		if m.Lib.Media != nil {
			audio = filepath.Join(dir, "audio.wav")
			err = m.Lib.Media.Audio(ctx, src, audio, 0, 0)
		} else {
			err = asr.ExtractAudio(ctx, src, "", audio)
		}
	} else {
		if !asr.HasFFmpeg() {
			return errors.New("仅转写需要本地 ffmpeg")
		}
		req, _, _, e := m.streamRequest(ctx, j, "")
		if e != nil {
			return e
		}
		err = extractAudioStream(ctx, m.Eng, req, audio, p)
	}
	if err != nil {
		return err
	}
	rows, engine, err := recognize(ctx, audio, func(stage string, frac float64) {
		p(func(j *store.Job) { j.Stage = "本地识别"; j.Progress = .5 + .48*min(1, max(0, frac)) })
	})
	if err != nil {
		return err
	}
	var segments []store.Segment
	for _, r := range rows {
		if text := strings.TrimSpace(r.Text); text != "" {
			segments = append(segments, store.Segment{Idx: len(segments), StartMs: r.StartMs, EndMs: r.EndMs, Text: text})
		}
	}
	if len(segments) == 0 {
		return errors.New("未识别到语音")
	}
	if ctx.Err() != nil {
		return ctx.Err()
	}
	// Even if the user has enabled deletion after ordinary transcription,
	// this operation never owns or deletes existing media or transcripts.
	return m.Lib.Courses.SaveNewTranscript(ctx, j.LectureID, segments, engine)
}

func extractAudioStream(ctx context.Context, engine *dl.Engine, req dl.Request, audio string, p progressFn) error {
	return engine.StreamMedia(ctx, req, func(src io.Reader) error {
		cmd := exec.CommandContext(ctx, "ffmpeg", "-nostdin", "-v", "error", "-xerror", "-protocol_whitelist", "pipe", "-i", "pipe:0", "-vn", "-map", "0:a:0", "-ar", "16000", "-ac", "1", "-c:a", "libmp3lame", "-q:a", "5", "-n", audio)
		cmd.Stdin = src
		if err := cmd.Run(); err != nil {
			return errors.New("流式音频解码失败，请检查媒体格式和本地 ffmpeg")
		}
		info, err := os.Stat(audio)
		if err != nil || info.Size() == 0 {
			return asr.ErrNoAudio
		}
		return nil
	}, func(n, total int64) {
		p(func(j *store.Job) {
			j.Stage = "流式提取音频"
			j.DoneBytes = n
			j.TotalBytes = total
			if total > 0 {
				j.Progress = .5 * float64(n) / float64(total)
			}
		})
	})
}
