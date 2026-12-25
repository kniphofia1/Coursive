package cloudsync

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"strings"
	"testing"
)

func TestMissingBatchBindsOneObjectDirectory(t *testing.T) {
	root, err := os.OpenRoot(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	defer root.Close()
	h := Handler{Root: root, Token: "fixture"}
	prefix := strings.Repeat("a", 64)
	check := func(want int, files map[string]int64, absent ...string) {
		t.Helper()
		body, err := json.Marshal(files)
		if err != nil {
			t.Fatal(err)
		}
		r := httptest.NewRequest(http.MethodPost, "/v1/"+prefix+"/missing", strings.NewReader(string(body)))
		r.Header.Set("Authorization", "Bearer "+h.Token)
		w := httptest.NewRecorder()
		h.ServeHTTP(w, r)
		if w.Code != want {
			t.Fatalf("status %d, want %d", w.Code, want)
		}
		if want != 200 {
			return
		}
		var got []string
		if json.Unmarshal(w.Body.Bytes(), &got) != nil || got == nil || len(got) != len(absent) {
			t.Fatal(w.Body.String())
		}
		for i, hash := range absent {
			if got[i] != hash {
				t.Fatal(got)
			}
		}
	}
	present, missing := strings.Repeat("1", 64), strings.Repeat("2", 64)
	check(200, map[string]int64{present: 3}, present)
	check(400, map[string]int64{"../bad": 1})
	dir := prefix + "/objects/"
	if err := root.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	if err := root.WriteFile(dir+present, []byte("abc"), 0600); err != nil {
		t.Fatal(err)
	}
	check(200, map[string]int64{present: 3, missing: 1}, missing)
	check(200, map[string]int64{present: 3})
	check(409, map[string]int64{present: 0})
	check(400, map[string]int64{missing: -1})
	if err := root.Symlink(present, dir+missing); err == nil {
		check(409, map[string]int64{missing: 3})
	}
}
