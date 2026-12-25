package datasync

import (
	"bytes"
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"testing/synctest"
	"time"
)

func folderWithIncomingFile(t *testing.T, name string) (*Service, string) {
	t.Helper()
	exchange := t.TempDir()
	a, root := folderFixture(t)
	configureTest(t, a, exchange)
	if strings.HasPrefix(name, testBoard) {
		writeTestBoard(t, root)
	}
	writeFolderTest(t, root, name, "incoming")
	runFolderTest(t, a)
	b, _ := folderFixture(t)
	if _, err := b.Configure(t.Context(), Settings{Kind: "folder", LocalFolder: exchange, Auto: true}); err != nil {
		t.Fatal(err)
	}
	return b, exchange
}

func receiveNoteBackup(t *testing.T, b *Service) string {
	t.Helper()
	a, root := folderFixture(t)
	writeFolderTest(t, root, testContent+"notes/backup.md", "restored")
	var archive bytes.Buffer
	if err := a.Export(t.Context(), &archive, false); err != nil {
		t.Fatal(err)
	}
	preview, err := b.Receive(t.Context(), &archive)
	if err != nil {
		t.Fatal(err)
	}
	return preview.ID
}

func TestSyncIndexYieldsToConfirmedWork(t *testing.T) {
	for _, op := range []string{"write", "restore"} {
		t.Run(op, func(t *testing.T) {
			synctest.Test(t, func(t *testing.T) {
				b, exchange := folderWithIncomingFile(t, testContent+"notes/new.md")
				var preview string
				if op == "restore" {
					preview = receiveNoteBackup(t, b)
				}
				started := make(chan struct{})
				b.Changed = func(ctx context.Context, scope RefreshScope) RefreshScope {
					if !b.Status().Running {
						return RefreshScope{}
					}
					close(started)
					<-ctx.Done()
					return scope
				}
				done := make(chan error, 1)
				go func() {
					_, err := b.Sync(t.Context())
					done <- err
				}()
				defer func() {
					if err := <-done; err != nil || b.Status().Last == nil || !b.Status().Last.Partial {
						t.Errorf("interrupted sync: %+v, %v", b.Status().Last, err)
					}
				}()
				<-started
				if _, err := b.Sync(t.Context()); err != ErrBusy {
					t.Fatalf("parallel sync admitted: %v", err)
				}
				began := time.Now()
				if op == "restore" {
					if _, err := b.Restore(t.Context(), preview, "merge"); err != nil {
						t.Fatal(err)
					}
					assertFolderBytes(t, b.Roots.Library, testContent+"notes/backup.md", "restored")
				} else {
					err := b.WaitForLibraryWrite(t.Context(), func() error {
						writeFolderTest(t, b.Roots.Library, testContent+"notes/confirmed.md", "confirmed")
						return nil
					})
					if err != nil {
						t.Fatal(err)
					}
					assertFolderBytes(t, b.Roots.Library, testContent+"notes/confirmed.md", "confirmed")
				}
				if time.Since(began) > 3*time.Second {
					t.Fatalf("confirmed work had to wait for the full index: %s", time.Since(began))
				}
				if _, err := os.Stat(filepath.Join(exchange, "devices", b.DeviceID()+".json")); !os.IsNotExist(err) {
					t.Fatalf("interrupted sync published its manifest: %v", err)
				}
			})
		})
	}
}

func TestConfirmedWriteQueuedDuringInstallDefersIndex(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		b, _ := folderWithIncomingFile(t, testContent+"notes/new.md")
		done := make(chan error, 1)
		b.ApplyFiles = func(apply func() error) error {
			go func() {
				done <- b.WaitForLibraryWrite(t.Context(), func() error {
					return os.WriteFile(filepath.Join(b.Roots.Library, testContent+"notes", "new.md"), []byte("edited"), 0600)
				})
			}()
			synctest.Wait()
			return apply()
		}
		b.Changed = func(ctx context.Context, scope RefreshScope) RefreshScope {
			<-ctx.Done()
			return scope
		}
		if r := runFolderTest(t, b); !r.Partial || r.Downloaded != 1 {
			t.Fatalf("sync did not finish installation before yielding: %+v", r)
		}
		if err := <-done; err != nil {
			t.Fatal(err)
		}
		assertFolderBytes(t, b.Roots.Library, testContent+"notes/new.md", "edited")
	})
}

