package mineru

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
)

// Only the provider's reservation is simulated. PUT and any subsequent
// redirect traverse an actual loopback HTTP server.
type reservationTransport struct {
	storage   string
	transport http.RoundTripper
}

func (r reservationTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	if req.URL.String() != UploadRequestEndpoint("flash") {
		return r.transport.RoundTrip(req)
	}
	payload := fmt.Sprintf(`{"code":0,"data":{"task_id":"test","file_url":%q}}`, r.storage)
	return &http.Response{Request: req, StatusCode: 200, Body: io.NopCloser(strings.NewReader(payload)), Header: make(http.Header)}, nil
}

func TestReviewedUploadEnforcesResolvedDestinationAtTransport(t *testing.T) {
	const payload = "private file bytes"
	for _, allow := range []bool{false, true} {
		t.Run(fmt.Sprint("consent-", allow), func(t *testing.T) {
			var uploads, redirects atomic.Int64
			storage := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				if r.URL.Path != "/object" {
					redirects.Add(1)
					return
				}
				n, e := io.Copy(io.Discard, r.Body)
				if e != nil {
					t.Error(e)
				}
				uploads.Add(n)
				http.Redirect(w, r, "/other", http.StatusFound)
			}))
			defer storage.Close()
			dir := t.TempDir()
			svc := NewService(filepath.Join(dir, "settings"), nil, nil)
			destination := storage.URL + "/object"
			svc.hc.Transport = reservationTransport{destination, http.DefaultTransport}
			file := filepath.Join(dir, "document.pdf")
			if err := os.WriteFile(file, []byte(payload), 0600); err != nil {
				t.Fatal(err)
			}
			asked := 0
			ctx := ReviewUpload(t.Context(), "flash", svc.Status().Options, svc.Status().CredentialFingerprint, func(_ context.Context, url string) error {
				asked++
				if allow && url == destination {
					return nil
				}
				return errors.New("user declined the destination")
			})
			_, _, err := svc.Parse(ctx, file, filepath.Join(dir, "result"), func(string, float64) {})
			if err == nil || asked != 1 || redirects.Load() != 0 {
				t.Fatalf("error %v, reviews %d, redirected %d", err, asked, redirects.Load())
			}
			want := int64(0)
			if allow {
				want = int64(len(payload))
			}
			if n := uploads.Load(); n != want {
				t.Fatalf("sent %d bytes, want %d", n, want)
			}
		})
	}
}

func TestReviewedParseRejectsRotatedCredentialBeforeProviderContact(t *testing.T) {
	dir := t.TempDir()
	svc := NewService(filepath.Join(dir, "settings"), nil, nil)
	svc.token = "synthetic-first-same-tail"
	status := svc.Status()
	ctx := ReviewUpload(t.Context(), status.Mode, status.Options, status.CredentialFingerprint, nil)
	svc.token = "synthetic-second-same-tail"
	var contacted atomic.Bool
	svc.hc.Transport = denyProviderContact(func() { contacted.Store(true) })
	file := filepath.Join(dir, "input.pdf")
	if err := os.WriteFile(file, []byte("synthetic local document"), 0600); err != nil {
		t.Fatal(err)
	}
	_, _, err := svc.Parse(ctx, file, filepath.Join(dir, "result"), func(string, float64) {})
	if err == nil || contacted.Load() {
		t.Fatal("credential change reached provider")
	}
}

type denyProviderContact func()

func (d denyProviderContact) RoundTrip(*http.Request) (*http.Response, error) {
	d()
	return nil, errors.New("unexpected contact")
}

func TestMissingUploadReviewDeniesTransfer(t *testing.T) {
	if err := ConfirmUpload(t.Context(), "https://storage.example.test/page"); err == nil {
		t.Fatal("missing approval allowed upload")
	}
	var contacted atomic.Bool
	c := client{hc: &http.Client{Transport: denyProviderContact(func() { contacted.Store(true) })}}
	file := filepath.Join(t.TempDir(), "page.png")
	if err := os.WriteFile(file, []byte("page"), 0600); err != nil {
		t.Fatal(err)
	}
	if err := c.putOnce(t.Context(), "https://storage.example.test/page", file); err == nil || contacted.Load() {
		t.Fatal("unreviewed upload reached transport", err)
	}
	dir := t.TempDir()
	svc := NewService(filepath.Join(dir, "settings"), nil, nil)
	svc.hc.Transport = denyProviderContact(func() { contacted.Store(true) })
	if _, _, err := svc.Parse(t.Context(), file, filepath.Join(dir, "out"), func(string, float64) {}); err == nil || contacted.Load() {
		t.Fatalf("unreviewed Parse contacted provider before failing: err=%v contacted=%v", err, contacted.Load())
	}
	st := svc.Status()
	nilAuth := ReviewUpload(t.Context(), st.Mode, st.Options, st.CredentialFingerprint, nil)
	if _, _, err := svc.Parse(nilAuth, file, filepath.Join(dir, "out"), func(string, float64) {}); err == nil || contacted.Load() {
		t.Fatalf("nil-authorize Parse contacted provider before failing: err=%v contacted=%v", err, contacted.Load())
	}
}

