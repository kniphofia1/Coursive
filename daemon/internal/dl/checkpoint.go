package dl

import (
	"cmp"
	"encoding/json"
	"errors"
	"slices"
	"strconv"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

// Only a strong ETag can identify bytes across requests. Last-Modified
// alone has second precision. Locate the closing quote before the saved
// separator because an opaque ETag may itself contain pipes.
func (s *state) resumable() bool {
	tag, ok := strings.CutPrefix(s.Validator, `"`)
	if !ok {
		return false
	}
	_, tail, closed := strings.Cut(tag, `"`)
	return closed && strings.HasPrefix(tail, "|")
}

// Work stealing appends tails out of order. After sorting, the segments must
// partition the complete object and each cursor must belong to its segment.
func (s *state) validCoverage() bool {
	for _, part := range s.Segments {
		if part == nil {
			return false
		}
	}
	slices.SortFunc(s.Segments, func(a, b *segment) int { return cmp.Compare(a.Start, b.Start) })
	var next int64
	for _, part := range s.Segments {
		if part.Start != next || part.End < part.Start || part.End >= s.Total || part.Pos < part.Start || part.Pos > part.End+1 {
			return false
		}
		next = part.End + 1
	}
	return next == s.Total && next > 0
}

// Snapshot cursors before flushing. Advancing workers can only make the
// checkpoint conservative. A resume must never skip unsynced payload bytes.
func (j *job) checkpoint() error {
	j.mu.Lock()
	if j.st.Segments == nil {
		j.mu.Unlock()
		return nil
	}
	data, err := json.Marshal(j.st)
	j.mu.Unlock()
	if err != nil {
		return err
	}
	if err = j.f.Sync(); err != nil {
		return err
	}
	return filecommit.WriteFile(j.req.Dest+".part.json", data, 0600)
}

var errInvalidRange = errors.New("download response does not match the requested range")

// A successful 206 alone does not establish where the returned bytes belong.
func responseRange(header string) (start, end, total int64, ok bool) {
	unit, value, found := strings.Cut(header, " ")
	if !found || !strings.EqualFold(unit, "bytes") {
		return
	}
	interval, size, found := strings.Cut(value, "/")
	if !found {
		return
	}
	first, last, found := strings.Cut(interval, "-")
	if !found {
		return
	}
	decimal := func(s string) (int64, error) {
		n, err := strconv.ParseUint(s, 10, 63)
		return int64(n), err
	}
	start, a := decimal(first)
	end, b := decimal(last)
	total, c := decimal(size)
	ok = a == nil && b == nil && c == nil && start <= end && end < total
	return
}
