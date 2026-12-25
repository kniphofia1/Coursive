package server

import (
	"bytes"
	"net/http/httptest"
	"os"
	"testing"
)

func TestSpacesGETDoesNotCreateOwnership(t *testing.T) {
	s := folderIntegratedServer(t, t.TempDir())
	h := s.Handler()
	get := func(want int) {
		t.Helper()
		r := httptest.NewRequest("GET", "/api/spaces", nil)
		r.Header.Set("Authorization", "Bearer "+s.Token)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != want {
			t.Fatalf("%d: %s", w.Code, w.Body.String())
		}
	}
	dir := s.Lib.Native.Snapshot().Personal().Dir()
	file := s.Lib.Abs(dir + "/space.json")
	before, err := os.ReadFile(file)
	if err != nil {
		t.Fatal(err)
	}
	get(200)
	get(200)
	after, err := os.ReadFile(file)
	if err != nil || !bytes.Equal(before, after) {
		t.Fatal("GET changed native catalog", err)
	}
	if _, e := os.Stat(s.Lib.Abs("spaces/ownership.json")); !os.IsNotExist(e) {
		t.Fatal(e)
	}
}
