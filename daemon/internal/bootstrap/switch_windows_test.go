package bootstrap

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"math/rand/v2"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"golang.org/x/sys/windows"

	"github.com/walkerkiller/coursive/daemon/internal/testfixture/v4"
)

// Run the external daemon and Node host on a disposable NTFS volume. The
// client deliberately withholds FILE_SHARE_DELETE, like a local decoder.
func TestNTFSSwitch(t *testing.T) {
	if os.Getenv("COURSIVE_NTFS_QA") != "1" {
		t.Skip("requires an isolated Windows build and agent")
	}
	base, err := os.Getwd()
	if err != nil {
		t.Fatal(err)
	}
	if !strings.EqualFold(filepath.Clean(os.TempDir()), base) || !strings.EqualFold(os.Getenv("USERPROFILE"), base) {
		t.Fatal("isolated temp and profile required")
	}
	root, source, data := v4.Build(t), v4.Build(t), t.TempDir()
	node, err := exec.LookPath("node.exe")
	if err != nil {
		t.Fatal(err)
	}
	port := func() string {
		for range 50 {
			p := fmt.Sprint(49152 + rand.IntN(16384))
			if l, e := net.Listen("tcp", "127.0.0.1:"+p); e == nil {
				l.Close()
				return p
			}
		}
		t.Fatal("no high loopback port available")
		return ""
	}
	daemonPort, agentPort := port(), port()
	for agentPort == daemonPort {
		agentPort = port()
	}
	t.Setenv("COURSIVE_AGENT_PORT", agentPort)
	cmd := exec.CommandContext(t.Context(), filepath.Join(base, "coursive-daemon.exe"), "-addr", "127.0.0.1:"+daemonPort, "-data", data, "-library", root, "-node", node, "-agent", filepath.Join(base, "agent", "src", "host.mjs"), "-exit-on-stdin-eof")
	out, err := cmd.StdoutPipe()
	if err != nil {
		t.Fatal(err)
	}
	in, err := cmd.StdinPipe()
	if err != nil {
		t.Fatal(err)
	}
	cmd.Stderr = os.Stderr
	if err = cmd.Start(); err != nil {
		t.Fatal(err)
	}
	defer func() {
		in.Close()
		if err := cmd.Wait(); err != nil {
			t.Error(err)
		}
	}()
	line, err := bufio.NewReader(out).ReadString('\n')
	var info Ready
	if err != nil || !strings.HasPrefix(line, "COURSIVE_READY ") || json.Unmarshal([]byte(strings.TrimPrefix(line, "COURSIVE_READY ")), &info) != nil || info.Library != root || info.Data != data || info.Port < 49152 || info.Token == "" {
		t.Fatal("invalid readiness handshake", err)
	}
	t.Logf("isolated loopback port=%d", info.Port)
	client := &http.Client{Timeout: 10 * time.Second, Transport: &http.Transport{}}
	defer client.CloseIdleConnections()
	call := func(path string, body any) (Status, int) {
		t.Helper()
		method := "GET"
		var b []byte
		if body != nil {
			method = "POST"
			b, err = json.Marshal(body)
			if err != nil {
				t.Fatal(err)
			}
		}
		req, err := http.NewRequestWithContext(t.Context(), method, fmt.Sprintf("http://127.0.0.1:%d%s", info.Port, path), bytes.NewReader(b))
		if err != nil {
			t.Fatal(err)
		}
		req.Header.Set("Authorization", "Bearer "+info.Token)
		req.Header.Set("Content-Type", "application/json")
		res, err := client.Do(req)
		if err != nil {
			t.Fatal(err)
		}
		defer res.Body.Close()
		var s Status
		if path == "/agent/sessions" {
			io.Copy(io.Discard, res.Body)
		} else if res.StatusCode/100 != 2 || json.NewDecoder(res.Body).Decode(&s) != nil || s.Error != "" {
			t.Fatalf("%s returned %d %s", path, res.StatusCode, s.Error)
		}
		return s, res.StatusCode
	}
	wait := func(state string, epoch uint64) Status {
		t.Helper()
		until := time.Now().Add(45 * time.Second)
		for time.Now().Before(until) {
			s, _ := call("/api/upgrade/status", nil)
			if s.State == state && s.Epoch == epoch {
				return s
			}
			if state != "active" || epoch == 1 {
				time.Sleep(10 * time.Millisecond)
			}
		}
		t.Fatalf("timeout waiting for %s %d", state, epoch)
		return Status{}
	}
	agent := func() {
		for range 100 {
			_, code := call("/agent/sessions", nil)
			if code == 200 {
				t.Log("agent ready")
				return
			}
			time.Sleep(200 * time.Millisecond)
		}
		t.Fatal("agent not ready")
	}
	first := wait("active", 1)
	if !first.Verified {
		t.Fatal("initial generation unverified")
	}
	agent()
	input := map[string]string{"source": source}
	call("/api/upgrade/preflight", input)
	files := map[string]string{}
	err = filepath.WalkDir(filepath.Join(root, "spaces"), func(path string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		ext := strings.ToLower(filepath.Ext(path))
		if !d.IsDir() && (ext == ".pdf" || ext == ".mp4") {
			files[ext] = path
		}
		return nil
	})
	if err != nil || len(files) != 2 {
		t.Fatal("missing media", err)
	}
	handles := map[string]windows.Handle{}
	releaseForLibrarySwitch := func() {
		for ext, h := range handles {
			if e := windows.CloseHandle(h); e != nil {
				t.Fatal(e)
			}
			delete(handles, ext)
		}
	}
	defer releaseForLibrarySwitch()
	for _, ext := range []string{".mp4", ".pdf"} {
		path := files[ext]
		p, e := windows.UTF16PtrFromString(path)
		if e != nil {
			t.Fatal(e)
		}
		h, e := windows.CreateFile(p, windows.GENERIC_READ, windows.FILE_SHARE_READ, nil, windows.OPEN_EXISTING, windows.FILE_ATTRIBUTE_NORMAL, 0)
		if e != nil {
			t.Fatal(e)
		}
		handles[ext] = h
		var n uint32
		if e = windows.ReadFile(h, make([]byte, 16), &n, nil); e != nil || n != 16 {
			t.Fatal("read", e)
		}
		t.Log(ext[1:], "open")
	}
	op, _ := call("/api/upgrade/start", input)
	if s := wait("quiescing", 1); s.Operation == "" || s.Operation != op.Operation {
		t.Fatal("operation mismatch")
	}
	for _, path := range files {
		p, _ := windows.UTF16PtrFromString(path)
		h, e := windows.CreateFile(p, windows.DELETE, windows.FILE_SHARE_READ|windows.FILE_SHARE_WRITE|windows.FILE_SHARE_DELETE, nil, windows.OPEN_EXISTING, 0, 0)
		if e == nil {
			windows.CloseHandle(h)
		}
		if !errors.Is(e, windows.ERROR_SHARING_VIOLATION) {
			t.Fatal("negative control did not block deletion", e)
		}
	}
	t.Log("quiescing: both open handles deny deletion")
	releaseForLibrarySwitch()
	t.Log("releaseForLibrarySwitch: closed both handles")
	call("/api/upgrade/"+op.Operation+"/quiesced", map[string]bool{"ready": true})
	old, renamed := root+".previous-1", root+".retired"
	next := wait("active", 2)
	observed := time.Now()
	// No polling, sleep or recovery after observing the active generation.
	if err = os.Rename(old, renamed); err != nil {
		t.Fatal(err)
	}
	elapsed := time.Since(observed)
	if err = os.RemoveAll(renamed); err != nil {
		t.Fatal(err)
	}
	if _, err = os.Stat(renamed); !os.IsNotExist(err) || !next.Verified || next.LibraryID == "" {
		t.Fatal("invalid switch", err)
	}
	t.Logf("switched epoch=2 rename=%s delete=%s handles=%d", elapsed, time.Since(observed), len(handles))
	agent()
}
