package agent

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/subtle"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"path"
	"strings"
	"sync"
	"time"

	"golang.org/x/net/websocket"
)

// WebTransport carries requests from the Go API to a single app-owned
// WebKit host. Each connection owns its requests. Disconnect never replays them.
type WebTransport struct {
	Origin, Token, HostKey string
	mu                     sync.Mutex
	peer                   *webPeer
}

type webFrame struct {
	ID     string `json:"id,omitempty"`
	Kind   string `json:"kind"`
	Method string `json:"method,omitempty"`
	Path   string `json:"path,omitempty"`
	Body   []byte `json:"body,omitempty"`
	Status int    `json:"status,omitempty"`
	Type   string `json:"type,omitempty"`
	Key    string `json:"key,omitempty"`
}

type webPeer struct {
	conn     *websocket.Conn
	done     chan struct{}
	once     sync.Once
	send     chan webFrame
	mu       sync.Mutex
	requests map[string]*hostResponse
}

type hostResponse struct {
	header         chan webFrame
	chunks         chan []byte
	done           chan struct{}
	once           sync.Once
	err            error
	receivedHeader bool // touched only by the peer reader
}

func (resp *hostResponse) finish(err error) {
	resp.once.Do(func() { resp.err = err; close(resp.done) })
}

func (p *webPeer) stop() {
	p.once.Do(func() { close(p.done); p.conn.Close() })
}

func (p *webPeer) cancel(id string) {
	select {
	case p.send <- webFrame{Kind: "cancel", ID: id}:
	case <-p.done:
	default:
		p.stop()
	}
}

func (t *WebTransport) current() *webPeer {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.peer
}

func (t *WebTransport) Status() Status {
	if t.current() != nil {
		return Status{State: "ready"}
	}
	return Status{State: "starting"}
}

func (t *WebTransport) Logs() []string { return []string{} }
func (t *WebTransport) Restart(string) {
	if p := t.current(); p != nil {
		p.stop()
	}
}
func (t *WebTransport) Run(ctx context.Context) { <-ctx.Done(); t.Restart("") }

