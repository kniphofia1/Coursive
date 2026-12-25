package canvas

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/portable"
)

// MediaRef only identifies content. Credentials, resolved streams, paths and
// timeline offsets never leave the receiver's device database.
type MediaRef struct {
	Kind     string `json:"kind"`
	ID       string `json:"id"`
	Provider string `json:"provider,omitempty"`
	Part     int    `json:"part,omitempty"`
	SHA256   string `json:"sha256,omitempty"`
	Sample   string `json:"sample_sha256_v1,omitempty"`
	Size     int64  `json:"size,omitempty"`
}

var (
	mediaToken   = regexp.MustCompile("^[A-Za-z0-9][A-Za-z0-9_.:-]{0,255}$")
	providerName = regexp.MustCompile("^[a-z][a-z0-9-]{0,63}(/[a-z][a-z0-9-]{0,63})?$")
	mediaDigest  = regexp.MustCompile("^[a-f0-9]{64}$")
	publicBV     = regexp.MustCompile("^BV[a-zA-Z0-9]{10}$")
	publicYT     = regexp.MustCompile("^[a-zA-Z0-9_-]{11}$")
)

func (m MediaRef) Valid() bool {
	if m.Part < 0 || m.Part > 10000 || m.Size < 0 || m.SHA256 != "" && !mediaDigest.MatchString(m.SHA256) ||
		m.Sample != "" && (!mediaDigest.MatchString(m.Sample) || m.Size == 0 || m.SHA256 == "") {
		return false
	}
	switch m.Kind {
	case "local":
		return m.ID == m.SHA256 && m.Provider == "" && m.Sample != "" && m.Part == 0
	case "public":
		return m.Provider == "bilibili" && publicBV.MatchString(m.ID) || m.Provider == "youtube" && publicYT.MatchString(m.ID) && m.Part == 0
	case "provider":
		return providerName.MatchString(m.Provider) && mediaToken.MatchString(m.ID) && m.Part == 0
	case "unresolved": // legacy recordings with neither bytes nor a source key
		return mediaDigest.MatchString(m.ID) && m.Provider == "" && m.Part == 0
	}
	return false
}

func (m MediaRef) key() string { return fmt.Sprintf("%s/%s/%s/%d", m.Kind, m.Provider, m.ID, m.Part) }

// sample-sha256-v1 hashes five equally spaced 1 MiB windows, including
// both ends. Small files use five overlapping windows. Only a full SHA-256
// comparison authorizes a new binding.
func sampleVideo(r io.ReaderAt, size int64) (string, error) {
	if size <= 0 {
		return "", ErrStudyInvalid
	}
	n := min(size, 1<<20)
	h := sha256.New()
	for i := int64(0); i < 5; i++ {
		at := (size-n)/4*i + ((size-n)%4*i)/4
		if _, e := io.CopyN(h, io.NewSectionReader(r, at, n), n); e != nil {
			return "", e
		}
	}
	return hex.EncodeToString(h.Sum(nil)), nil
}

func FingerprintVideo(ctx context.Context, f *os.File) (MediaRef, error) {
	st, e := f.Stat()
	if e != nil || !st.Mode().IsRegular() {
		return MediaRef{}, ErrStudyInvalid
	}
	sample, e := sampleVideo(f, st.Size())
	if e != nil {
		return MediaRef{}, e
	}
	hash := sha256.New()
	buf := make([]byte, 1<<20)
	for at := int64(0); at < st.Size(); {
		if e = ctx.Err(); e != nil {
			return MediaRef{}, e
		}
		n, e := f.ReadAt(buf[:min(int64(len(buf)), st.Size()-at)], at)
		if e != nil {
			return MediaRef{}, e
		}
		hash.Write(buf[:n])
		at += int64(n)
	}
	end, e := f.Stat()
	if e != nil || end.Size() != st.Size() || !end.ModTime().Equal(st.ModTime()) {
		return MediaRef{}, ErrStudyConflict
	}
	id := hex.EncodeToString(hash.Sum(nil))
	return MediaRef{Kind: "local", ID: id, SHA256: id, Sample: sample, Size: st.Size()}, nil
}

func (l *Service) mediaLibrary() string { return l.Native.Snapshot().Format.LibraryID }

