package datasync

import (
	"bytes"
	"context"
	"errors"
	"net/http"
	"os"
	"testing"
	"time"
)

func TestNormalizeWebDAVKeepsEscapedPathSegments(t *testing.T) {
	const origin = "https://example.test"
	for input, want := range map[string]string{
		"/library%2Farchive":        origin + "/library%2Farchive/",
		"/library/archive":          origin + "/library/archive/",
		"/library//archive":         origin + "/library//archive/",
		"/workspace/old/../archive": origin + "/workspace/archive/",
		"":                          origin + "/",
	} {
		address, folder, err := normalize(origin+input, "Handouts")
		if address != want || folder != "Handouts" || err != nil {
			t.Fatalf("normalized %q to %q, %q, %v", input, address, folder, err)
		}
	}
}

func TestWebDAVConfigurePreservesUnreadableSavedPassword(t *testing.T) {
	d := newDevice(t)
	server := davServerForAccounts(t, map[string]string{"me": "secret"})
	connect(t, d, server.URL, false)
	before, err := os.ReadFile(d.path())
	if err != nil {
		t.Fatal(err)
	}
	reopened := &Service{Roots: d.Roots, Seal: d.Seal, Unseal: func(string) (string, error) {
		return "unusable", errors.New("fixture key unavailable")
	}}
	_, err = reopened.Configure(t.Context(), Settings{URL: server.URL + "/dav", User: "me"})
	if !errors.Is(err, errStoredPassword) {
		t.Fatalf("configure = %v", err)
	}
	if saved, err := os.ReadFile(d.path()); err != nil || !bytes.Equal(before, saved) {
		t.Fatalf("failed configuration changed the saved settings: %v", err)
	}
	if _, err := reopened.Sync(t.Context()); !errors.Is(err, errStoredPassword) {
		t.Fatalf("sync = %v", err)
	}
	// Sync records its status, but the connection still owns the old sealed value.
	if status := reopened.Status(); !status.HasPassword {
		t.Fatal("saved credential is absent")
	}
	afterSettings := &Service{Roots: d.Roots, Unseal: d.Unseal}
	if pass, err := afterSettings.webdavPassword(server.URL+"/dav/", "me", nil); pass != "secret" || err != nil {
		t.Fatal("saved credential did not survive")
	}
}

func TestWebDAVPasswordFollowsItsAddressAndAccount(t *testing.T) {
	current := davServerForAccounts(t, map[string]string{"me": "secret", "guest": ""}).URL
	other := davServerForAccounts(t, map[string]string{"me": ""}).URL
	for _, flow := range []struct {
		name string
		run  func(context.Context, *Service, Settings) error
	}{
		{"webdav", func(ctx context.Context, s *Service, in Settings) error {
			_, err := s.Configure(ctx, in)
			return err
		}},
		{"folder", func(ctx context.Context, s *Service, in Settings) error {
			in.Kind = "folder"
			_, err := s.Configure(ctx, in)
			return err
		}},
	} {
		t.Run(flow.name, func(t *testing.T) {
			empty := ""
			for _, attempt := range []struct {
				name, base, user string
				password         *string
				wantsChallenge   bool
			}{
				{"same owner and new collection", current + "/dav/", " me ", nil, false},
				{"new address", other + "/dav", "me", nil, false},
				{"new account", current + "/dav", "guest", nil, false},
				{"explicit empty password", current + "/dav", "me", &empty, true},
			} {
				t.Run(attempt.name, func(t *testing.T) {
					d := newDevice(t)
					connect(t, d, current, false)
					d.write(t, "library/"+testContent+"courses/pilot/course.json", `{"id":"pilot"}`, time.Hour)
					err := flow.run(t.Context(), d.Service, Settings{
						URL: attempt.base, User: attempt.user, Pass: attempt.password,
						Folder: "Another collection",
					})
					if attempt.wantsChallenge {
						var response *HTTPError
						if !errors.As(err, &response) || response.Status != http.StatusUnauthorized {
							t.Fatalf("blank password did not get the expected authentication challenge: %v", err)
						}
						if st := d.Status(); !st.HasPassword || st.User != "me" || st.URL != current+"/dav/" {
							t.Fatalf("a rejected attempt changed the saved connection: %+v", st)
						}
						return
					}
					if err != nil {
						t.Fatalf("connection did not use the expected credentials: %v", err)
					}
					if flow.name == "preview" {
						if st := d.Status(); !st.HasPassword || st.User != "me" || st.URL != current+"/dav/" {
							t.Fatalf("preview changed the saved connection: %+v", st)
						}
					}
				})
			}
		})
	}
}
