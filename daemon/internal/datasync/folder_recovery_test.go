package datasync

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"testing"
	"time"

	dp "github.com/walkerkiller/coursive/daemon/internal/displayprofile"
)

func TestFolderTimestampResolutionBelongsToVolume(t *testing.T) {
	whole := fileVersion{ID: fileID{7, 1}, Ctime: changeTimeTicks}
	fine := fileVersion{ID: fileID{7, 2}, Ctime: changeTimeTicks + 1}
	var volumes volumeCapabilities
	if volumes.supports(whole) || !volumes.supports(fine, whole) || !volumes.supports(whole) {
		t.Fatal("incorrect volume precision detection")
	}
	cache := &folderCache{Scope: folderScope{Working: fine.ID}}
	if !cache.accepts("library/note", whole) {
		t.Fatal("whole-second file excluded from verified volume")
	}
	whole.ID.Device++
	if volumes.supports(whole) || cache.accepts("library/note", whole) {
		t.Fatal("reused capability across mounts")
	}
	fine.ID.Inode = 0
	if volumes.supports(fine) || cache.accepts("library/note", fine) {
		t.Fatal("missing file identity accepted")
	}
}

func TestFolderRestartIdleAndProfileRecovery(t *testing.T) {
	s, exchange := autoFolder(t)
	image := []byte("GIF89a sample")
	p := dp.Default()
	p.Kind = "file"
	p.Value, _, _ = dp.ImageName(image)
	p.UpdatedAt = 1
	doc, _ := json.Marshal(p)
	writeFolderTest(t, s.Roots.Data, "profile/"+p.Value, string(image))
	writeFolderTest(t, s.Roots.Data, "profile/"+dp.Document, string(doc))
	runFolderTest(t, s)
	restart := func() *Service { return &Service{Roots: s.Roots} }
	resumed := restart()
	if r, err := resumed.Resume(t.Context()); err != nil || r.At != 0 || resumed.idle == nil {
		t.Fatalf("restart ran a transfer: %+v %v", r, err)
	}
	writeFolderTest(t, s.Roots.Data, "profile/"+p.Value, "bad")
	if restart().folderUnchanged(t.Context()) {
		t.Fatal("missed changed avatar")
	}
	if r, err := resumed.Sync(t.Context()); err == nil || !r.Partial || resumed.idle != nil {
		t.Fatal(r, err)
	}
	writeFolderTest(t, s.Roots.Data, "profile/"+p.Value, string(image))
	runFolderTest(t, resumed)
	if !restart().folderUnchanged(t.Context()) {
		t.Fatal("repaired profile blocked idle")
	}
	own := filepath.Join(exchange, "devices", s.DeviceID()+".json")
	if err := os.WriteFile(own, readSyncFile(t, own), 0600); err != nil {
		t.Fatal(err)
	}
	if restart().folderUnchanged(t.Context()) {
		t.Fatal("missed a replaced device manifest")
	}
	runFolderTest(t, s)
	writeFolderTest(t, s.Roots.Library, testContent+"late.md", "later")
	if restart().folderUnchanged(t.Context()) {
		t.Fatal("missed an offline edit")
	}
}

