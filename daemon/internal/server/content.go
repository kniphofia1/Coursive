package server

import (
	"io"
	"net/http"
	"os"
	"runtime"
	"time"
)

// Darwin can reject sendfile after net/http has sent the first 512 bytes
// under a network sandbox. Keep byte ranges and seeking, but hide the file
// descriptor from the fast path on these systems.
func serveContent(w http.ResponseWriter, r *http.Request, name string, modified time.Time, src io.ReadSeeker) {
	if runtime.GOOS == "darwin" || runtime.GOOS == "ios" {
		src = struct{ io.ReadSeeker }{src}
	}
	http.ServeContent(w, r, name, modified, src)
}

func serveFile(w http.ResponseWriter, r *http.Request, abs string) {
	f, err := os.Open(abs)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	defer f.Close()
	info, err := f.Stat()
	if err != nil || !info.Mode().IsRegular() {
		http.NotFound(w, r)
		return
	}
	serveContent(w, r, info.Name(), info.ModTime(), f)
}
