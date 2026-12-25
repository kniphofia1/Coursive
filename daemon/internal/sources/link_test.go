package sources

import (
	"context"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestLinkImportRequiresDeclarationAndHandshake(t *testing.T) {
	r, _ := newRegistry(t)
	p := install(t, r, "ok")
	ctx := context.Background()
	if _, err := p.ResolveLink(ctx, "https://media.example/demo", ""); err == nil || p.Snapshot().Process != Stopped {
		t.Fatal("legacy source was contacted")
	}
	p.declaration.Capabilities = []string{CapURLImport}
	if _, err := p.ResolveLink(ctx, "https://media.example/demo", ""); err == nil {
		t.Fatal("missing handshake")
	}
}

func TestLinkTrackRevisionAndRevocation(t *testing.T) {
	r, _ := newRegistry(t)
	p := install(t, r, "links")
	p.declaration.Capabilities = []string{CapURLImport, CapSubtitles}
	ctx := context.Background()
	for _, raw := range []string{"https://media.example.other/demo", "https://name@media.example/demo", "http://media.example/demo", "https://media.example/other"} {
		if _, e := p.ResolveLink(ctx, raw, ""); e == nil {
			t.Fatal(raw)
		}
	}
	m, e := p.ResolveLink(ctx, "https://media.example/demo", "")
	if e != nil || m.MediaRef != "demo.1" || m.Audio == nil {
		t.Fatal(m, e)
	}
	if _, e = p.ResolveLink(ctx, "", "wrong"); e == nil {
		t.Fatal("stale media")
	}
	write := func(name, text string) {
		t.Helper()
		if e := os.WriteFile(filepath.Join(p.DataDir, name), []byte(text), 0600); e != nil {
			t.Fatal(e)
		}
	}
	check := func(text string) {
		t.Helper()
		cues, e := p.Captions(ctx, m.MediaRef)
		if e != nil || len(cues) != 1 || cues[0].Text != "en:"+text || cues[0].Start != 258000 {
			t.Fatal(cues, e)
		}
		cues[0].Text = "mutated"
	}
	write("revision", "1")
	write("cue", "first")
	check("first")
	write("cue", "next")
	check("first")
	write("revision", "2")
	check("next")
	write("cue", "expired")
	p.captions.at = time.Now().Add(-time.Hour)
	check("expired")
	write("revision", "restricted")
	if _, e = p.Captions(ctx, m.MediaRef); e == nil {
		t.Fatal("served stale captions")
	}
	write("revision", "missing")
	if cues, e := p.Captions(ctx, m.MediaRef); e != nil || len(cues) != 0 {
		t.Fatal(cues, e)
	}
}

type linkTransport func(*http.Request) (*http.Response, error)

func (f linkTransport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }
func TestLinkCacheRequiresVerifiedMedia(t *testing.T) {
	p := &Provider{DataDir: filepath.Join(t.TempDir(), "work"), declaration: SourceDecl{Hosts: []string{"*.media.example"}, Capabilities: []string{CapURLImport}}}
	ctx := context.Background()
	saved := http.DefaultTransport
	defer func() { http.DefaultTransport = saved }()
	http.DefaultTransport = linkTransport(func(r *http.Request) (*http.Response, error) {
		if r.URL.Host != "cdn.media.example" {
			t.Fatal("unapproved host")
		}
		return &http.Response{StatusCode: 200, Body: io.NopCloser(strings.NewReader("demo")), ContentLength: 4}, nil
	})
	for _, a := range []Address{{URL: "https://media.example/demo"}, {URL: "https://cdn.media.example/demo", ExpiresAt: 1}} {
		if _, e := p.OpenLink(ctx, &a, ""); e == nil {
			t.Fatal(a)
		}
	}
	m := ResolvedLink{MediaRef: "ref", Video: &Address{URL: "https://cdn.media.example/demo"}}
	digest, e := p.CacheVideo(ctx, m)
	if e != nil {
		t.Fatal(e)
	}
	file, e := p.CachedVideo("ref", digest)
	if e != nil {
		t.Fatal(e)
	}
	file.Close()
	if e = os.WriteFile(p.cachePath("ref"), []byte("edited"), 0600); e != nil {
		t.Fatal(e)
	}
	if _, e = p.CachedVideo("ref", digest); e == nil {
		t.Fatal("tamper")
	}
}

func TestLinkOriginRedirectAndDownloadBounds(t *testing.T) {
	p := &Provider{declaration: SourceDecl{Hosts: []string{"media.example", "localhost", "*.localhost", "127.0.0.1", "::1"}}}
	saved := http.DefaultTransport
	t.Cleanup(func() { http.DefaultTransport = saved })
	calls := 0
	size := int64(-1)
	http.DefaultTransport = linkTransport(func(r *http.Request) (*http.Response, error) {
		calls++
		if r.URL.Host != "media.example" {
			t.Fatalf("unexpected destination %s", r.URL.Host)
		}
		if r.URL.Path == "/redirect" {
			return &http.Response{StatusCode: 302, Header: http.Header{"Location": {"https://media.example/other"}}, Body: http.NoBody}, nil
		}
		return &http.Response{StatusCode: 200, ContentLength: size, Body: io.NopCloser(strings.NewReader("1234"))}, nil
	})
	for _, host := range []string{"localhost", "api.LOCALHOST", "127.0.0.1", "[::1]"} {
		if _, err := p.OpenLink(t.Context(), &Address{URL: "https://" + host + "/file"}, ""); err == nil {
			t.Fatal(host)
		}
	}
	if calls != 0 {
		t.Fatal("contacted forbidden origin")
	}
	if _, err := p.OpenLink(t.Context(), &Address{URL: "https://media.example/redirect"}, ""); err == nil || calls != 1 {
		t.Fatal("redirect followed", calls, err)
	}
	a := &Address{URL: "https://media.example/file"}
	if _, err := p.download(t.Context(), a, io.Discard, 4); err != nil {
		t.Fatal(err)
	}
	if _, err := p.download(t.Context(), a, io.Discard, 3); err == nil {
		t.Fatal("accepted extra byte")
	}
	size = 5
	if _, err := p.download(t.Context(), a, io.Discard, 5); err == nil {
		t.Fatal("accepted truncated transfer")
	}
}

func TestVideoRateLimitSurvivesLinkSelection(t *testing.T) {
	r, _ := newRegistry(t)
	p := install(t, r, "links")
	p.declaration.Capabilities = []string{CapURLImport, CapSubtitles}
	_, _, err := r.ResolveVideo(t.Context(), "", p.ID, "limited.1")
	var se *Error
	if !errors.As(err, &se) || se.Kind != KindRateLimited {
		t.Fatal(err)
	}
	_, _, err = r.ResolveVideo(t.Context(), "", "other/id", "limited.1")
	if !errors.As(err, &se) || se.Kind != KindUnavailable {
		t.Fatal("unrelated source was contacted", err)
	}
}