func TestPendingAndIncomingFilesShareOneIndexBudget(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		b, exchange := folderWithIncomingFile(t, testContent+"notes/new.md")
		b.Changed = func(_ context.Context, scope RefreshScope) RefreshScope { return scope }
		if first := runFolderTest(t, b); !first.Partial {
			t.Fatal("expected an outstanding index")
		}
		peer, root := folderFixture(t)
		configureTest(t, peer, exchange)
		writeFolderTest(t, root, testContent+"notes/other.md", "other")
		runFolderTest(t, peer)
		b.Changed = func(ctx context.Context, scope RefreshScope) RefreshScope {
			select {
			case <-time.After(6 * time.Minute):
				return RefreshScope{}
			case <-ctx.Done():
				return scope
			}
		}
		start := time.Now()
		if r := runFolderTest(t, b); !r.Partial || r.Downloaded != 1 || time.Since(start) != 10*time.Minute {
			t.Fatalf("index budget across pending and new files: %+v after %s", r, time.Since(start))
		}
	})
}

func TestRepeatedIndexTimeoutsPauseAutomaticWorkUntilManualRecovery(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		b, _ := folderWithIncomingFile(t, testContent+"notes/new.md")
		if err := b.MarkPending(); err != nil {
			t.Fatal(err)
		}
		b.Changed = func(ctx context.Context, _ RefreshScope) RefreshScope {
			<-ctx.Done()
			// Even if the last reader swallowed cancellation, the receipt
			// must stay pending until a complete index succeeds.
			return RefreshScope{}
		}
		for i := 0; i < 3; i++ {
			r, err := b.Resume(t.Context())
			if err != nil || !r.Partial || r.At == 0 {
				t.Fatalf("attempt %d: %+v, %v", i+1, r, err)
			}
		}
		restarted := &Service{Roots: b.Roots, Changed: b.Changed}
		if last := restarted.Status().Last; last == nil || !strings.Contains(last.Error, "手动同步") {
			t.Fatalf("missing recovery instructions: %+v", last)
		}
		for _, run := range []func(context.Context) (Result, error){restarted.Resume, restarted.Flush} {
			if r, err := run(t.Context()); err != nil || r.At != 0 {
				t.Fatalf("paused import ran automatically: %+v, %v", r, err)
			}
		}
		restarted.Changed = func(context.Context, RefreshScope) RefreshScope { return RefreshScope{} }
		if retry := runFolderTest(t, restarted); retry.Partial || retry.Downloaded != 0 {
			t.Fatalf("manual retry failed: %+v", retry)
		}
		if r, err := restarted.Resume(t.Context()); err != nil || r.At == 0 || r.Partial {
			t.Fatalf("automatic sync did not resume: %+v, %v", r, err)
		}
	})
}

func TestPendingReadersRecoverBeforeExchangeAccess(t *testing.T) {
	for _, tc := range []struct {
		file string
		want RefreshScope
	}{
		{testContent + "notes/new.md", RefreshScope{Library: true}},

		{testBoard + "/study-assets/page.png", RefreshScope{Canvases: true}},
	} {
		t.Run(tc.file, func(t *testing.T) {
			b, _ := folderWithIncomingFile(t, tc.file)
			b.Changed = func(context.Context, RefreshScope) RefreshScope { return RefreshScope{} }
			b.ApplyFiles = func(apply func() error) error {
				if err := apply(); err != nil {
					return err
				}
				panic("interrupted after installation")
			}
			if first, err := b.Resume(t.Context()); err == nil || !first.Partial {
				t.Fatalf("expected interrupted receipt: %+v, %v", first, err)
			}
			assertFolderBytes(t, b.Roots.Library, tc.file, "incoming")
			var got RefreshScope
			offline := errors.New("exchange offline")
			restarted := &Service{Roots: b.Roots, Changed: func(_ context.Context, scope RefreshScope) RefreshScope {
				got = scope
				return RefreshScope{}
			}, AcquireFolder: func(string) (string, func(), error) {
				if got != tc.want {
					t.Errorf("reader refresh before transport: got %+v, want %+v", got, tc.want)
				}
				return "", nil, offline
			}}
			if _, err := restarted.Sync(t.Context()); !errors.Is(err, offline) {
				t.Fatalf("transport error lost: %v", err)
			}
		})
	}
}
