package server

import (
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/asr"
	"github.com/walkerkiller/coursive/daemon/internal/sources"
)

func linkProviderFixture(t *testing.T) (*sources.Registry, func(string, string)) {
	t.Helper()
	root := t.TempDir()
	plugin := filepath.Join(root, "test")
	if err := os.Mkdir(plugin, 0700); err != nil {
		t.Fatal(err)
	}
	if b, err := exec.Command("go", "build", "-o", filepath.Join(plugin, "provider.exe"), "../sources/testdata/fakeprovider").CombinedOutput(); err != nil {
		t.Fatal(string(b), err)
	}
	manifest := `{"name":"fixture","version":"1.0.0","coursive":{"id":"demo","title":"Demo","permissions":["source"],"contributes":{"sources":[{"id":"main","title":"Lectures","protocol":"1","executable":{"` + sources.Platform() + `":"provider.exe"},"hosts":["media.example"],"capabilities":["url_import","subtitles"]}]}}}`
	if err := os.WriteFile(filepath.Join(plugin, "package.json"), []byte(manifest), 0600); err != nil {
		t.Fatal(err)
	}
	reg := &sources.Registry{Dir: filepath.Join(root, "plugins", "sources"), DataDir: filepath.Join(root, "state")}
	if err := reg.Load(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(reg.Stop)
	if _, err := reg.Install(plugin); err != nil {
		t.Fatal(err)
	}
	p, err := reg.Provider("demo/main")
	if err != nil {
		t.Fatal(err)
	}
	if err := os.MkdirAll(p.DataDir, 0700); err != nil {
		t.Fatal(err)
	}
	put := func(k, v string) {
		if err := os.WriteFile(filepath.Join(p.DataDir, k), []byte(v), 0600); err != nil {
			t.Fatal(err)
		}
	}
	put("mode", "links")
	put("cue", "Turn the page.")
	return reg, put
}

func TestImportLinkStartsOnlySelectedSourceAndDoesNotExposeStream(t *testing.T) {
	reg, put := linkProviderFixture(t)
	s := &Server{Sources: reg}
	call := func() (string, error) {
		r := httptest.NewRequest("POST", "/api/sources/links", strings.NewReader(`{"provider":"demo/main","url":"https://media.example/demo"}`))
		out, e := s.importLink(httptest.NewRecorder(), r)
		b, _ := json.Marshal(out)
		return string(b), e
	}
	got, e := call()
	if e != nil || !strings.Contains(got, "258000") || strings.Contains(got, "media.example") || strings.Contains(got, "audio") {
		t.Fatal(got, e)
	}
	t.Run("stream replay", func(t *testing.T) {
		saved := http.DefaultTransport
		t.Cleanup(func() { http.DefaultTransport = saved })
		const path = "/api/sources/links/stream?provider=demo%2Fmain&media_ref=demo.1"
		var upstream context.Context
		body := &linkTestBody{Reader: strings.NewReader("cd")}
		http.DefaultTransport = replayTransport(func(req *http.Request) (*http.Response, error) {
			upstream = req.Context()
			if req.URL.String() != "https://media.example/voice" || req.Header.Get("Range") != "bytes=2-3" || req.Header.Get("Authorization") != "" {
				t.Fatal("unexpected upstream request")
			}
			return &http.Response{StatusCode: 206, ContentLength: 2, Header: http.Header{"Content-Type": {"audio/mpeg"}, "Content-Range": {"bytes 2-3/4"}, "Set-Cookie": {"secret"}}, Body: body}, nil
		})
		req := httptest.NewRequest("GET", path, nil)
		req.Header.Set("Range", "bytes=2-3")
		req.Header.Set("Authorization", "Bearer fixture")
		w := httptest.NewRecorder()
		s.linkStream(w, req)
		if w.Code != 206 || w.Body.String() != "cd" || w.Header().Get("Content-Range") != "bytes 2-3/4" || w.Header().Get("Set-Cookie") != "" || !body.closed {
			t.Fatal(w.Code, w.Body.String(), body.closed)
		}
		if _, ok := upstream.Deadline(); !ok || upstream.Err() != context.Canceled {
			t.Fatal("missing deadline or leaked context")
		}
		// Simulate a provider blocking until the player drops its request.
		ctx, cancel := context.WithCancel(t.Context())
		defer cancel()
		http.DefaultTransport = replayTransport(func(req *http.Request) (*http.Response, error) {
			cancel()
			select {
			case <-req.Context().Done():
			case <-time.After(time.Second):
				t.Fatal("client cancellation did not reach provider")
			}
			return nil, req.Context().Err()
		})
		w = httptest.NewRecorder()
		s.linkStream(w, req.WithContext(ctx))
		if w.Code < 400 {
			t.Fatal("served canceled stream")
		}
	})
	put("revision", "missing")
	if _, e = call(); e == nil || !strings.Contains(e.Error(), "转写") {
		t.Fatal("silent download", e)
	}
	if _, e = reg.SetEnabled("demo", false); e != nil {
		t.Fatal(e)
	}
	if _, e = call(); e == nil {
		t.Fatal("disabled source")
	}
}

type replayTransport func(*http.Request) (*http.Response, error)

func (f replayTransport) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

type linkTestBody struct {
	io.Reader
	closed bool
}

func (b *linkTestBody) Close() error { b.closed = true; return nil }

func TestLinkStreamLimits(t *testing.T) {
	for _, length := range []int64{4, -1} {
		body := &linkTestBody{Reader: strings.NewReader("1234")}
		w := httptest.NewRecorder()
		serveLinkStream(w, &http.Response{StatusCode: 200, ContentLength: length, Body: body}, 3)
		if !body.closed || length == 4 && w.Code != 502 || length < 0 && w.Body.String() != "123" {
			t.Fatal(length, w.Code, body.closed, w.Body.String())
		}
	}
}

func TestLinkASRAvailability(t *testing.T) {
	cloud := asr.ChannelStatus{State: "ready", Enabled: true}
	for _, tc := range []struct {
		channels []asr.ChannelStatus
		want     string
	}{
		{nil, "未初始化"},
		{[]asr.ChannelStatus{cloud}, "启用本地"},
		{[]asr.ChannelStatus{{Local: true, State: "disabled"}}, "启用本地"},
		{[]asr.ChannelStatus{cloud, {Local: true, Enabled: true, State: "cooling"}}, "冷却"},
	} {
		if err := checkLinkASR(tc.channels, false); err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Fatal(tc.want, err)
		}
	}
	if err := checkLinkASR([]asr.ChannelStatus{cloud}, true); err != nil {
		t.Fatal(err)
	}
	cloud.State = "quota"
	if err := checkLinkASR([]asr.ChannelStatus{cloud}, true); err == nil || !strings.Contains(err.Error(), "额度") {
		t.Fatal(err)
	}
}
