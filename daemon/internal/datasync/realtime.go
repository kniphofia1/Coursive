package datasync

import (
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/cloudsync"
	"github.com/walkerkiller/coursive/daemon/internal/devicelink"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

const port = devicelink.Port

// localAddress is where this computer, or a tablet on its USB cable, reaches
// the library that it shares.
func (h *replicaHost) localAddress() string { return "https://127.0.0.1:" + h.link.Port() + "/" }

type invite struct {
	URL  string `json:"url"`
	Pin  string `json:"tls_pin"`
	Code string `json:"code"`
}

// replicaHost serves the clients that share one token. They reach it through
// the same port as paired devices.
type replicaHost struct {
	link       *devicelink.Node
	root       *os.Root
	token, pin string
	mu         sync.Mutex
	codes      map[string]time.Time
	handOut    func() // The token is about to leave this computer.
}

func (h *replicaHost) offer(addr string) string {
	h.mu.Lock()
	defer h.mu.Unlock()
	for k, t := range h.codes {
		if time.Now().After(t) {
			delete(h.codes, k)
		}
	}
	code := rand.Text()
	h.codes[code] = time.Now().Add(5 * time.Minute)
	raw, _ := json.Marshal(invite{addr, h.pin, code})
	return string(raw)
}

func (h *replicaHost) redeem(w http.ResponseWriter, r *http.Request) {
	h.mu.Lock()
	defer h.mu.Unlock()
	for k, t := range h.codes {
		if subtle.ConstantTimeCompare([]byte(r.Header.Get("Authorization")), []byte("Bearer "+k)) == 1 && time.Now().Before(t) {
			delete(h.codes, k)
			w.Header().Set("Cache-Control", "no-store")
			h.handOut()
			io.WriteString(w, h.token)
			return
		}
	}
	w.WriteHeader(403)
}

func redeem(ctx context.Context, in *Settings) error {
	var ticket invite
	invalid := errors.New("配对码无效或已过期，请重新生成")
	if json.Unmarshal([]byte(in.Pair), &ticket) != nil || ticket.Code == "" {
		return invalid
	}
	u, e := url.Parse(ticket.URL)
	endpoint, err := registerEndpoint(u)
	if e != nil || err != nil || u.Scheme != "https" || u.EscapedPath() != "/" || strings.Contains(ticket.URL, "#") {
		return invalid
	}
	transport, e := cloudsync.Pinned(ticket.Pin)
	if e != nil {
		return e
	}
	defer transport.CloseIdleConnections()
	base := endpoint.Value()
	target := url.URL{Scheme: "https", Host: base.Host, Path: "/pair"}
	req, e := http.NewRequestWithContext(ctx, "POST", target.String(), nil)
	if e != nil {
		return invalid
	}
	req.Header.Set("Authorization", "Bearer "+ticket.Code)
	resp, e := transport.RoundTrip(req)
	if e != nil {
		return e
	}
	defer resp.Body.Close()
	b, e := io.ReadAll(io.LimitReader(resp.Body, 256))
	if e != nil || resp.StatusCode != 200 || len(b) < 32 || len(b) >= 256 {
		return invalid
	}
	in.Pass = new(string(b))
	in.URL = base.String()
	in.User = "owner"
	in.Folder = "Coursive"
	in.TLSPin = ticket.Pin
	in.Auto = true
	return nil
}

func (s *Service) listen(token string) (*replicaHost, error) {
	if s.host != nil {
		return s.host, nil
	}
	if s.Link == nil {
		return nil, errors.New("实时主机不可用")
	}
	h := &replicaHost{link: s.Link, root: s.Link.Root(), token: token, pin: s.Link.ID(), codes: map[string]time.Time{}, handOut: s.tokenUse().handOut}
	mux := http.NewServeMux()
	mux.HandleFunc("POST /pair", h.redeem)
	replica := &cloudsync.Handler{Root: h.root, Token: token}
	mux.Handle("/", s.noteToken(token, s.DeviceID(), replica))
	// A paired device proves itself with its certificate and never sees the token.
	linked := http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// A client that arrives before this computer has published its own
		// library would make the client's library the shared one.
		if _, err := h.root.Stat(sum([]byte("owner\x00Coursive")) + "/library.json"); err != nil {
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		if s.tokenUse().paired(clientOf(r)) {
			s.publish("devices_changed", nil)
		}
		r.Header.Set("Authorization", "Bearer "+token)
		replica.ServeHTTP(w, r)
	})
	if e := s.Link.Serve(linked, mux); e != nil {
		return nil, e
	}
	s.host = h
	return h, nil
}

func (s *Service) StopHost() {
	s.hostMu.Lock()
	defer s.hostMu.Unlock()
	s.stopHost()
}
func (s *Service) stopHost() {
	if h := s.host; h != nil {
		_ = h.link.Serve(nil, nil)
		s.host = nil
	}
}
func (s *Service) ResumeHost() error {
	s.hostMu.Lock()
	defer s.hostMu.Unlock()
	s.mu.Lock()
	s.loadLocked()
	c := s.cfg
	s.mu.Unlock()
	if !c.Embedded {
		return nil
	}
	token, e := s.Unseal(c.Pass)
	if e != nil {
		return e
	}
	if len(token) < 32 {
		return errStoredPassword
	}
	h, e := s.listen(token)
	if e != nil {
		return e
	}
	if h.pin != c.TLSPin {
		s.stopHost()
		return errStoredPassword
	}
	return nil
}

