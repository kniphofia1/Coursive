package server

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/jobs"
)

func mustJSON(t *testing.T, v any) []byte {
	t.Helper()
	b, err := json.Marshal(v)
	if err != nil {
		t.Fatal(err)
	}
	return b
}

func TestRecordingFolderChoiceIsCheckedServedAndPrivate(t *testing.T) {
	s := folderIntegratedServer(t, t.TempDir())
	seedCourse(t, s, "pilot", "Pilot")
	seedLecture(t, s, "pilot", "one", "One")
	s.Jobs = jobs.New(s.St, s.Lib, nil, nil, nil, s.Bus)
	handler := s.Handler()
	call := func(method, path, body string, header ...string) *httptest.ResponseRecorder {
		t.Helper()
		req := httptest.NewRequest(method, path, strings.NewReader(body))
		req.Header.Set("Authorization", "Bearer "+s.Token)
		for i := 0; i+1 < len(header); i += 2 {
			req.Header.Set(header[i], header[i+1])
		}
		out := httptest.NewRecorder()
		handler.ServeHTTP(out, req)
		return out
	}
	put := func(folder string) (recordingLocation, int) {
		t.Helper()
		body, _ := json.Marshal(map[string]string{"folder": folder})
		out := call(http.MethodPut, "/api/locations/recordings", string(body))
		var got recordingLocation
		if out.Code == http.StatusOK {
			if err := json.Unmarshal(out.Body.Bytes(), &got); err != nil {
				t.Fatal(err)
			}
		}
		return got, out.Code
	}
	parent, err := filepath.EvalSymlinks(t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	file := filepath.Join(parent, "file")
	if err := os.WriteFile(file, nil, 0600); err != nil {
		t.Fatal(err)
	}
	for _, refused := range []string{file, parent + "/child/..", s.Lib.Root, filepath.Join(s.Lib.Root, "spaces"), "relative", filepath.Join(parent, "absent")} {
		if _, code := put(refused); code != http.StatusBadRequest {
			t.Fatalf("folder %q = %d", refused, code)
		}
	}
	if out := call(http.MethodPut, "/api/settings", `{"recordings.folder":"/tmp"}`); out.Code != http.StatusBadRequest {
		t.Fatalf("ordinary settings changed the folder: %d", out.Code)
	}
	if _, err := os.Lstat(filepath.Join(s.Lib.Root, recordingFolderName)); !os.IsNotExist(err) {
		t.Fatalf("a refused folder was created: %v", err)
	}

	want := filepath.Join(parent, recordingFolderName)
	for _, chosen := range []string{parent, want} {
		got, code := put(chosen)
		if code != http.StatusOK || got.Folder != want || !got.Available || got.Count != 0 {
			t.Fatalf("choice %s = %+v, %d", chosen, got, code)
		}
	}
	if entries, err := os.ReadDir(want); err != nil || len(entries) != 0 {
		t.Fatalf("the check left files: %v, %v", entries, err)
	}
	if saved, err := s.St.Settings(t.Context()); err != nil || string(saved[recordingFolderSetting]) != string(mustJSON(t, want)) {
		t.Fatalf("saved choice = %s, %v", saved[recordingFolderSetting], err)
	}

	err = s.Lib.DownloadVideo(t.Context(), "one", courses.LectureVideoMetadata{Stream: "screen"}, func(dest string, publish func(string) error) error {
		if err := os.WriteFile(dest+".part", []byte("0123456789"), 0o600); err != nil {
			return err
		}
		return publish(dest + ".part")
	})
	if err != nil {
		t.Fatal(err)
	}
	if out := call(http.MethodGet, "/api/lectures/one/recording", "", "Range", "bytes=2-4"); out.Code != http.StatusPartialContent || out.Body.String() != "234" {
		t.Fatalf("range = %d %q", out.Code, out.Body.String())
	}
	stream := s.localVideoStream(httptest.NewRequest(http.MethodGet, "http://127.0.0.1:1/", nil), "one")
	if stream == nil || !strings.Contains(stream.URL, "/api/lectures/one/recording") {
		t.Fatalf("offline stream = %+v", stream)
	}
	var detail struct {
		Assets []struct{ Kind, Path string }
	}
	if err := json.Unmarshal(call(http.MethodGet, "/api/lectures/one", "").Body.Bytes(), &detail); err != nil || len(detail.Assets) != 1 || detail.Assets[0].Kind != "video" || detail.Assets[0].Path != "" {
		t.Fatalf("lecture assets = %+v, %v", detail.Assets, err)
	}
	if got, code := put(""); code != http.StatusOK || got.Folder != "" || got.Count != 1 || got.Bytes != 10 {
		t.Fatalf("back to the library = %+v, %d", got, code)
	}
	if err := os.Remove(want); err == nil {
		t.Fatal("the recording is gone")
	}
	if err := os.Rename(want, want+" away"); err != nil {
		t.Fatal(err)
	}
	if out := call(http.MethodGet, "/api/lectures/one/recording", ""); out.Code != http.StatusNotFound {
		t.Fatalf("absent recording = %d", out.Code)
	}
}
