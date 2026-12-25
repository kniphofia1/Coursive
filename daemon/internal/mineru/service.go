package mineru

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"log"
	"net"
	"net/http"
	"os"
	"strings"
	"sync"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

// Use is one parse attempt, kept to show daily usage.
type Use struct {
	At    int64  `json:"at"`
	File  string `json:"file"`
	Pages int    `json:"pages"`
	Mode  string `json:"mode"` // precise | flash
	OK    bool   `json:"ok"`
	Error string `json:"error,omitempty"`
}

type saved struct {
	// Preserve daily totals as individual page requests roll out of Recent.
	EarlierDay   int64   `json:"earlier_day,omitempty"`
	EarlierPages int     `json:"earlier_pages,omitempty"`
	EarlierFiles int     `json:"earlier_files,omitempty"`
	Token        string  `json:"token_sealed,omitempty"`
	Opts         Options `json:"options"`
	Auto         bool    `json:"auto"`
	Uses         []Use   `json:"uses"`
}

// Status is what the settings screen shows. The token itself never leaves
// daemon; only its last characters and expiry do.
type Status struct {
	CredentialFingerprint [32]byte `json:"-"`
	Configured            bool     `json:"configured"`
	Mode                  string   `json:"mode"`
	TokenTail             string   `json:"token_tail,omitempty"`
	TokenExp              int64    `json:"token_exp,omitempty"`
	Options               Options  `json:"options"`
	Auto                  bool     `json:"auto"`
	TodayPages            int      `json:"today_pages"`
	TodayFiles            int      `json:"today_files"`
	DailyPages            int      `json:"daily_pages"`
	MaxBytes              int64    `json:"max_bytes"`
	MaxPages              int      `json:"max_pages"`
	Recent                []Use    `json:"recent"`
}

// Service keeps MinerU settings (token sealed at rest) and usage.
type Service struct {
	mu       sync.Mutex
	path     string
	seal     func(string) (string, error)
	unseal   func(string) (string, error)
	st       saved
	token    string
	loadErr  error
	tokenErr error
	hc       *http.Client
}

func NewService(path string, seal, unseal func(string) (string, error)) *Service {
	s := &Service{path: path, seal: seal, unseal: unseal,
		st: saved{Opts: Options{Model: "vlm", Formula: true, Table: true, Language: "ch"}, Auto: true}}
	if b, err := os.ReadFile(path); err == nil {
		// Decode into a separate value. Unmarshal can partially fill a struct on error.
		candidate := s.st
		next := &candidate
		if json.Unmarshal(b, &next) != nil || next == nil {
			s.loadErr = errors.New("无法读取 MinerU 设置，请修复设置文件后重启")
		} else {
			s.st = candidate
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		s.loadErr = errors.New("无法打开 MinerU 设置，请检查文件权限后重启")
	}
	if s.st.Token != "" {
		if token, err := unseal(s.st.Token); err == nil && token != "" {
			s.token = token
		} else {
			s.tokenErr = errors.New("无法读取 MinerU 凭据，请重新填写或清除令牌")
		}
	}
	tr := http.DefaultTransport.(*http.Transport).Clone()
	tr.DialContext = (&net.Dialer{Timeout: 15 * time.Second}).DialContext
	tr.ResponseHeaderTimeout = 60 * time.Second
	s.hc = &http.Client{Transport: tr, Timeout: 30 * time.Minute}
	return s
}

func (s *Service) saveLocked() error {
	if s.loadErr != nil {
		return s.loadErr
	}
	b, err := json.MarshalIndent(s.st, "", "  ")
	if err != nil {
		return err
	}
	return filecommit.WriteFile(s.path, b, 0600)
}

// tokenExp reads the exp claim when the token is a JWT.
func tokenExp(tok string) int64 {
	parts := strings.Split(tok, ".")
	if len(parts) != 3 {
		return 0
	}
	b, err := base64.RawURLEncoding.DecodeString(strings.TrimRight(parts[1], "="))
	if err != nil {
		return 0
	}
	var c struct {
		Exp int64 `json:"exp"`
	}
	json.Unmarshal(b, &c)
	return c.Exp
}

func (s *Service) Status() Status {
	s.mu.Lock()
	defer s.mu.Unlock()
	st := Status{CredentialFingerprint: sha256.Sum256([]byte(s.token)), Configured: s.token != "", Mode: "flash", Options: s.st.Opts.normalized(), Auto: s.st.Auto && s.loadErr == nil && s.tokenErr == nil,
		DailyPages: DailyPages, MaxBytes: FlashMaxBytes, MaxPages: FlashMaxPages, Recent: []Use{}}
	if s.token != "" {
		st.Mode, st.MaxBytes, st.MaxPages = "precise", MaxBytes, MaxPages
		st.TokenTail = s.token[max(0, len(s.token)-4):]
		st.TokenExp = tokenExp(s.token)
	}
	y, m, d := time.Now().Date()
	start := time.Date(y, m, d, 0, 0, 0, 0, time.Local).Unix()
	if s.st.EarlierDay == start {
		st.TodayPages, st.TodayFiles = s.st.EarlierPages, s.st.EarlierFiles
	}
	for _, u := range s.st.Uses {
		if u.At >= start && u.OK && u.Mode == "precise" {
			st.TodayPages += u.Pages
		}
		if u.At >= start && u.OK {
			st.TodayFiles++
		}
	}
	for i := len(s.st.Uses) - 1; i >= 0 && len(st.Recent) < 20; i-- {
		st.Recent = append(st.Recent, s.st.Uses[i])
	}
	return st
}

// Update changes settings. A nil token keeps the current one; "" clears it.
func (s *Service) Update(token *string, opts *Options, auto *bool) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.loadErr != nil {
		return s.loadErr
	}
	if token == nil && s.tokenErr != nil {
		return s.tokenErr
	}
	before, oldToken := s.st, s.token
	if token != nil {
		t := strings.TrimSpace(strings.TrimPrefix(strings.TrimSpace(*token), "Bearer "))
		if t == "" {
			s.st.Token, s.token = "", ""
		} else {
			sealed, err := s.seal(t)
			if err != nil {
				return err
			}
			s.st.Token, s.token = sealed, t
		}
	}
	if opts != nil {
		s.st.Opts = opts.normalized()
	}
	if auto != nil {
		s.st.Auto = *auto
	}
	if err := s.saveLocked(); err != nil {
		s.st, s.token = before, oldToken
		return errors.New("无法保存 MinerU 设置，请检查磁盘空间和目录权限")
	}
	s.tokenErr = nil
	return nil
}