var errOtherConnection = errors.New("此设备已连接其他同步方式。请先断开当前连接，再开启实时主机。")

// HostReplica makes this computer the one that other devices sync with.
func (s *Service) HostReplica(ctx context.Context) error {
	_, err := s.startReplica(ctx)
	return err
}

func (s *Service) startReplica(ctx context.Context) (*replicaHost, error) {
	if runtime.GOOS != "darwin" && runtime.GOOS != "windows" && runtime.GOOS != "linux" {
		return nil, errors.New("请在桌面端开启同步主机")
	}
	// Hosting replaces the connection. Only the learner may drop another one.
	if st := s.Status(); st.Configured && !st.Embedded {
		return nil, errOtherConnection
	}
	s.hostMu.Lock()
	defer s.hostMu.Unlock()
	h, e := s.listen(rand.Text() + rand.Text())
	if e != nil {
		return nil, e
	}
	if !s.Status().Embedded {
		_, e = s.Configure(ctx, Settings{Kind: "cloud", URL: h.localAddress(), User: "owner", Folder: "Coursive", Pass: &h.token, TLSPin: h.pin, Auto: true, embedded: true})
		if e != nil {
			s.stopHost()
			return nil, e
		}
		s.tokenUse().reset()
	}
	return h, nil
}

// Only expiring, single-use invites reach the settings surface.
func (s *Service) Host(ctx context.Context, usb bool) ([]string, error) {
	h, e := s.startReplica(ctx)
	if e != nil {
		return nil, e
	}
	if usb {
		if e = ReverseUSB(ctx); e != nil {
			return nil, e
		}
		return []string{h.offer(h.localAddress())}, nil
	}
	var out []string
	addresses, e := net.InterfaceAddrs()
	if e != nil {
		return nil, e
	}
	for _, addr := range addresses {
		ip, _, e := net.ParseCIDR(addr.String())
		if e == nil && ip.To4() != nil && !ip.IsLoopback() && ip.IsGlobalUnicast() {
			out = append(out, h.offer("https://"+net.JoinHostPort(ip.String(), port)+"/"))
		}
	}
	if len(out) == 0 {
		return nil, errors.New("未找到局域网地址，请使用 USB 直连")
	}
	return out, nil
}

// ReverseUSB lets a tablet on a USB cable reach this computer through its own
// loopback address.
func ReverseUSB(ctx context.Context) error {
	adb, e := findADB()
	if e != nil {
		return e
	}
	if exec.CommandContext(ctx, adb, "-d", "reverse", "tcp:"+port, "tcp:"+port).Run() != nil {
		return errors.New("请连接一台已授权 USB 调试的平板")
	}
	return nil
}

func findADB() (string, error) {
	if p, e := exec.LookPath("adb"); e == nil {
		return p, nil
	}
	home, _ := os.UserHomeDir()
	name := "adb"
	if runtime.GOOS == "windows" {
		name += ".exe"
	}
	for _, sdk := range []string{os.Getenv("ANDROID_HOME"), os.Getenv("ANDROID_SDK_ROOT"), filepath.Join(home, "Library", "Android", "sdk"), filepath.Join(home, ".cache", "fdtj-tools", "android-sdk"), filepath.Join(home, "AppData", "Local", "Android", "Sdk")} {
		if !filepath.IsAbs(sdk) {
			continue
		}
		if p, e := exec.LookPath(filepath.Join(sdk, "platform-tools", name)); e == nil {
			return p, nil
		}
	}
	return "", errors.New("未找到 Android SDK 平台工具 adb")
}

// Publish a verified APFS clone at its digest only after reading it back.
// No mutable working inode is ever shared with an immutable object.
func (s *Service) cloneObject(ctx context.Context, file File, hash string) bool {
	if runtime.GOOS != "darwin" || file.Size < 64*1024 {
		return false
	}
	s.hostMu.Lock()
	defer s.hostMu.Unlock()
	h := s.host
	if h == nil || !strings.HasPrefix(file.Path, "library/") {
		return false
	}
	src, e := os.OpenRoot(s.Roots.Library)
	if e != nil {
		return false
	}
	defer src.Close()
	if !vault.CanClone(src, h.root) {
		return false
	}
	prefix := sum([]byte("owner\x00Coursive")) + "/objects/"
	temp := prefix + ".stage-" + rand.Text()
	defer h.root.Remove(temp)
	if vault.Stage(ctx, src, strings.TrimPrefix(file.Path, "library/"), h.root, temp, true) != nil {
		return false
	}
	got, n, e := vault.Digest(ctx, h.root, temp)
	return e == nil && got == hash && n == file.Size && filecommit.MoveNew(h.root, temp, prefix+hash) == nil
}
