package datasync

import (
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"net/url"
	"strings"
	"testing"
)

func TestSyncRejectsUnsafeEndpoints(t *testing.T) {
	s := &Service{}
	for _, raw := range []string{
		"file:///tmp/data", "gopher://127.0.0.1/", "https://name:secret@server/", "https://server/?param=x",
		"https://server/#fragment", "https://server/a/../b", "https://server/%2e%2e/b", "https://server/a%5cb",
		"https:///missing", "https://server:65536/", "https://server:0", "https:opaque", "http://[::1]/%00",
	} {
		u, err := url.Parse(raw)
		if err != nil {
			t.Fatal("invalid test URL", err)
		}
		if _, err := registerEndpoint(u); err == nil {
			t.Errorf("DAV accepted %s", raw)
		}
		if _, err := s.cloudStorage(config{URL: raw, User: "user"}, "token"); err == nil {
			t.Errorf("cloud accepted %s", raw)
		}
	}
	for _, host := range []string{"", "bad host", "bad\nhost", "user@host", "host/path", "host:bad"} {
		if _, err := registerEndpoint(&url.URL{Scheme: "https", Host: host}); err == nil {
			t.Errorf("accepted host %q", host)
		}
	}
	if _, err := (&Client{}).targetURL(""); err == nil {
		t.Fatal("nil base accepted")
	}
	if _, err := s.cloudStorage(config{URL: "http://192.168.1.10/", User: "user"}, "token"); err == nil {
		t.Fatal("cloud allowed plain HTTP outside loopback")
	}
}

func TestPairingRejectsInvalidAuthorityBeforeDial(t *testing.T) {
	for _, raw := range []string{"https://host:0/", "https://host:65536/", "https://host/?", "https://host/%2f", "http://host/"} {
		b, _ := json.Marshal(invite{raw, strings.Repeat("a", 64), "code"})
		if err := redeem(t.Context(), &Settings{Pair: string(b)}); err == nil || err.Error() != "配对码无效或已过期，请重新生成" {
			t.Errorf("ticket %s: %v", raw, err)
		}
	}
}

func davClient(u *url.URL) *Client {
	base, _ := registerEndpoint(u)
	return &Client{base: base}
}

func TestWebDAVTargetEscapesSegmentsAndPreservesCollections(t *testing.T) {
	const base = "http://192.168.1.10/dav/"
	u, _ := url.Parse(base)
	dav := davClient(u)
	u.Host = "changed.invalid"
	for _, origin := range []string{"http://[::1]:8080/dav/", "https://nas.local:9443/files/"} {
		client, err := (&Service{}).client(origin, "", "", "")
		if err != nil || client.url("a") != origin+"a" {
			t.Errorf("collection %s: %v", origin, err)
		}
	}
	for _, p := range []string{"../x", "a/../b", ".", "a/./b", "/absolute", "//other.test", "a\\b", "bad\x00name"} {
		if _, err := dav.targetURL(p); err == nil {
			t.Errorf("accepted relative path %q", p)
		}
	}
	for p, want := range map[string]string{
		"": base, "devices/": base + "devices/", "a b/x?#": base + "a%20b/x%3F%23",
	} {
		if got, err := dav.targetURL(p); err != nil || got != want {
			t.Errorf("%q: got %q, %v", p, got, err)
		}
	}
	u, _ = url.Parse("https://host/library%2Farchive/")
	dav = davClient(u)
	if got, err := dav.targetURL("a/"); err != nil || got != "https://host/library%2Farchive/a/" {
		t.Errorf("lost encoded slash: %s, %v", got, err)
	}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.EscapedPath() != "/dav/new%20collection/" {
			t.Error("wrong collection URL", r.Method, r.URL)
		}
		if r.Method == "MKCOL" {
			w.WriteHeader(http.StatusForbidden)
		} else if r.Method != "PROPFIND" {
			t.Error("unexpected method", r.Method)
		}
	}))
	defer srv.Close()
	u, _ = url.Parse(srv.URL + "/dav/")
	dav = davClient(u)
	if err := dav.MkdirAll(t.Context(), "new collection"); err != nil {
		t.Fatal(err)
	}
}

