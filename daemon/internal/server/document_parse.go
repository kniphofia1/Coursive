package server

import (
	"context"
	"crypto/rand"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"

	"github.com/walkerkiller/coursive/daemon/internal/mineru"
	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
)

type documentReview struct {
	Challenge   string `json:"challenge"`
	Mode        string `json:"mode"`
	Destination string `json:"destination"`
	Page        int    `json:"page"`
	Bytes       int    `json:"bytes"`
}

type parsedPage struct {
	Page     int    `json:"page"`
	Markdown string `json:"markdown"`
}

func (s *Server) startDocumentParse(w http.ResponseWriter, r *http.Request) (any, error) {
	var origin canvas.PDFOrigin
	if err := json.NewDecoder(http.MaxBytesReader(w, r.Body, 4096)).Decode(&origin); err != nil {
		return nil, badRequest("请选择有效的页码范围")
	}
	mode := ""
	if parser := s.deskParser(); parser != nil {
		mode = parser.Status().Mode
	}
	if err := origin.CheckParseRange(mode); err != nil {
		if errors.Is(err, canvas.ErrStudyLimit) {
			return nil, badRequest("超过单次解析页数上限，请缩小范围")
		}
		return nil, badRequest("请选择有效的页码范围")
	}
	studyMediaTasks.Lock()
	defer studyMediaTasks.Unlock()
	for _, j := range studyMediaTasks.jobs {
		if j.owner == s && j.document && j.state == "running" {
			return nil, apiError{429, "请等待当前文档解析完成"}
		}
	}
	j, ctx, e := s.newMediaJobLocked(r, 30*time.Minute, "正在读取选定页面")
	if e != nil {
		return nil, e
	}
	j.document = true
	j.result = nil
	s.studyMediaWorkers.Go(func() {
		defer j.cancel()
		pages, e := s.parseDocument(ctx, j, origin)
		studyMediaTasks.Lock()
		defer studyMediaTasks.Unlock()
		switch {
		case ctx.Err() != nil:
			j.state, j.message = "cancelled", "解析已取消或超时"
		case e != nil:
			j.state, j.message = "error", e.Error()
		default:
			j.state, j.message = "done", "解析完成"
			j.result = map[string]any{"origin_anchor": origin, "pages": pages}
		}
	})
	return map[string]any{"id": j.id, "state": "running"}, nil
}

func (s *Server) approveDocumentParse(w http.ResponseWriter, r *http.Request) (any, error) {
	var q struct {
		Challenge string `json:"challenge"`
		AllPages  bool   `json:"all_pages"`
	}
	if json.NewDecoder(http.MaxBytesReader(w, r.Body, 1024)).Decode(&q) != nil || q.Challenge == "" {
		return nil, badRequest("缺少授权")
	}
	studyMediaTasks.Lock()
	defer studyMediaTasks.Unlock()
	j := studyMediaTasks.jobs[r.PathValue("media")]
	if j == nil || j.owner != s || j.lecture != r.PathValue("id") || j.notebook != canvas.IsStandalone(r.Context(), j.lecture) || j.state != "running" || j.review == nil || j.review.Challenge != q.Challenge {
		return nil, apiError{409, "此授权已过期"}
	}
	if q.AllPages {
		j.approveAll = true
		if j.review.Bytes > 0 {
			if u, e := url.Parse(j.review.Destination); e == nil {
				j.approvedHost = strings.ToLower(u.Hostname())
			}
		}
	}
	close(j.permit)
	j.review = nil
	return map[string]bool{"approved": true}, nil
}

func (j *studyMediaTask) approve(ctx context.Context, mode, destination string, page, n int) error {
	if ctx.Err() != nil {
		return ctx.Err()
	}
	u, e := url.Parse(destination)
	if e != nil || u.Scheme != "https" || u.Hostname() == "" || u.User != nil || u.Fragment != "" {
		return errors.New("上传目标无效")
	}
	host := strings.ToLower(u.Hostname())
	u.RawQuery, u.ForceQuery = "", false
	studyMediaTasks.Lock()
	if j.approveAll && n > 0 {
		if j.approvedHost == "" {
			j.approvedHost = host
			studyMediaTasks.Unlock()
			return ctx.Err()
		}
		if j.approvedHost == host {
			studyMediaTasks.Unlock()
			return ctx.Err()
		}
	}
	permit := make(chan struct{})
	j.review = &documentReview{rand.Text(), mode, u.String(), page, n}
	j.permit = permit
	studyMediaTasks.Unlock()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-permit:
		return ctx.Err()
	}
}

