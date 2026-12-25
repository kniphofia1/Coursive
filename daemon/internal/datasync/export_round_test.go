package datasync

import (
	"archive/zip"
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"io"
	"os"
	"path/filepath"
	"testing"
	"testing/synctest"
	"time"
)

type archiveWriter func([]byte) (int, error)

func (w archiveWriter) Write(p []byte) (int, error) { return w(p) }

func TestExportFencesSyncRound(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		const name = testContent + "export.md"
		s, _ := folderWithIncomingFile(t, name)
		writeFolderTest(t, s.Roots.Library, name, "old")
		// The incoming version must win over the untracked local copy.
		path := filepath.Join(s.Roots.Library, name)
		if err := os.Chtimes(path, time.Unix(1, 0), time.Unix(1, 0)); err != nil {
			t.Fatal(err)
		}
		ctx, cancel := context.WithTimeout(t.Context(), time.Minute)
		defer cancel()
		transfer, resume := make(chan struct{}), make(chan struct{})
		s.Publish = func(kind string, data any) {
			if kind == "sync_progress" && data.(*Progress).Step == "接收并校验文件" {
				close(transfer)
				select {
				case <-resume:
				case <-ctx.Done():
				}
			}
		}
		synced := make(chan error, 1)
		go func() { _, err := s.Sync(ctx); synced <- err }()
		select {
		case <-transfer:
		case err := <-synced:
			t.Fatalf("transfer never reached: %v", err)
		case <-ctx.Done():
			t.Fatal(ctx.Err())
		}
		s.mu.Lock()
		round := s.roundDone
		s.mu.Unlock()
		if round == nil || !s.control.TryLock() {
			t.Fatal("expected an admitted round with control released")
		}
		s.control.Unlock()

		done := make(chan error, 1)
		waiting, stop := context.WithCancel(ctx)
		go func() { done <- s.Export(waiting, io.Discard, false) }()
		synctest.Wait()
		stop()
		if err := <-done; !errors.Is(err, context.Canceled) {
			t.Fatalf("export did not wait for the round: %v", err)
		}
		if !s.control.TryLock() {
			t.Fatal("cancelled export retained control")
		}
		s.control.Unlock()

		var buf bytes.Buffer
		writing, finish := make(chan struct{}), make(chan struct{})
		writer := archiveWriter(func(p []byte) (int, error) {
			if buf.Len() == 0 {
				close(writing)
				select {
				case <-finish:
				case <-ctx.Done():
					return 0, ctx.Err()
				}
			}
			return buf.Write(p)
		})
		go func() { done <- s.Export(ctx, writer, false) }()
		synctest.Wait()
		select {
		case <-writing:
			t.Fatal("archive written during transfer")
		default:
		}
		if err := s.WaitForLibraryWrite(ctx, func() error { return nil }); err != nil {
			t.Fatal(err)
		}
		close(resume)
		select {
		case <-writing:
		case err := <-done:
			t.Fatalf("no archive: %v", err)
		case <-ctx.Done():
			t.Fatal(ctx.Err())
		}
		select {
		case <-round:
		default:
			t.Fatal("export started before round completion")
		}
		if err := <-synced; err != nil {
			t.Fatal(err)
		}
		if _, err := s.Sync(ctx); !errors.Is(err, ErrBusy) {
			t.Fatalf("sync during ZIP output: %v", err)
		}
		close(finish)
		if err := <-done; err != nil {
			t.Fatal(err)
		}
		zr, err := zip.NewReader(bytes.NewReader(buf.Bytes()), int64(buf.Len()))
		if err != nil {
			t.Fatal(err)
		}
		var manifest BackupManifest
		raw, err := zr.Open(manifestName)
		if err != nil {
			t.Fatal(err)
		}
		defer raw.Close()
		if err = json.NewDecoder(raw).Decode(&manifest); err != nil {
			t.Fatal(err)
		}
		key := "library/" + name
		f, err := zr.Open(key)
		if err != nil {
			t.Fatal(err)
		}
		defer f.Close()
		body, err := io.ReadAll(f)
		if err != nil || string(body) != "incoming" {
			t.Fatalf("archived %q: %v", body, err)
		}
		zipInfo, err := f.Stat()
		if err != nil {
			t.Fatal(err)
		}
		local, err := os.Stat(path)
		if err != nil {
			t.Fatal(err)
		}
		entry := manifest.Files[key]
		if entry.Size != int64(len(body)) || zipInfo.Size() != entry.Size || entry.MTime != local.ModTime().UnixMilli() || zipInfo.ModTime().Unix() != local.ModTime().Unix() {
			t.Fatalf("manifest %+v, zip %v, installed %v", entry, zipInfo, local)
		}
	})
}