func TestAuthorizeDirectUploadEnforcesHTTPSAndPinsDestination(t *testing.T) {
	st := Status{Mode: "precise", Options: Options{}.normalized()}
	ctx := AuthorizeDirectUpload(t.Context(), st)
	for _, bad := range []string{
		"http://storage.example.test/object",
		"https://user:pass@storage.example.test/object",
		"https://storage.example.test/object#frag",
		"https:///missing-host",
	} {
		if err := ConfirmUpload(ctx, bad); err == nil {
			t.Fatalf("accepted invalid direct upload destination %q", bad)
		}
	}
	const good = "https://storage.example.test/object?sig=1"
	if err := ConfirmUpload(ctx, good); err != nil {
		t.Fatalf("rejected valid HTTPS destination: %v", err)
	}
	if err := ConfirmUpload(ctx, good); err != nil {
		t.Fatalf("rejected pinned retry destination: %v", err)
	}
	if err := ConfirmUpload(ctx, "https://storage.example.test/other?sig=2"); err == nil {
		t.Fatal("allowed destination change across retries")
	}
	// Never downgrade an existing stricter review already on ctx.
	strict := ReviewUpload(t.Context(), st.Mode, st.Options, st.CredentialFingerprint, func(context.Context, string) error {
		return errors.New("explicit veto")
	})
	if err := ConfirmUpload(AuthorizeDirectUpload(strict, st), good); err == nil || err.Error() != "explicit veto" {
		t.Fatalf("AuthorizeDirectUpload overrode existing review: %v", err)
	}
}

func TestParseDirectCompletesHTTPSUpload(t *testing.T) {
	const payload = "%PDF-1.7 direct parse"
	var uploaded atomic.Value
	var storage *httptest.Server
	storage = httptest.NewTLSServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.Method == http.MethodPut && r.URL.Path == "/object":
			b, err := io.ReadAll(r.Body)
			if err != nil {
				t.Error(err)
			}
			uploaded.Store(string(b))
		case r.Method == http.MethodGet && r.URL.Path == "/result.md":
			io.WriteString(w, "# Parsed\n")
		default:
			http.NotFound(w, r)
		}
	}))
	defer storage.Close()

	dir := t.TempDir()
	svc := NewService(filepath.Join(dir, "settings"), nil, nil)
	baseTransport := storage.Client().Transport
	svc.hc.Transport = roundTripFunc(func(req *http.Request) (*http.Response, error) {
		switch req.URL.String() {
		case UploadRequestEndpoint("flash"):
			body := fmt.Sprintf(`{"code":0,"data":{"task_id":"t1","file_url":%q}}`, storage.URL+"/object?sig=abc")
			return &http.Response{Request: req, StatusCode: 200, Body: io.NopCloser(strings.NewReader(body)), Header: make(http.Header)}, nil
		case flashBase + "/parse/t1":
			body := fmt.Sprintf(`{"code":0,"data":{"state":"done","markdown_url":%q,"meta":{"pages":2}}}`, storage.URL+"/result.md")
			return &http.Response{Request: req, StatusCode: 200, Body: io.NopCloser(strings.NewReader(body)), Header: make(http.Header)}, nil
		default:
			return baseTransport.RoundTrip(req)
		}
	})
	file := filepath.Join(dir, "slides.pdf")
	if err := os.WriteFile(file, []byte(payload), 0600); err != nil {
		t.Fatal(err)
	}
	out := filepath.Join(dir, "out")
	pages, mode, err := svc.ParseDirect(t.Context(), file, out, func(string, float64) {})
	if err != nil {
		t.Fatalf("ParseDirect failed: %v", err)
	}
	if pages != 2 || mode != "flash" || uploaded.Load() != payload {
		t.Fatalf("pages=%d mode=%q uploaded=%v", pages, mode, uploaded.Load())
	}
	md, err := os.ReadFile(filepath.Join(out, "full.md"))
	if err != nil || string(md) != "# Parsed\n" {
		t.Fatalf("markdown=%q err=%v", md, err)
	}
}

type roundTripFunc func(*http.Request) (*http.Response, error)

func (f roundTripFunc) RoundTrip(req *http.Request) (*http.Response, error) { return f(req) }
