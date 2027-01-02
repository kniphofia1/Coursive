package relay

import (
	"context"
	"encoding/json"
	"errors"
	"math/rand/v2"
	"net"
	"net/http"
	"net/url"
	"sync"
	"time"
	"unique"

	"github.com/coder/websocket"
)

// client reaches the relay through a configured proxy, like other downloads.
// It follows no redirect, because that could hand a secret to another host.
var client = &http.Client{
	Transport: &http.Transport{
		Proxy:               http.ProxyFromEnvironment,
		DialContext:         (&net.Dialer{Timeout: meetLimit, KeepAlive: 15 * time.Second}).DialContext,
		TLSHandshakeTimeout: meetLimit,
	},
	CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
}

// Keep the configured relay separate from room names and meeting IDs
// received over the wire. Only an admitted route can carry host headers.
func registerRelay(raw string) unique.Handle[string] {
	address, err := Address(raw)
	if err != nil {
		return unique.Handle[string]{}
	}
	return unique.Make(address)
}

func connect(ctx context.Context, relay unique.Handle[string], route string, header http.Header) (*websocket.Conn, error) {
	if relay == (unique.Handle[string]{}) {
		return nil, ErrAddress
	}
	target, err := url.JoinPath(relay.Value(), "v1", route)
	if err != nil {
		return nil, ErrAddress
	}
	c, resp, err := websocket.Dial(ctx, target, &websocket.DialOptions{HTTPClient: client, HTTPHeader: header, CompressionMode: websocket.CompressionDisabled})
	if err == nil {
		return c, nil
	}
	if resp == nil {
		return nil, err
	}
	switch resp.StatusCode {
	case http.StatusUnauthorized:
		return nil, ErrKey
	case http.StatusTooManyRequests:
		return nil, ErrBusy
	case http.StatusNotFound:
		return nil, ErrAbsent
	}
	return nil, errors.Join(ErrNoRelay, err)
}

// Dial meets the device at a route.
func Dial(ctx context.Context, to Route) (net.Conn, error) {
	if !to.Valid() {
		return nil, ErrAddress
	}
	ctx, cancel := context.WithTimeout(ctx, meetLimit)
	defer cancel()
	c, err := connect(ctx, registerRelay(to.URL), "guest/"+to.Room, nil)
	if err != nil {
		return nil, err
	}
	var first signal
	kind, data, err := c.Read(ctx)
	if err != nil || kind != websocket.MessageText || json.Unmarshal(data, &first) != nil || !first.Ready {
		_ = c.CloseNow()
		return nil, errors.Join(ErrAbsent, err)
	}
	return newStream(c, to.URL), nil
}

// Listener accepts the devices that come to this one's room. It keeps its
// place at the relay until it is closed.
type Listener struct {
	url, key, secret string
	endpoint         unique.Handle[string]
	changed          func()
	conns            chan net.Conn
	wake             chan struct{}
	ctx              context.Context
	cancel           context.CancelFunc

	mu    sync.Mutex
	ready bool
	err   error
}

// Listen takes the room that secret owns. changed runs when Status does.
func Listen(url, key, secret string, changed func()) *Listener {
	ctx, cancel := context.WithCancel(context.Background())
	l := &Listener{url: url, endpoint: registerRelay(url), key: key, secret: secret, changed: changed, conns: make(chan net.Conn), wake: make(chan struct{}, 1), ctx: ctx, cancel: cancel}
	go l.run()
	return l
}

func (l *Listener) Route() Route { return Route{l.url, Room(l.secret)} }

// Status says whether other devices can come now, and why not.
func (l *Listener) Status() (bool, error) {
	l.mu.Lock()
	defer l.mu.Unlock()
	return l.ready, l.err
}

func (l *Listener) note(ready bool, err error) {
	l.mu.Lock()
	news := l.ready != ready || (l.err == nil) != (err == nil) || err != nil && err.Error() != l.err.Error()
	l.ready, l.err = ready, err
	l.mu.Unlock()
	if news && l.changed != nil && l.ctx.Err() == nil {
		l.changed()
	}
}

// Wake checks the connection now, because the network may have changed.
func (l *Listener) Wake() {
	select {
	case l.wake <- struct{}{}:
	default:
	}
}

func (l *Listener) Accept() (net.Conn, error) {
	select {
	case c := <-l.conns:
		return c, nil
	case <-l.ctx.Done():
		return nil, net.ErrClosed
	}
}

func (l *Listener) Close() error   { l.cancel(); return nil }
func (l *Listener) Addr() net.Addr { return address(l.url) }

func (l *Listener) header() http.Header {
	h := http.Header{secretHeader: {l.secret}}
	if l.key != "" {
		h.Set("Authorization", "Bearer "+l.key)
	}
	return h
}

func (l *Listener) run() {
	const soonest, latest = time.Second, time.Minute
	wait := soonest
	for l.ctx.Err() == nil {
		began := time.Now()
		err := l.attend()
		if errors.Is(err, ErrAbsent) {
			err = ErrNoRelay // A relay has no other reason to answer 404 here.
		}
		l.note(false, err)
		switch {
		case websocket.CloseStatus(err) == closeReplaced:
			wait = latest // Another copy of this device is there. Do not fight.
		case time.Since(began) > latest:
			wait = soonest
		default:
			wait = min(2*wait, latest)
		}
		select {
		case <-l.ctx.Done():
		case <-l.wake:
			wait = soonest
		case <-time.After(wait/2 + rand.N(wait/2)): // Not all devices at once.
		}
	}
}

// attend waits at the relay and meets whoever knocks.
func (l *Listener) attend() error {
	ctx, cancel := context.WithTimeout(l.ctx, meetLimit)
	c, err := connect(ctx, l.endpoint, "host/"+Room(l.secret), l.header())
	cancel()
	if err != nil {
		return err
	}
	defer func() { _ = c.CloseNow() }()
	l.note(true, nil)
	failed := make(chan error, 1)
	go func() {
		for {
			kind, data, err := c.Read(l.ctx)
			if err != nil {
				failed <- err
				return
			}
			var in signal
			if kind == websocket.MessageText && json.Unmarshal(data, &in) == nil && in.Open != "" {
				go l.meet(in.Open)
			}
		}
	}()
	for {
		select {
		case err := <-failed:
			return err
		case <-l.wake:
		case <-time.After(pingEvery):
		}
		if err := ping(l.ctx, c); err != nil {
			select {
			case err = <-failed: // Says why, such as replaced.
			default:
			}
			return err
		}
	}
}

func (l *Listener) meet(id string) {
	if id == "." || id == ".." || url.PathEscape(id) != id {
		return
	}
	ctx, cancel := context.WithTimeout(l.ctx, meetLimit)
	defer cancel()
	c, err := connect(ctx, l.endpoint, "accept/"+Room(l.secret)+"/"+id, l.header())
	if err != nil {
		return // The guest gave up, or notices by itself.
	}
	s := newStream(c, l.url)
	select {
	case l.conns <- s:
	case <-l.ctx.Done():
		_ = s.Close()
	}
}