func (t *WebTransport) Connect(w http.ResponseWriter, r *http.Request) {
	if r.Header.Get("Origin") != t.Origin || "http://"+r.Host != t.Origin {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	websocket.Handler(t.servePeer).ServeHTTP(w, r)
}

func (t *WebTransport) servePeer(conn *websocket.Conn) {
	conn.MaxPayloadBytes = 2 << 20
	conn.SetReadDeadline(time.Now().Add(5 * time.Second))
	var hello webFrame
	if err := websocket.JSON.Receive(conn, &hello); err != nil || hello.Kind != "ready" || t.HostKey == "" || subtle.ConstantTimeCompare([]byte(hello.Key), []byte(t.HostKey)) != 1 {
		return
	}
	conn.SetReadDeadline(time.Time{})
	p := &webPeer{conn: conn, done: make(chan struct{}), send: make(chan webFrame, 64), requests: make(map[string]*hostResponse)}
	t.mu.Lock()
	old := t.peer
	t.peer = p
	t.mu.Unlock()
	if old != nil {
		old.stop()
	}
	defer func() {
		p.stop()
		t.mu.Lock()
		if t.peer == p {
			t.peer = nil
		}
		t.mu.Unlock()
	}()
	go func() {
		for {
			select {
			case <-p.done:
				return
			case frame := <-p.send:
				conn.SetWriteDeadline(time.Now().Add(10 * time.Second))
				if websocket.JSON.Send(conn, frame) != nil {
					p.stop()
					return
				}
			}
		}
	}()
	for {
		var frame webFrame
		if websocket.JSON.Receive(conn, &frame) != nil {
			return
		}
		p.mu.Lock()
		resp := p.requests[frame.ID]
		p.mu.Unlock()
		if resp == nil {
			continue
		}
		switch frame.Kind {
		case "headers":
			if frame.Status < 200 || frame.Status > 599 || strings.ContainsAny(frame.Type, "\r\n") {
				return
			}
			if resp.receivedHeader {
				return
			}
			resp.receivedHeader = true
			resp.header <- frame
		case "data":
			if !resp.receivedHeader {
				return
			}
			if len(frame.Body) > 65536 {
				return
			}
			select {
			case <-resp.done:
			case resp.chunks <- frame.Body:
			default:
				resp.finish(errors.New("助手响应读取过慢"))
				p.cancel(frame.ID)
			}
		case "end":
			if !resp.receivedHeader {
				resp.finish(ErrNotReady)
			} else {
				resp.finish(io.EOF)
			}
		case "error":
			resp.finish(errors.New("助手请求中断"))
		default:
			return
		}
	}
}

func (t *WebTransport) roundTrip(r *http.Request) (*http.Response, error) {
	p := t.current()
	if p == nil {
		return nil, ErrNotReady
	}
	var body []byte
	if r.Body != nil {
		var err error
		body, err = io.ReadAll(io.LimitReader(r.Body, (16<<20)+1))
		if err != nil {
			return nil, err
		}
		if len(body) > 16<<20 {
			return nil, &HostError{Status: http.StatusRequestEntityTooLarge, Message: "请求过大"}
		}
	}
	id := rand.Text()
	resp := &hostResponse{header: make(chan webFrame, 1), chunks: make(chan []byte, 16), done: make(chan struct{})}
	p.mu.Lock()
	if len(p.requests) >= 64 {
		p.mu.Unlock()
		return nil, &HostError{Status: http.StatusTooManyRequests, Message: "助手正在处理其他请求"}
	}
	p.requests[id] = resp
	p.mu.Unlock()
	cleanup := func() { p.mu.Lock(); delete(p.requests, id); p.mu.Unlock() }
	frame := webFrame{ID: id, Kind: "request", Method: r.Method, Path: r.URL.RequestURI(), Body: body}
	select {
	case p.send <- frame:
	case <-p.done:
		cleanup()
		return nil, ErrNotReady
	case <-r.Context().Done():
		cleanup()
		return nil, r.Context().Err()
	}
	bodyStream := &webBody{response: resp, peer: p, ctx: r.Context(), id: id, cleanup: cleanup}
	var header webFrame
	select {
	case header = <-resp.header:
	case <-resp.done:
		// A short answer can arrive in full before the HTTP goroutine wakes.
		select {
		case header = <-resp.header:
		default:
			cleanup()
			return nil, resp.err
		}
	case <-p.done:
		cleanup()
		return nil, ErrNotReady
	case <-r.Context().Done():
		bodyStream.Close()
		return nil, r.Context().Err()
	}
	h := make(http.Header)
	h.Set("Content-Type", header.Type)
	h.Set("Cache-Control", "no-store")
	return &http.Response{StatusCode: header.Status, Header: h, Body: bodyStream}, nil
}

type webBody struct {
	response *hostResponse
	peer     *webPeer
	ctx      context.Context
	current  bytes.Reader
	id       string
	cleanup  func()
	once     sync.Once
}

func (b *webBody) Read(dst []byte) (int, error) {
	for b.current.Len() == 0 {
		var chunk []byte
		select {
		case chunk = <-b.response.chunks:
		case <-b.response.done:
			select {
			case chunk = <-b.response.chunks:
			default:
				return 0, b.response.err
			}
		case <-b.peer.done:
			return 0, ErrNotReady
		case <-b.ctx.Done():
			return 0, b.ctx.Err()
		}
		b.current.Reset(chunk)
	}
	return b.current.Read(dst)
}
func (b *webBody) Close() error {
	b.once.Do(func() {
		b.cleanup()
		select {
		case <-b.response.done:
		default:
			b.response.finish(context.Canceled)
			b.peer.cancel(b.id)
		}
	})
	return nil
}

func (t *WebTransport) Call(ctx context.Context, method, path string, in, out any) error {
	return callHost(ctx, t.roundTrip, t.Origin, t.Token, method, path, in, out)
}

func (t *WebTransport) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	clone := r.Clone(r.Context())
	clone.URL.Path = strings.TrimPrefix(r.URL.Path, "/agent")
	clone.URL.RawPath = ""
	forwardPath := clone.URL.Path
	if !strings.HasPrefix(forwardPath, "/") || path.Clean(forwardPath) != strings.TrimSuffix(forwardPath, "/") || strings.Contains(forwardPath, "\\") || bridgeRoute.MatchString(forwardPath) {
		http.NotFound(w, r)
		return
	}
	resp, err := t.roundTrip(clone)
	if err != nil {
		status := http.StatusServiceUnavailable
		var hostErr *HostError
		if errors.As(err, &hostErr) {
			status = hostErr.Status
		}
		w.Header().Set("Content-Type", "application/json")
		w.WriteHeader(status)
		json.NewEncoder(w).Encode(map[string]string{"error": err.Error()})
		return
	}
	defer resp.Body.Close()
	w.Header().Set("Content-Type", resp.Header.Get("Content-Type"))
	w.Header().Set("Cache-Control", "no-store")
	w.WriteHeader(resp.StatusCode)
	controller := http.NewResponseController(w)
	flush := func(chunk []byte) error {
		if err := controller.SetWriteDeadline(time.Now().Add(10 * time.Second)); err == nil {
			defer controller.SetWriteDeadline(time.Time{})
		} else if !errors.Is(err, http.ErrNotSupported) {
			return err
		}
		if len(chunk) > 0 {
			if _, err := w.Write(chunk); err != nil {
				return err
			}
		}
		if err := controller.Flush(); !errors.Is(err, http.ErrNotSupported) {
			return err
		}
		return nil
	}
	if flush(nil) != nil {
		return
	}
	buffer := make([]byte, 32<<10)
	for {
		n, err := resp.Body.Read(buffer)
		if n > 0 && flush(buffer[:n]) != nil {
			return
		}
		if err != nil {
			return
		}
	}
}
