// Package agent supervises the Node.js Pi SDK agent host and proxies to it.
package agent

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"os/exec"
	"regexp"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

type Status struct {
	State string `json:"state"` // disabled | starting | ready | crashed
	Error string `json:"error,omitempty"`
	Port  int    `json:"port,omitempty"`
}

// bridgeRoute is the host route the daemon's action bridge calls directly.
var bridgeRoute = regexp.MustCompile(`^/+plugins/[^/]+/bridge(/|$)`)

type Supervisor struct {
	Node   string // node binary; change it with Restart once running
	Script string // agent host entry (host.mjs)
	Env    []string
	// Token is the bearer token the host expects (COURSIVE_TOKEN); the
	// daemon's own calls to the host send it.
	Token string

	mu           sync.Mutex
	inkObservers *atomic.Bool // scoped to one host process
	status       Status
	proxy        *httputil.ReverseProxy
	starting     chan struct{}
	logTail      []string
	wake         chan struct{} // Restart signals the run loop
	stopRun      context.CancelFunc
}

func (s *Supervisor) wakeCh() chan struct{} {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.wake == nil {
		s.wake = make(chan struct{}, 1)
	}
	return s.wake
}

// Restart stops the running host, if any, and starts it again with node
// (unchanged when empty). A supervisor waiting for Node.js starts now.
func (s *Supervisor) Restart(node string) {
	wake := s.wakeCh()
	s.mu.Lock()
	if node != "" {
		s.Node = node
	}
	stop := s.stopRun
	s.mu.Unlock()
	select {
	case wake <- struct{}{}:
	default:
	}
	if stop != nil {
		stop()
	}
}

func (s *Supervisor) config() (node, script string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.Node, s.Script
}

func (s *Supervisor) Status() Status {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.status
}

func (s *Supervisor) Logs() []string {
	s.mu.Lock()
	defer s.mu.Unlock()
	return append([]string(nil), s.logTail...)
}

func (s *Supervisor) set(st Status) {
	s.publish(st, nil)
}

func (s *Supervisor) publish(st Status, proxy *httputil.ReverseProxy) {
	s.mu.Lock()
	if s.starting != nil {
		close(s.starting)
		s.starting = nil
	}
	if st.State == "starting" {
		s.starting = make(chan struct{})
	}
	s.status, s.proxy = st, proxy
	s.mu.Unlock()
}

func (s *Supervisor) log(line string) {
	s.mu.Lock()
	s.logTail = append(s.logTail, line)
	if len(s.logTail) > 200 {
		s.logTail = s.logTail[len(s.logTail)-200:]
	}
	s.mu.Unlock()
}

// Run starts the host and restarts it with backoff until ctx ends.
// Run keeps the agent host running until ctx ends, restarting it with a
// growing delay after a crash. Without Node.js or the script it reports
// disabled and waits for Restart.
func (s *Supervisor) Run(ctx context.Context) {
	defer s.set(Status{State: "stopped"})
	wake := s.wakeCh()
	backoff := time.Second
	for ctx.Err() == nil {
		node, script := s.config()
		var why string
		if script == "" {
			why = "找不到助手程序（agent/src/host.mjs）"
		} else if _, err := os.Stat(script); err != nil {
			why = "agent host 不存在: " + script
		} else if node == "" {
			why = "未找到 Node.js"
		}
		if why != "" {
			s.set(Status{State: "disabled", Error: why})
			select {
			case <-ctx.Done():
				return
			case <-wake:
				continue
			}
		}
		select { // a Restart before this start is already served by it
		case <-wake:
		default:
		}
		started := time.Now()
		octx, cancel := context.WithCancel(ctx)
		s.mu.Lock()
		s.stopRun = cancel
		s.mu.Unlock()
		err := s.once(octx, node, script)
		restarting := octx.Err() != nil
		cancel()
		s.mu.Lock()
		s.stopRun = nil
		s.mu.Unlock()
		if ctx.Err() != nil {
			return
		}
		if restarting { // Restart
			backoff = time.Second
			continue
		}
		msg := "agent host 已退出"
		if err != nil {
			msg = err.Error()
		}
		s.set(Status{State: "crashed", Error: msg})
		slog.Warn("agent host exited", "err", err)
		if time.Since(started) > time.Minute {
			backoff = time.Second
		}
		select {
		case <-ctx.Done():
			return
		case <-wake:
			backoff = time.Second
			continue
		case <-time.After(backoff):
		}
		backoff = min(backoff*2, 30*time.Second)
	}
}