func TestFolderIdleRotatesThroughObjects(t *testing.T) {
	s, exchange := autoFolder(t)
	for i := range idleObjectBatch + 10 {
		name := fmt.Sprintf("note-%03d.md", i)
		writeFolderTest(t, s.Roots.Library, testContent+name, name)
	}
	runFolderTest(t, s)
	digest := s.idle.keys[idleObjectBatch]
	path := filepath.Join(exchange, "objects", digest)
	before := readSyncFile(t, path)
	damage := append([]byte(nil), before...)
	damage[0] ^= 1
	rewriteSameRevision(t, path, string(damage))
	if !s.folderUnchanged(t.Context()) {
		t.Fatal("unbounded object scan")
	}
	if s.runAutomaticSync(t.Context(), nil) || s.Status().Last.Uploaded != 1 || string(readSyncFile(t, path)) != string(before) {
		t.Fatal("rotation failed to repair object")
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	if s.folderUnchanged(t.Context()) {
		t.Fatal("directory change waited for rotation")
	}
	if r := runFolderTest(t, s); r.Uploaded != 1 {
		t.Fatal(r)
	}
}

func TestFolderResumeCooldownWithNoBaseline(t *testing.T) {
	s, _ := autoFolder(t)
	writeFolderTest(t, s.Roots.Data, "profile/"+dp.Document, "bad")
	if r, err := s.Resume(t.Context()); err == nil || !r.Partial {
		t.Fatal(r, err)
	}
	if r, err := s.Resume(t.Context()); err != nil || r.At != 0 {
		t.Fatal("repeated partial resume", r, err)
	}
	if err := os.Remove(filepath.Join(s.Roots.Data, "profile", dp.Document)); err != nil {
		t.Fatal(err)
	}
	if err := s.MarkPending(); err != nil {
		t.Fatal(err)
	}
	if r, err := s.Resume(t.Context()); err != nil || r.At == 0 {
		t.Fatal("pending work throttled", r, err)
	}
}

func TestFolderCleanupPreservesActiveStageAndLinks(t *testing.T) {
	s, _ := autoFolder(t)
	data := s.Roots.Data
	active, err := newTransferLease(data, stagePrefix)
	if err != nil {
		t.Fatal(err)
	}
	defer active.close()
	writeFolderTest(t, data, active.name+"/folder-publish-live", "live")
	writeFolderTest(t, data, "folder-stage-old/file", "old")
	writeFolderTest(t, data, "folder-publish-old", "old")
	writeFolderTest(t, data, "folder-publish-recent", "keep")
	old := time.Now().Add(-48 * time.Hour)
	for _, name := range []string{active.name, "folder-stage-old", "folder-publish-old"} {
		if err := os.Chtimes(filepath.Join(data, name), old, old); err != nil {
			t.Fatal(err)
		}
	}
	outside := t.TempDir()
	writeFolderTest(t, outside, "keep", "safe")
	link := filepath.Join(data, "folder-stage-link")
	linked := os.Symlink(outside, link) == nil
	s.cleanSnapshots()
	for _, name := range []string{"folder-stage-old", "folder-publish-old"} {
		if _, err := os.Lstat(filepath.Join(data, name)); !os.IsNotExist(err) {
			t.Fatal("orphan remains", name)
		}
	}
	if linked {
		if st, err := os.Lstat(link); err != nil || st.Mode()&os.ModeSymlink == 0 {
			t.Fatal("removed link")
		}
	}
	for _, name := range []string{filepath.Join(outside, "keep"), filepath.Join(data, active.name, "folder-publish-live"), filepath.Join(data, "folder-publish-recent")} {
		if _, err := os.Stat(name); err != nil {
			t.Fatal(err)
		}
	}
}

func TestConcurrentFolderObjectPublishWithCache(t *testing.T) {
	for round := range 20 {
		peers, _ := platformExchange(t, "folder")
		peers[0].sync(t)
		start := make(chan struct{})
		errs := make(chan error, len(peers))
		payload := fmt.Sprintf("shared-identical-content-%d", round)
		for i, peer := range peers {
			name := fmt.Sprintf("%speer-%d.md", testContent, i)
			writeFolderTest(t, peer.Roots.Library, name, payload)
			go func() {
				<-start
				_, err := peer.Sync(t.Context())
				errs <- err
			}()
		}
		close(start)
		for range peers {
			if err := <-errs; err != nil {
				t.Fatalf("round %d: %v", round, err)
			}
		}
		for _, peer := range peers {
			peer.sync(t)
			for i := range peers {
				assertFolderBytes(t, peer.Roots.Library, fmt.Sprintf("%speer-%d.md", testContent, i), payload)
			}
		}
	}
}
