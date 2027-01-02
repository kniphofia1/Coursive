package relay

import (
	"bytes"
	"context"
	"crypto/sha256"
	"errors"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/coder/websocket"
)

const key = "a key for tests only"

// start returns a relay. COURSIVE_RELAY_URL names one that runs elsewhere with
// the key above, such as the Cloudflare edition in `wrangler dev`.
func start(t *testing.T) string {
	t.Helper()
	if url := os.Getenv("COURSIVE_RELAY_URL"); url != "" {
		return url
	}
	server := httptest.NewServer(&Server{Key: key})
	t.Cleanup(server.Close)
	return server.URL
}

func until(t *testing.T, what string, ok func() bool) {
	t.Helper()
	for end := time.Now().Add(10 * time.Second); time.Now().Before(end); time.Sleep(5 * time.Millisecond) {
		if ok() {
			return
		}
	}
	t.Fatalf("timed out: %s", what)
}

func listen(t *testing.T, url, secret string) *Listener {
	t.Helper()
	l := Listen(url, key, secret, nil)
	t.Cleanup(func() { _ = l.Close() })
	until(t, "a place at the relay", func() bool { ready, _ := l.Status(); return ready })
	return l
}

func meet(t *testing.T, l *Listener) (guest, host net.Conn) {
	t.Helper()
	met := make(chan net.Conn, 1)
	go func() {
		if c, err := l.Accept(); err == nil {
			met <- c
		}
	}()
	guest, err := Dial(t.Context(), l.Route())
	if err != nil {
		t.Fatal(err)
	}
	host = <-met
	t.Cleanup(func() { _ = guest.Close(); _ = host.Close() })
	return guest, host
}

func TestStreamsArriveWholeInBothDirections(t *testing.T) {
	l := listen(t, start(t), NewSecret())
	guest, host := meet(t, l)
	// More than the window, so that acknowledgements have to work.
	sent := bytes.Repeat([]byte("0123456789abcdef"), 3*window/16)
	want := sha256.Sum256(sent)
	var both sync.WaitGroup
	for _, way := range [][2]net.Conn{{guest, host}, {host, guest}} {
		both.Go(func() {
			if _, err := way[0].Write(sent); err != nil {
				t.Error(err)
			}
		})
		both.Go(func() {
			got := make([]byte, len(sent))
			if _, err := io.ReadFull(way[1], got); err != nil || sha256.Sum256(got) != want {
				t.Errorf("the other side read something else: %v", err)
			}
		})
	}
	both.Wait()
	_, _ = guest.Write([]byte("bye"))
	_ = guest.Close()
	if last, err := io.ReadAll(host); string(last) != "bye" || err != nil {
		t.Fatalf("the end: %q %v", last, err)
	}
}

// A relay that cannot slow a sender down must never hold more than the window.
func TestASenderWaitsForItsReader(t *testing.T) {
	guest, host := meet(t, listen(t, start(t), NewSecret()))
	_ = guest.SetWriteDeadline(time.Now().Add(time.Second))
	n, err := guest.Write(make([]byte, 2*window))
	if n != window || !errors.Is(err, os.ErrDeadlineExceeded) {
		t.Fatalf("sent %d of a window of %d: %v", n, window, err)
	}
	_ = guest.SetWriteDeadline(time.Time{})
	go func() { _, _ = guest.Write(make([]byte, window)) }()
	if _, err := io.ReadFull(host, make([]byte, 2*window)); err != nil {
		t.Fatal(err)
	}
	_ = host.SetReadDeadline(time.Now().Add(50 * time.Millisecond))
	if _, err := host.Read(make([]byte, 1)); !errors.Is(err, os.ErrDeadlineExceeded) {
		t.Fatalf("a read without data: %v", err)
	}
}

func TestOnlyTheOwnerOfARoomIsItsHost(t *testing.T) {
	url, secret := start(t), NewSecret()
	route := Route{url, Room(secret)}
	if _, err := Dial(t.Context(), route); !errors.Is(err, ErrAbsent) {
		t.Fatalf("an empty room: %v", err)
	}
	for name, c := range map[string]struct {
		key, secret string
		status      int
	}{
		"no key":         {"", secret, http.StatusUnauthorized},
		"another key":    {"wrong", secret, http.StatusUnauthorized},
		"no secret":      {key, "", http.StatusForbidden},
		"another secret": {key, NewSecret(), http.StatusForbidden},
		// What a guest knows is not enough.
		"the room itself": {key, route.Room, http.StatusForbidden},
	} {
		for _, path := range []string{"/v1/host/" + route.Room, "/v1/accept/" + route.Room + "/x"} {
			header := http.Header{secretHeader: {c.secret}, "Authorization": {"Bearer " + c.key}}
			conn, resp, err := websocket.Dial(t.Context(), url+path, &websocket.DialOptions{HTTPHeader: header})
			if err == nil {
				_ = conn.CloseNow()
				t.Fatalf("%s became the host", name)
			}
			if resp == nil || resp.StatusCode != c.status {
				t.Errorf("%s at %s: %v", name, path, err)
			}
		}
	}
	page := http.Header{"Origin": {"https://example.com"}}
	if c, _, err := websocket.Dial(t.Context(), url+"/v1/guest/"+route.Room, &websocket.DialOptions{HTTPHeader: page}); err == nil {
		_ = c.CloseNow()
		t.Error("a web page connected")
	}
	refused := Listen(url, "wrong", secret, nil)
	defer func() { _ = refused.Close() }()
	until(t, "the refusal", func() bool { _, err := refused.Status(); return errors.Is(err, ErrKey) })
}