func (s *Supervisor) once(ctx context.Context, node, script string) error {
	s.set(Status{State: "starting"})
	cmd := exec.CommandContext(ctx, node, script)
	cmd.Env = append(append(os.Environ(), s.Env...), "COURSIVE_TOKEN="+s.Token)
	cmd.Cancel = func() error { return cmd.Process.Signal(os.Interrupt) }
	cmd.WaitDelay = 5 * time.Second
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	stderr, err := cmd.StderrPipe()
	if err != nil {
		return err
	}
	if err := cmd.Start(); err != nil {
		return err
	}
	var observers atomic.Bool
	s.mu.Lock()
	s.inkObservers = &observers
	s.mu.Unlock()
	defer func() { s.mu.Lock(); s.inkObservers = nil; s.mu.Unlock() }()
	stderrDone := make(chan struct{})
	go func() {
		defer close(stderrDone)
		s.drain(stderr)
	}()
	stdoutDone := make(chan struct{})
	ready := make(chan int, 1)
	go func() {
		defer close(stdoutDone)
		defer close(ready)
		sent := false
		sc := bufio.NewScanner(stdout)
		for sc.Scan() {
			line := sc.Text()
			if line == "AGENT_INK 1" || line == "AGENT_INK 0" {
				observers.Store(line == "AGENT_INK 1")
				continue
			}
			var port int
			if !sent {
				if _, err := fmt.Sscanf(line, "AGENT_READY %d", &port); err == nil {
					sent = true
					ready <- port
					continue
				}
			}
			s.log(line)
		}
	}()
	waitPipes := func(timeout time.Duration) {
		select {
		case <-stderrDone:
		case <-time.After(timeout):
		}
	}
	select {
	case port, ok := <-ready:
		if !ok {
			waitPipes(2 * time.Second)
			err := cmd.Wait()
			<-stderrDone
			return err
		}
		target, _ := url.Parse(fmt.Sprintf("http://127.0.0.1:%d", port))
		p := httputil.NewSingleHostReverseProxy(target)
		p.FlushInterval = -1 // stream SSE immediately
		s.publish(Status{State: "ready", Port: port}, p)
		slog.Info("agent host ready", "port", port)
	case <-ctx.Done():
		cmd.Wait()
		<-stdoutDone
		<-stderrDone
		return ctx.Err()
	case <-time.After(45 * time.Second):
		cmd.Process.Kill()
		cmd.Wait()
		<-stdoutDone
		<-stderrDone
		return fmt.Errorf("agent host 启动超时")
	}
	select {
	case <-stdoutDone:
		waitPipes(2 * time.Second)
	case <-ctx.Done():
	}
	err = cmd.Wait()
	<-stdoutDone
	<-stderrDone
	return err
}

func (s *Supervisor) drain(r io.Reader) {
	sc := bufio.NewScanner(r)
	for sc.Scan() {
		s.log(sc.Text())
	}
}

// ServeHTTP proxies /agent/* to the host.
func (s *Supervisor) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	s.mu.Lock()
	p, st, starting := s.proxy, s.status, s.starting
	s.mu.Unlock()
	if starting != nil && r.Method == http.MethodPost &&
		(r.URL.Path == "/agent/canvas/runs" || r.URL.Path == "/agent/desk/runs") {
		timer := time.NewTimer(15 * time.Second)
		defer timer.Stop()
		select {
		case <-starting:
			s.mu.Lock()
			p, st = s.proxy, s.status
			s.mu.Unlock()
		case <-timer.C:
		case <-r.Context().Done():
			return
		}
		if r.Context().Err() != nil {
			return
		}
	}
	if p == nil {
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusServiceUnavailable)
		fmt.Fprintf(w, `{"error":%q,"state":%q}`, strings.TrimSpace("助手未就绪 "+st.Error), st.State)
		return
	}
	// Preserve escaped slashes inside opaque session and tool identifiers.
	r.URL.RawPath = strings.TrimPrefix(r.URL.EscapedPath(), "/agent")
	r.URL.Path = strings.TrimPrefix(r.URL.Path, "/agent")
	if bridgeRoute.MatchString(r.URL.Path) {
		// Only the daemon's action bridge calls this, after its own checks and,
		// for a write, the user's approval; the app goes through /api/plugin-actions.
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(http.StatusNotFound)
		fmt.Fprint(w, `{"error":"not found"}`)
		return
	}
	p.ServeHTTP(w, r)
}