func (l *Service) BindVideos(ctx context.Context, refs []MediaRef, path string, offset int64) (int, error) {
	if !filepath.IsAbs(path) || offset < -86400000 || offset > 86400000 {
		return 0, ErrStudyInvalid
	}
	wanted := map[string]MediaRef{}
	for _, m := range refs {
		if m.Valid() && m.SHA256 != "" {
			wanted[m.key()] = m
		}
	}
	if len(wanted) == 0 {
		return 0, ErrStudyInvalid
	}
	lib := l.mediaLibrary()
	count, visited := 0, 0
	match := func(file string, st fs.FileInfo) error {
		if !portable.IsVideoFile(file) || !st.Mode().IsRegular() {
			return nil
		}
		var candidates []MediaRef
		for _, m := range wanted {
			if m.Size == 0 || m.Size == st.Size() {
				candidates = append(candidates, m)
			}
		}
		if len(candidates) == 0 {
			return nil
		}
		f, e := os.Open(file)
		if e != nil {
			return e
		}
		defer f.Close()
		opened, e := f.Stat()
		if e != nil || !os.SameFile(st, opened) {
			return ErrStudyConflict
		}
		sample, e := sampleVideo(f, st.Size())
		if e != nil {
			return e
		}
		var actual MediaRef
		var matches []MediaRef
		for _, m := range candidates {
			if m.Sample != "" && sample != m.Sample {
				continue
			}
			if actual.ID == "" {
				actual, e = FingerprintVideo(ctx, f)
				if e != nil {
					return e
				}
			}
			if actual.SHA256 != m.SHA256 {
				continue
			}
			matches = append(matches, m)
		}
		if len(matches) == 0 {
			return nil
		}
		// Keep file hashing outside the transaction. Multiple source identities
		// can share one upload and must either all commit or all roll back.
		tx, e := l.Store.DB.BeginTx(ctx, nil)
		if e != nil {
			return e
		}
		defer tx.Rollback()
		for _, m := range matches {
			_, e = tx.ExecContext(ctx, `INSERT INTO device.media_bindings(library_id,media_id,path,sha256,sample_sha256,size,offset_ms)
    VALUES(?,?,?,?,?,?,?) ON CONFLICT(library_id,media_id) DO UPDATE SET path=excluded.path,sha256=excluded.sha256,sample_sha256=excluded.sample_sha256,size=excluded.size,offset_ms=excluded.offset_ms`,
				lib, m.key(), file, actual.SHA256, actual.Sample, actual.Size, offset)
			if e != nil {
				return e
			}
		}
		if e = tx.Commit(); e != nil {
			return e
		}
		count += len(matches)
		for _, m := range matches {
			delete(wanted, m.key())
		}
		return nil
	}
	err := filepath.WalkDir(path, func(file string, d fs.DirEntry, err error) error {
		if err != nil {
			return err
		}
		if ctx.Err() != nil {
			return ctx.Err()
		}
		if d.Type()&os.ModeSymlink != 0 {
			return nil
		}
		if d.IsDir() {
			if file != path && strings.HasPrefix(d.Name(), ".") {
				return filepath.SkipDir
			}
			return nil
		}
		visited++
		if visited > 100000 {
			return ErrStudyLimit
		}
		st, e := d.Info()
		if e != nil {
			return e
		}
		if e = match(file, st); e != nil {
			return e
		}
		if len(wanted) == 0 {
			return filepath.SkipAll
		}
		return nil
	})
	return count, err
}

func (l *Service) BoundVideo(ctx context.Context, m MediaRef) (*os.File, int64, error) {
	var name, full, sample string
	var size, offset int64
	if !m.Valid() || m.SHA256 == "" && m.Kind != "public" && m.Kind != "provider" && m.Kind != "unresolved" {
		return nil, 0, os.ErrNotExist
	}
	e := l.Store.DB.QueryRowContext(ctx, "SELECT path,sha256,sample_sha256,size,offset_ms FROM device.media_bindings WHERE library_id=? AND media_id=?", l.mediaLibrary(), m.key()).Scan(&name, &full, &sample, &size, &offset)
	if e != nil || !mediaDigest.MatchString(full) || m.SHA256 != "" && full != m.SHA256 || m.Sample != "" && sample != m.Sample {
		return nil, 0, os.ErrNotExist
	}
	info, e := os.Lstat(name)
	if e != nil || !info.Mode().IsRegular() || info.Size() != size {
		return nil, 0, os.ErrNotExist
	}
	f, e := os.Open(name)
	if e != nil {
		return nil, 0, e
	}
	st, e := f.Stat()
	if e != nil || !os.SameFile(info, st) {
		f.Close()
		return nil, 0, ErrStudyConflict
	}
	got, e := sampleVideo(f, size)
	if e != nil || got != sample {
		f.Close()
		return nil, 0, errors.New("视频指纹已变化，请重新关联")
	}
	return f, offset, nil
}

// Forget only revokes this device's binding. Never delete the file or publish
// an object deletion to a replication target.
func (l *Service) ForgetVideo(ctx context.Context, m MediaRef) error {
	_, err := l.Store.DB.ExecContext(ctx, "DELETE FROM device.media_bindings WHERE library_id=? AND media_id=?", l.mediaLibrary(), m.key())
	return err
}
