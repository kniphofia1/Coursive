package cloudsync

import (
	"bytes"
	"context"
	"crypto/sha256"
	"crypto/tls"
	"crypto/x509"
	"encoding/hex"
	"errors"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"strings"
	"sync"
	"testing"
	"time"
)

// relay joins two outbound connections and copies bytes. It keeps what it saw.
type relay struct {
	mu   sync.Mutex
	seen bytes.Buffer
}

func (r *relay) Write(b []byte) (int, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.seen.Write(b)
}

func (r *relay) join(a, b net.Conn) {
	pipe := func(dst, src net.Conn) {
		_, _ = io.Copy(io.MultiWriter(dst, r), src)
		_ = dst.Close()
	}
	go pipe(a, b)
	go pipe(b, a)
}

// dialed hands connections that this device dialed to an HTTP server.
type dialed struct {
	conns chan net.Conn
	done  chan struct{}
	once  sync.Once
}

func (d *dialed) Accept() (net.Conn, error) {
	select {
	case c := <-d.conns:
		return c, nil
	case <-d.done:
		return nil, net.ErrClosed
	}
}
func (d *dialed) Close() error   { d.once.Do(func() { close(d.done) }); return nil }
func (d *dialed) Addr() net.Addr { return &net.TCPAddr{} }

func linkIdentity(t *testing.T) (*tls.Config, string) {
	t.Helper()
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = root.Close() })
	config, digest, err := Identity(root)
	if err != nil {
		t.Fatal(err)
	}
	return config, digest
}

func TestPinnedRequiresCurrentLeaf(t *testing.T) {
	config, pin := linkIdentity(t)
	if _, err := Pinned(pin[2:]); err == nil {
		t.Fatal("accepted short pin")
	}
	transport, err := Pinned(pin)
	if err != nil {
		t.Fatal(err)
	}
	verify := transport.TLSClientConfig.VerifyConnection
	leaf := *config.Certificates[0].Leaf
	state := tls.ConnectionState{PeerCertificates: []*x509.Certificate{&leaf}}
	if verify(state) != nil || verify(tls.ConnectionState{}) == nil {
		t.Fatal("expected only the pinned peer")
	}
	leaf.NotAfter = time.Now().Add(-time.Minute)
	if verify(state) == nil {
		t.Fatal("accepted expired certificate")
	}
}

func leafDigest(cs tls.ConnectionState) string {
	if len(cs.PeerCertificates) == 0 {
		return ""
	}
	sum := sha256.Sum256(cs.PeerCertificates[0].Raw)
	return hex.EncodeToString(sum[:])
}

// Device links (docs/specs/0060-device-links.md) need HTTP/2 between two
// certificates over a stream that neither side accepted.
func TestHTTP2BetweenPairedCertificatesThroughARelay(t *testing.T) {
	host, hostDigest := linkIdentity(t)
	guest, guestDigest := linkIdentity(t)
	stranger, _ := linkIdentity(t)
	host.ClientAuth = tls.RequireAnyClientCert
	host.VerifyConnection = func(cs tls.ConnectionState) error {
		if leafDigest(cs) != guestDigest {
			return errors.New("unknown device")
		}
		return nil
	}

	incoming := &dialed{conns: make(chan net.Conn), done: make(chan struct{})}
	server := &http.Server{
		TLSConfig: host,
		Handler: http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			body, _ := io.ReadAll(r.Body)
			w.Header().Set("X-Proto", r.Proto)
			w.Header().Set("X-Device", leafDigest(*r.TLS))
			_, _ = w.Write(append([]byte("received "), body...))
		}),
		ErrorLog: log.New(io.Discard, "", 0), // The refused stranger is expected.
	}
	go func() { _ = server.ServeTLS(incoming, "", "") }()
	t.Cleanup(func() { _ = server.Close() })

	wire := &relay{}
	client := func(identity *tls.Config) *http.Client {
		transport, err := Pinned(hostDigest)
		if err != nil {
			t.Fatal(err)
		}
		transport.TLSClientConfig.Certificates = identity.Certificates
		transport.DialContext = func(ctx context.Context, _, _ string) (net.Conn, error) {
			// Both ends connect to the relay over TCP; it accepts and joins them.
			meeting, err := net.Listen("tcp", "127.0.0.1:0")
			if err != nil {
				return nil, err
			}
			defer func() { _ = meeting.Close() }()
			var sides [4]net.Conn
			for i := range 2 {
				var dialer net.Dialer
				if sides[2*i], err = dialer.DialContext(ctx, "tcp", meeting.Addr().String()); err != nil {
					return nil, err
				}
				if sides[2*i+1], err = meeting.Accept(); err != nil {
					return nil, err
				}
			}
			wire.join(sides[1], sides[3])
			incoming.conns <- sides[2]
			return sides[0], nil
		}
		t.Cleanup(transport.CloseIdleConnections)
		return &http.Client{Transport: transport, Timeout: 20 * time.Second}
	}

	paired := client(guest)
	var requests sync.WaitGroup
	for range 8 {
		requests.Go(func() {
			answer, err := paired.Post("https://device/canvas/linear-algebra", "text/plain", strings.NewReader("private notes"))
			if err != nil {
				t.Error(err)
				return
			}
			defer func() { _ = answer.Body.Close() }()
			body, _ := io.ReadAll(answer.Body)
			if answer.Header.Get("X-Proto") != "HTTP/2.0" || answer.Header.Get("X-Device") != guestDigest || string(body) != "received private notes" {
				t.Errorf("%v %s", answer.Header, body)
			}
		})
	}
	requests.Wait()

	if answer, err := client(stranger).Get("https://device/"); err == nil {
		_ = answer.Body.Close()
		t.Fatal("an unknown device was served")
	}

	wire.mu.Lock()
	defer wire.mu.Unlock()
	if wire.seen.Len() == 0 {
		t.Fatal("nothing passed the relay")
	}
	for name, secret := range map[string][]byte{
		"path": []byte("linear-algebra"), "content": []byte("private notes"),
		"host certificate": host.Certificates[0].Certificate[0], "guest certificate": guest.Certificates[0].Certificate[0],
	} {
		if bytes.Contains(wire.seen.Bytes(), secret) {
			t.Errorf("the relay could read the %s", name)
		}
	}
	// TLS sends the server name in the clear, so a link never puts one there
	// that identifies a device.
	if !bytes.Contains(wire.seen.Bytes(), []byte("device")) {
		t.Error("the server name is no longer visible; this note is out of date")
	}
}
