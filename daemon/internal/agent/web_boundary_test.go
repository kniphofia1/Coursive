package agent

import (
	"context"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"testing/synctest"
)

func TestProviderSettingsRejectTrailingBytes(t *testing.T) {
	h := &WebHost{WebTransport: &WebTransport{Origin: "http://127.0.0.1:12345"}, SettingsKey: "native", Grants: &ProviderGrants{saved: map[string]providerGrant{}}}
	for _, tc := range []struct {
		body string
		want int
	}{
		{"{\"base_url\":\"https://example.test\"}{}", http.StatusBadRequest},
		{"{}" + strings.Repeat(" ", (1<<20)-1), http.StatusRequestEntityTooLarge},
	} {
		r := httptest.NewRequest("PUT", "/agent/providers/sample", strings.NewReader(tc.body))
		r.Header.Set("X-Coursive-Settings", "native")
		r.ContentLength = -1
		recorder := httptest.NewRecorder()
		h.ServeHTTP(recorder, r)
		if recorder.Code != tc.want {
			t.Errorf("size=%d code=%d want=%d", len(tc.body), recorder.Code, tc.want)
		}
	}
}

func TestHostAnswerCannotHideTrailingDataAtLimit(t *testing.T) {
	for _, size := range []int{maxHostBody - 1, maxHostBody, maxHostBody + 1} {
		send := func(r *http.Request) (*http.Response, error) {
			body := "{}" + strings.Repeat(" ", size-2)
			return &http.Response{StatusCode: http.StatusOK, Body: io.NopCloser(strings.NewReader(body))}, nil
		}
		var out map[string]any
		err := callHost(t.Context(), send, "http://example.test", "fixture", "GET", "/plugins", nil, &out)
		if (err != nil) != (size > maxHostBody) {
			t.Errorf("size=%d result=%v", size, err)
		}
	}
}

type lostConnection struct{ *httptest.ResponseRecorder }

func (w lostConnection) FlushError() error { return errors.New("dropped client") }

func TestWebTransportFailedFlushCancelsHost(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		p := &webPeer{send: make(chan webFrame, 4), done: make(chan struct{}), requests: make(map[string]*hostResponse)}
		h := &WebTransport{peer: p}
		ctx, cancel := context.WithCancel(t.Context())
		defer cancel()
		go h.ServeHTTP(lostConnection{httptest.NewRecorder()}, httptest.NewRequestWithContext(ctx, "POST", "/agent/chat", strings.NewReader("{}")))
		f := <-p.send
		p.mu.Lock()
		req := p.requests[f.ID]
		p.mu.Unlock()
		req.header <- webFrame{Kind: "headers", Status: 200, Type: "text/event-stream"}
		synctest.Wait()
		select {
		case got := <-p.send:
			if got.ID != f.ID || got.Kind != "cancel" {
				t.Errorf("expected matching cancellation: %v", got)
			}
		default:
			t.Error("no cancellation sent to upstream")
		}
		if len(p.requests) != 0 {
			t.Error("abandoned response retained")
		}
	})
}

func TestCancelledGrantEditDoesNotBlockBehindWebKit(t *testing.T) {
	g := &ProviderGrants{}
	release, err := g.beginEdit(t.Context())
	if err != nil {
		t.Fatal(err)
	}
	defer release()
	ctx, cancel := context.WithCancel(t.Context())
	cancel()
	if _, err := g.beginEdit(ctx); !errors.Is(err, context.Canceled) {
		t.Fatalf("got %v", err)
	}
}