func (s *Server) parseDocument(ctx context.Context, j *studyMediaTask, a canvas.PDFOrigin) ([]parsedPage, error) {
	parser := s.deskParser()
	cloud := pluginfabric.Availability{State: pluginfabric.StateDisabled}
	var status mineru.Status
	if parser != nil {
		status = parser.Status()
		cloud.State = pluginfabric.StateReady
		if status.Mode == "precise" && status.DailyPages > 0 && status.TodayPages+(a.Last-a.First+1) > status.DailyPages {
			cloud.State = pluginfabric.StateDisabled
			cloud.Reason = "超出今日解析页数"
		}
	}
	if err := a.CheckParseRange(status.Mode); err != nil {
		return nil, err
	}
	var pages []parsedPage
	total := 0
	approved := false
	failed := map[string]bool{}
	err := s.Lib.Boards.WithPDFPages(ctx, j.lecture, a, status.Mode, func(page int, data []byte) error {
		progress := func(stage string, _ float64) {
			studyMediaTasks.Lock()
			j.message = fmt.Sprintf("%d / %d · %s", page-a.First+1, a.Last-a.First+1, stage)
			studyMediaTasks.Unlock()
		}
		var md string
		for {
			if ctx.Err() != nil {
				return ctx.Err()
			}
			var locals []pluginfabric.LocalDocumentParser
			if s.DocumentParsers != nil {
				locals = s.DocumentParsers(ctx)
			}
			eligible := make([]pluginfabric.LocalDocumentParser, 0, len(locals))
			for _, l := range locals {
				if !failed[l.Provider.ID] {
					eligible = append(eligible, l)
				}
			}
			res, local, e := pluginfabric.New().ResolveDocumentParser(eligible, cloud)
			if e != nil {
				return e
			}
			progress(res.Service.Title, 0)
			if local != nil {
				md, e = local.Parse(ctx, page, append([]byte(nil), data...))
				if e != nil || strings.TrimSpace(md) == "" {
					failed[res.Provider] = true
					continue
				}
			} else {
				if !approved {
					if e = j.approve(ctx, status.Mode, mineru.UploadRequestEndpoint(status.Mode), page, 0); e != nil {
						return e
					}
					approved = true
				}
				md, e = parseCloudPage(ctx, j, parser, status, page, data, progress)
				if e != nil {
					return e
				}
			}
			break
		}
		total += len(md) + 64
		if total > 800000 || !utf8.ValidString(md) || strings.TrimSpace(md) == "" {
			return errors.New("未取得有效文字或内容过长，请缩小页码范围")
		}
		pages = append(pages, parsedPage{page, md})
		return nil
	})
	return pages, err
}

func parseCloudPage(ctx context.Context, j *studyMediaTask, parser canvas.MaterialParser, status mineru.Status, page int, data []byte, progress mineru.Progress) (string, error) {
	if status.MaxBytes > 0 && int64(len(data)) > status.MaxBytes {
		return "", canvas.ErrStudyLimit
	}
	if status.Mode == "precise" && status.DailyPages > 0 && parser.Status().TodayPages >= status.DailyPages {
		return "", errors.New("超出今日解析页数")
	}
	dir, e := os.MkdirTemp("", "coursive-ocr-")
	if e != nil {
		return "", e
	}
	defer os.RemoveAll(dir)
	file, out := filepath.Join(dir, "page.png"), filepath.Join(dir, "result")
	if e = os.WriteFile(file, data, 0600); e != nil {
		return "", e
	}
	var accepted string
	ctx = mineru.ReviewUpload(ctx, status.Mode, status.Options, status.CredentialFingerprint, func(ctx context.Context, dst string) error {
		if accepted != "" && accepted != dst {
			return errors.New("上传地址已变更")
		}
		if accepted == "" {
			if e := j.approve(ctx, status.Mode, dst, page, len(data)); e != nil {
				return e
			}
			accepted = dst
		}
		now := parser.Status()
		if now.Mode != status.Mode || now.Options != status.Options || now.CredentialFingerprint != status.CredentialFingerprint {
			return errors.New("解析设置已变更")
		}
		return ctx.Err()
	})
	if _, _, e = parser.Parse(ctx, file, out, progress); e != nil || accepted == "" {
		return "", errors.New("MinerU 解析未完成，请检查设置或重试")
	}
	f, e := os.Open(filepath.Join(out, "full.md"))
	if e != nil {
		return "", errors.New("未收到 Markdown")
	}
	defer f.Close()
	b, e := io.ReadAll(io.LimitReader(f, 800001))
	return string(b), e
}
