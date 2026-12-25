package datasync

import (
	"bytes"
	"context"
	"crypto/sha256"
	"fmt"
	"io"
	"math/rand/v2"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

// Exercise the real file transport and persistence. Only the selected PUT
// crosses the fault boundary, so a failing seed can be replayed in isolation.
func TestThreePlatformWebDAVFaults(t *testing.T) {
	for _, seed := range []uint64{183, 5009, 9003, 20261219} {
		t.Run(fmt.Sprint(seed), func(t *testing.T) {
			rng := rand.New(rand.NewPCG(seed, 1))
			peers, _ := platformExchange(t, "WebDAV")
			settlePeers(t, peers, rng.Perm(3))
			faults := []int{403, 404, 409, 412, 423, 429, 500, 503, 507, -1, -2, -3, -4, -5, -6, -7}
			for _, idx := range rng.Perm(len(faults)) {
				code := faults[idx]
				order := rng.Perm(3)
				owner := peers[order[0]]
				p := fmt.Sprintf("library/%snotes/fault-%d.md", testContent, code)
				want := fmt.Sprintf("seed %d payload %d", seed, code)
				owner.write(t, p, want, 0)
				var hit atomic.Bool
				owner.HC = &http.Client{Transport: webdavRoundTrip(func(r *http.Request) (*http.Response, error) {
					if code == -7 && hit.Load() && r.Method == "GET" && strings.Contains(r.URL.Path, "/objects/") {
						return &http.Response{StatusCode: 404, Header: make(http.Header), Body: http.NoBody, Request: r}, nil
					}
					if r.Method != "PUT" || !strings.Contains(r.URL.Path, "/objects/") || !hit.CompareAndSwap(false, true) {
						return http.DefaultTransport.RoundTrip(r)
					}
					defer r.Body.Close()
					switch code {
					case -1:
						return nil, context.DeadlineExceeded
					case -2:
						return nil, io.ErrUnexpectedEOF
					case -3:
						resp, e := http.DefaultTransport.RoundTrip(r)
						if e != nil {
							return nil, e
						}
						resp.Body.Close()
						return nil, io.ErrUnexpectedEOF // committed, acknowledgement lost
					case -4, -5, -6, -7:
						b, e := io.ReadAll(r.Body)
						if e != nil {
							return nil, e
						}
						write := func(payload []byte) (*http.Response, error) {
							req := r.Clone(r.Context())
							req.Body = io.NopCloser(bytes.NewReader(payload))
							req.ContentLength = int64(len(payload))
							return http.DefaultTransport.RoundTrip(req)
						}
						if code == -4 {
							return write(b[:len(b)/2])
						}
						if code == -5 {
							dup, e := write(b)
							if e != nil {
								return nil, e
							}
							dup.Body.Close()
						}
						resp, e := write(b)
						if e == nil {
							resp.Header.Del("ETag")
							if code == -6 {
								resp.Header.Set("ETag", `W/"weak"`)
							}
						}
						return resp, e
					default:
						return &http.Response{StatusCode: code, Header: make(http.Header), Body: http.NoBody, Request: r}, nil
					}
				})}
				res, err := owner.Sync(t.Context())
				owner.HC = nil
				if !hit.Load() || owner.read(p) != want {
					t.Fatalf("fault %d not injected or local edit lost", code)
				}
				if (code == -4 || code == -7) && err == nil && !res.Partial {
					t.Fatal("unverified PUT reported success")
				}
				if code > 0 && code != 403 && code != 404 && code != 409 && code != 423 && err == nil && !res.Partial {
					t.Fatalf("%d reported success", code)
				}
				// Reopen from persisted settings and clocks, withholding the third
				// replica until the writer has recovered.
				fresh := newDevice(t)
				fresh.Roots = owner.Roots
				peers[order[0]] = fresh
				fresh.sync(t)
				for _, i := range order[1:] {
					peers[i].sync(t)
				}
				for _, d := range peers {
					if got := d.read(p); got != want {
						t.Fatalf("fault %d: got %q", code, got)
					}
				}
				t.Logf("fault=%d order=%v recovered", code, order)
			}
			const path = "library/" + testContent + "notes/race.md"
			peers[0].write(t, path, "base", time.Hour)
			settlePeers(t, peers, rng.Perm(3))
			abs, _ := peers[0].Roots.Abs(path)
			if err := os.Remove(abs); err != nil {
				t.Fatal(err)
			}
			// A later tombstone wins by contract but the displaced edit must
			// still be byte-identical in the editing replica's recovery area.
			peers[2].write(t, path, "offline edit", time.Minute)
			settlePeers(t, peers, rng.Perm(3))
			for _, d := range peers {
				if got := d.read(path); got != "<missing>" {
					t.Fatalf("deletion did not converge: %q", got)
				}
			}
			sum := sha256.Sum256([]byte("offline edit"))
			recovery := filepath.Join(peers[2].Roots.Library, TrashDir, fmt.Sprintf("folder-%x", sum[:6]), path)
			if b, e := os.ReadFile(recovery); e != nil || string(b) != "offline edit" {
				t.Fatal("lost offline edit", e)
			}
		})
	}
}

func TestWebDAVVerifiesConcurrentObjectRewrite(t *testing.T) {
	peers, _ := platformExchange(t, "WebDAV")
	s := peers[0].Service
	body := []byte("shared upgrade input")
	name := "objects/" + sum(body)
	var reads atomic.Int32
	s.HC = &http.Client{Transport: webdavRoundTrip(func(r *http.Request) (*http.Response, error) {
		// The other upgrader opened the same object for an in-place PUT.
		// A new GET sees its completed bytes.
		if r.Method == http.MethodGet && strings.HasSuffix(r.URL.Path, name) && reads.Add(1) == 1 {
			return &http.Response{StatusCode: 200, Header: make(http.Header), Body: io.NopCloser(bytes.NewReader(body[:3])), Request: r}, nil
		}
		return http.DefaultTransport.RoundTrip(r)
	})}
	f, err := s.folderStorage(s.cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer f.close()
	if err := f.put(t.Context(), name, bytes.NewReader(body)); err != nil || reads.Load() != 2 {
		t.Fatalf("publication must re-read and verify the complete object: reads=%d, err=%v", reads.Load(), err)
	}
}

func TestWebDAVRejectsUnsizedObjectBeforePut(t *testing.T) {
	peers, _ := platformExchange(t, "WebDAV")
	s := peers[0].Service
	var puts atomic.Int32
	s.HC = &http.Client{Transport: webdavRoundTrip(func(r *http.Request) (*http.Response, error) {
		if r.Method == http.MethodPut {
			puts.Add(1)
		}
		return http.DefaultTransport.RoundTrip(r)
	})}
	f, err := s.folderStorage(s.cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer f.close()
	data := []byte("unverified object")
	if err := f.put(t.Context(), "objects/"+sum(data), io.LimitReader(bytes.NewReader(data), int64(len(data)))); err == nil || puts.Load() != 0 {
		t.Fatalf("unknown size must fail before publication: puts=%d err=%v", puts.Load(), err)
	}
}

func TestWebDAVLargeObjectSurvivesLongRewrite(t *testing.T) {
	peers, _ := platformExchange(t, "WebDAV")
	s := peers[0].Service
	body := bytes.Repeat([]byte("x"), 2<<20)
	name := "objects/" + sum(body)
	var reads atomic.Int32
	s.HC = &http.Client{Transport: webdavRoundTrip(func(r *http.Request) (*http.Response, error) {
		if r.Method == http.MethodGet && strings.HasSuffix(r.URL.Path, name) && reads.Add(1) <= 7 {
			return &http.Response{StatusCode: 200, Header: make(http.Header), Body: io.NopCloser(bytes.NewReader(body[:3])), Request: r}, nil
		}
		return http.DefaultTransport.RoundTrip(r)
	})}
	f, err := s.folderStorage(s.cfg)
	if err != nil {
		t.Fatal(err)
	}
	defer f.close()
	if err := f.put(t.Context(), name, bytes.NewReader(body)); err != nil || reads.Load() != 8 {
		t.Fatalf("gave up during concurrent rewrite: reads=%d err=%v", reads.Load(), err)
	}
}

func TestWebDAVRewriteWaitHonorsCancellation(t *testing.T) {
	ctx, cancel := context.WithCancel(t.Context())
	defer cancel()
	reads := 0
	err := verifyObjectPublication(ctx, 128<<20, func() error {
		reads++
		cancel()
		return errObjectMismatch
	})
	if err != context.Canceled || reads != 1 {
		t.Fatalf("read past cancellation: reads=%d err=%v", reads, err)
	}
}