func TestARoomIsPrivateToItsHost(t *testing.T) {
	url := start(t)
	first, second := listen(t, url, NewSecret()), listen(t, url, NewSecret())
	guest, _ := meet(t, first)
	other := make(chan struct{})
	go func() {
		if _, err := second.Accept(); err == nil {
			close(other)
		}
	}()
	_, _ = guest.Write([]byte("hello"))
	select {
	case <-other:
		t.Fatal("another host met the guest")
	case <-time.After(200 * time.Millisecond):
	}
}

// After a network change the relay may still hold the old connection. Streams
// that are open go on, because they do not depend on it.
func TestTheNewestHostTakesTheRoom(t *testing.T) {
	url, secret := start(t), NewSecret()
	old := listen(t, url, secret)
	guest, host := meet(t, old)
	now := listen(t, url, secret)
	until(t, "the old one to leave", func() bool { ready, _ := old.Status(); return !ready })
	meet(t, now)
	_, _ = guest.Write([]byte("still here"))
	got := make([]byte, 10)
	if _, err := io.ReadFull(host, got); err != nil || string(got) != "still here" {
		t.Fatalf("an open stream: %q %v", got, err)
	}
	time.Sleep(2 * time.Second)
	if ready, _ := now.Status(); !ready {
		t.Fatal("the two hosts fight for the room")
	}
}

func TestAGuestIsNotKeptWaiting(t *testing.T) {
	url, secret := start(t), NewSecret()
	// A host that hears the knock and does nothing.
	header := http.Header{secretHeader: {secret}, "Authorization": {"Bearer " + key}}
	host, _, err := websocket.Dial(t.Context(), url+"/v1/host/"+Room(secret), &websocket.DialOptions{HTTPHeader: header})
	if err != nil {
		t.Fatal(err)
	}
	defer func() { _ = host.CloseNow() }()
	ctx, cancel := context.WithTimeout(t.Context(), 500*time.Millisecond)
	defer cancel()
	if _, err := Dial(ctx, Route{url, Room(secret)}); !errors.Is(err, ErrAbsent) {
		t.Fatalf("a silent host: %v", err)
	}
}

func TestAddresses(t *testing.T) {
	for raw, want := range map[string]string{
		" https://Relay.Example.com/ ":                 "https://relay.example.com",
		"https://example.com:8443/relay/":              "https://example.com:8443/relay",
		"http://127.0.0.1:8787":                        "http://127.0.0.1:8787",
		"http://relay.example.com":                     "",
		"http://192.0.2.1":                             "",
		"https://me:pass@example.com":                  "",
		"https://example.com/?key=1":                   "",
		"wss://relay.example.com/dial":                 "wss://relay.example.com/dial",
		"ws://[::1]:8123":                              "ws://[::1]:8123",
		"https://example.com:0":                        "",
		"https://example.com:65536":                    "",
		"https://example.com/%2e%2e/key":               "",
		"ftp://example.com":                            "",
		"relay.example.com":                            "",
		"https://" + strings.Repeat("a", 600) + ".com": "",
	} {
		if got, err := Address(raw); got != want || (err == nil) != (want != "") {
			t.Errorf("%s: %q %v", raw, got, err)
		}
	}
}

// The relay is not trusted, so what it says must not break a device.
func TestAHostileRelayOnlyLosesTheConnection(t *testing.T) {
	for _, bad := range []string{`{"ack":9223372036854775807}`, `{"ack":-1}`, `{"ack":1}`, `no`} {
		server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			c, err := websocket.Accept(w, r, nil)
			if err != nil {
				return
			}
			_ = c.Write(r.Context(), websocket.MessageText, []byte(`{"ready":true}`))
			_ = c.Write(r.Context(), websocket.MessageText, []byte(bad))
			_, _, _ = c.Read(r.Context())
		}))
		c, err := Dial(t.Context(), Route{server.URL, Room("x")})
		if err != nil {
			t.Fatal(err)
		}
		_ = c.SetReadDeadline(time.Now().Add(5 * time.Second))
		if _, err := c.Read(make([]byte, 1)); err == nil || errors.Is(err, io.EOF) || errors.Is(err, os.ErrDeadlineExceeded) {
			t.Errorf("%s was accepted: %v", bad, err)
		}
		if _, err := c.Write([]byte("x")); err == nil {
			t.Errorf("still writing after %s", bad)
		}
		_ = c.Close()
		server.Close()
	}
}