func TestCloudBuildsSeparateListAndObjectURLs(t *testing.T) {
	s := &Service{}
	prefix := "/sync/v1/" + sum([]byte("user\x00folder")) + "/"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("Authorization") != "Bearer token" {
			t.Error("missing authorization")
		}
		switch r.URL.RequestURI() {
		case prefix + "?list=root", prefix + "?list=devices", prefix + "?list=objects":
			io.WriteString(w, "[]")
		case prefix + "objects/one":
			io.WriteString(w, "data")
		default:
			t.Errorf("unexpected request %s", r.URL.RequestURI())
		}
	}))
	defer srv.Close()
	for _, raw := range []string{"https://192.168.1.10/sync/", "http://localhost:9090/sync", "http://[::1]/sync"} {
		fs, err := s.cloudStorage(config{URL: raw, User: "user", Folder: "folder"}, "token")
		if err != nil {
			t.Fatal(err)
		}
		if got := fs.Transport.(*CloudTransport).endpoint.Path; got != prefix {
			t.Errorf("base path %q", got)
		}
		fs.close()
	}
	fs, err := s.cloudStorage(config{URL: srv.URL + "/sync", User: "user", Folder: "folder"}, "token")
	if err != nil {
		t.Fatal(err)
	}
	defer fs.close()
	f := fs.Transport.(*CloudTransport)
	invalid := []string{"../other", "a/../b", "/absolute", "?list=root", "devices/a?key=x", "a%2fb", ".", "a\\b", "a\x00b"}
	for _, p := range invalid {
		if _, err := f.request(t.Context(), "GET", p, nil, ""); err == nil {
			t.Errorf("cloud accepted path %q", p)
		}
	}
	if _, err := f.list(t.Context(), "root&extra=x"); err == nil {
		t.Error("cloud accepted arbitrary list query")
	}
	for _, kind := range []string{"root", "devices", "objects"} {
		if _, err := f.list(t.Context(), kind); err != nil {
			t.Fatal(err)
		}
	}
	resp, err := f.request(t.Context(), "GET", "objects/one", nil, "")
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
}

func TestWebDAVRedirects(t *testing.T) {
	storage := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method != "GET" || r.Header.Get("Authorization") != "" {
			t.Errorf("another server got %s with credentials %v", r.Method, r.Header.Get("Authorization") != "")
		}
		io.WriteString(w, "stored")
	}))
	defer storage.Close()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/dav":
			http.Redirect(w, r, "/dav/", http.StatusTemporaryRedirect)
		case "/dav/":
			if _, _, ok := r.BasicAuth(); !ok {
				t.Error("the same server lost the account")
			}
			io.WriteString(w, "ok")
		default:
			http.Redirect(w, r, storage.URL, http.StatusTemporaryRedirect)
		}
	}))
	defer srv.Close()
	base, _ := url.Parse(srv.URL)
	dav := davClient(base)
	dav.User, dav.Pass, dav.HC = "user", "secret", srv.Client()
	for p, want := range map[string]string{"dav": "ok", "elsewhere": "stored"} {
		body, _, err := dav.Get(t.Context(), p)
		if err != nil {
			t.Fatal(p, err)
		}
		got, _ := io.ReadAll(body)
		body.Close()
		if string(got) != want {
			t.Fatalf("%s: got %q", p, got)
		}
	}
	for _, method := range []string{"PUT", "DELETE", "MKCOL", "PROPFIND"} {
		res, err := dav.do(t.Context(), method, "elsewhere", nil, 0, nil)
		if err != nil {
			t.Fatal(err)
		}
		res.Body.Close()
		if res.StatusCode != http.StatusTemporaryRedirect {
			t.Errorf("%s followed a redirect to another server", method)
		}
	}
}

func TestWebDAVRefusesRedirectDownToHTTP(t *testing.T) {
	plain := httptest.NewServer(http.HandlerFunc(func(http.ResponseWriter, *http.Request) {
		t.Error("followed an HTTPS redirect to plain HTTP")
	}))
	defer plain.Close()
	srv := httptest.NewTLSServer(http.RedirectHandler(plain.URL, http.StatusFound))
	defer srv.Close()
	base, _ := url.Parse(srv.URL)
	dav := davClient(base)
	dav.HC = srv.Client()
	if _, _, err := dav.Get(t.Context(), "file"); err == nil {
		t.Fatal("accepted a downgrade")
	}
}