func (s *Service) AutoParse() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.st.Auto && s.loadErr == nil && s.tokenErr == nil
}

// Test checks the token by asking for a task that does not exist: a valid
// token gets "task not found", an invalid one an auth error.
func (s *Service) Test(ctx context.Context) error {
	s.mu.Lock()
	tok, problem := s.token, errors.Join(s.loadErr, s.tokenErr)
	s.mu.Unlock()
	if problem != nil {
		return problem
	}
	if tok == "" {
		return errors.New("还没有填写 MinerU Token")
	}
	c := &client{hc: s.hc, base: preciseBase, token: tok}
	err := c.call(ctx, http.MethodGet, "/extract/task/00000000-0000-0000-0000-000000000000", nil, nil)
	var me Error
	if err == nil || (errors.As(err, &me) && !Auth(err)) {
		return nil
	}
	return err
}

// ParseDirect parses a file directly initiated by the local user (such as
// lecture courseware parse jobs), pinning current settings and authorizing the
// resolved HTTPS upload destination.
func (s *Service) ParseDirect(ctx context.Context, file, out string, p Progress) (int, string, error) {
	return s.Parse(AuthorizeDirectUpload(ctx, s.Status()), file, out, p)
}

// Parse converts file into out/full.md (plus images for the precise API)
// and returns the page count when known.
func (s *Service) Parse(ctx context.Context, file, out string, p Progress) (int, string, error) {
	s.mu.Lock()
	tok, opts := s.token, s.st.Opts.normalized()
	problem := errors.Join(s.loadErr, s.tokenErr)
	s.mu.Unlock()
	if problem != nil {
		return 0, "", problem
	}
	fi, err := os.Stat(file)
	if err != nil {
		return 0, "", err
	}
	mode := "flash"
	if tok != "" {
		mode = "precise"
	}
	guard, ok := ctx.Value(uploadReviewKey{}).(uploadReview)
	if !ok {
		return 0, mode, errors.New("缺少上传审批")
	}
	if mode != guard.mode || opts != guard.options || guard.credential != sha256.Sum256([]byte(tok)) {
		return 0, mode, errors.New("云服务设置已变更，请重新确认")
	}
	if guard.authorize == nil {
		return 0, mode, errors.New("上传尚未获得同意")
	}
	// A redirect would choose a new endpoint outside the reviewed transaction.
	pinned := *s.hc
	pinned.CheckRedirect = func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }
	httpClient := &pinned
	switch {
	case mode == "precise" && fi.Size() > MaxBytes:
		return 0, mode, Error{Code: "-60005"}
	case mode == "flash" && fi.Size() > FlashMaxBytes:
		return 0, mode, Error{Code: "-30001"}
	}
	os.RemoveAll(out)
	var pages int
	if mode == "precise" {
		pages, err = (&client{hc: httpClient, base: preciseBase, token: tok}).precise(ctx, file, out, opts, p)
	} else {
		pages, err = (&client{hc: httpClient, base: flashBase}).flash(ctx, file, out, opts, p)
	}
	if ctx.Err() != nil {
		return pages, mode, ctx.Err()
	}
	if err == nil && pages == 0 && strings.HasSuffix(strings.ToLower(fi.Name()), ".png") {
		pages = 1
	}
	u := Use{At: time.Now().Unix(), File: fi.Name(), Pages: pages, Mode: mode, OK: err == nil}
	if err != nil {
		u.Error = err.Error()
		os.RemoveAll(out)
	}
	s.mu.Lock()
	s.recordLocked(u)
	saveErr := s.saveLocked()
	s.mu.Unlock()
	if saveErr != nil {
		// A usage write failure must not trigger a second upload of a completed job.
		log.Print("MinerU: 无法保存用量记录，请检查磁盘空间和目录权限")
	}
	return pages, mode, err
}

func (s *Service) recordLocked(u Use) {
	s.st.Uses = append(s.st.Uses, u)
	if n := len(s.st.Uses); n > 200 {
		y, m, d := time.Unix(u.At, 0).Date()
		start := time.Date(y, m, d, 0, 0, 0, 0, time.Local).Unix()
		if s.st.EarlierDay != start {
			s.st.EarlierDay, s.st.EarlierPages, s.st.EarlierFiles = start, 0, 0
		}
		for _, old := range s.st.Uses[:n-200] {
			if old.At >= start && old.OK {
				s.st.EarlierFiles++
				if old.Mode == "precise" {
					s.st.EarlierPages += old.Pages
				}
			}
		}
		s.st.Uses = s.st.Uses[n-200:]
	}
}
