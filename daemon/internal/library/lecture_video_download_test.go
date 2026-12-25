package library

import (
	"bytes"
	"database/sql"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/courses"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestVideoDownloadSettlesRecordingRegistrationAndManifest(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	fetch, requests, transfers := serveRangedDownload(t, ctx, "original classroom recording")
	lec, err := l.Store.Lecture(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	recording := lec.Dir + "/" + courses.DownloadedVideoFilename
	manifest := l.Abs(lec.Dir + "/lecture.json")
	previous, err := os.ReadFile(manifest)
	if err != nil {
		t.Fatal(err)
	}
	download := func(label string) error {
		return l.DownloadVideo(ctx, lec.ID, courses.LectureVideoMetadata{Stream: label, DurationS: 97, Thumb: "https://example.test/thumb"}, fetch)
	}
	allow := rejectMirrorCommit(t, l.Store.DB, "INSERT ON assets WHEN NEW.kind = 'video'")
	requireMirrorCommitFailure(t, download("first stream"))
	if _, err := os.Lstat(l.Abs(recording)); !os.IsNotExist(err) {
		t.Fatalf("rejected publication left the recording visible: %v", err)
	}
	if b, err := os.ReadFile(l.Abs(recording) + ".part"); err != nil || string(b) != "original classroom recording" {
		t.Fatalf("rejected publication lost the completed transfer: %q, %v", b, err)
	}
	if _, err := l.Store.AssetAt(ctx, lec.ID, "video", recording); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("rejected publication registered the recording: %v", err)
	}
	a, err := l.Store.Lecture(ctx, lec.ID)
	if err != nil || a.DurationS != lec.DurationS || a.Thumb != lec.Thumb {
		t.Fatalf("rejected publication updated the lecture: %+v, %v", a, err)
	}
	if got, err := os.ReadFile(manifest); err != nil || !bytes.Equal(got, previous) || journals(t, l) != 0 {
		t.Fatalf("rejected publication changed the manifest or left a journal: %v", err)
	}
	allow()
	numTransfers := transfers.Load()
	if err := download("first stream"); err != nil {
		t.Fatal(err)
	}
	if transfers.Load() != numTransfers || numTransfers == 0 {
		t.Fatal("retry did not reuse the completed transfer")
	}
	if _, err := os.Stat(l.Abs(recording) + ".part.json"); !os.IsNotExist(err) {
		t.Fatalf("successful publication left a checkpoint: %v", err)
	}
	if got, err := l.Store.Lecture(ctx, lec.ID); err != nil || got.DurationS != 97 || got.Thumb != "https://example.test/thumb" {
		t.Fatalf("published lecture = %+v, %v", got, err)
	}
	beforeRequests := requests.Load()
	if err := download("different preference"); err != nil || requests.Load() != beforeRequests {
		t.Fatalf("cache hit used the network or failed to register: %v", err)
	}
	asset, err := l.Store.AssetAt(ctx, lec.ID, "video", recording)
	if err != nil {
		t.Fatal(err)
	}
	var metadata courses.LectureVideoMetadata
	if err := json.Unmarshal(asset.Meta, &metadata); err != nil || metadata.Stream != "first stream" {
		t.Fatalf("cache hit replaced the actual stream metadata: %s, %v", asset.Meta, err)
	}
	peer, err := store.Open(filepath.Join(t.TempDir(), "index.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer peer.Close()
	other, err := Open(l.Root, peer)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := other.Reindex(ctx); err != nil {
		t.Fatal(err)
	}
	if got, err := peer.Lecture(ctx, lec.ID); err != nil || got.DurationS != 97 {
		t.Fatalf("reindexed lecture = %+v, %v", got, err)
	}
	if got, err := peer.AssetAt(ctx, lec.ID, "video", recording); err != nil || got.Bytes != asset.Bytes {
		t.Fatalf("reindexed recording = %+v, %v", got, err)
	}
	if err := l.Store.DeleteAsset(ctx, lec.ID, "video", recording); err != nil {
		t.Fatal(err)
	}
	allow = rejectMirrorCommit(t, l.Store.DB, "INSERT ON assets WHEN NEW.kind = 'video'")
	requireMirrorCommitFailure(t, download("first stream"))
	if b, err := os.ReadFile(l.Abs(recording)); err != nil || string(b) != "original classroom recording" {
		t.Fatalf("failed cache registration changed the existing recording: %q, %v", b, err)
	}
	allow()
	if err := download("first stream"); err != nil || requests.Load() != beforeRequests {
		t.Fatalf("cached registration did not recover locally: %v", err)
	}
	if _, err := l.Store.AssetAt(ctx, lec.ID, "video", recording); err != nil {
		t.Fatalf("cached recording remains unregistered: %v", err)
	}
}

func TestVideoDownloadCannotReplaceAnIndependentlyOccupiedDestination(t *testing.T) {
	l, _ := reviewFixture(t)
	ctx := t.Context()
	lec, err := l.Store.Lecture(ctx, "one")
	if err != nil {
		t.Fatal(err)
	}
	metadata := courses.LectureVideoMetadata{Stream: "downloaded", DurationS: 97}
	err = l.DownloadVideo(ctx, lec.ID, metadata, func(dest string, publish func(string) error) error {
		if err := os.WriteFile(dest+".part", []byte("completed transfer"), 0600); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(dest, []byte("another recording"), 0600); err != nil {
			t.Fatal(err)
		}
		if _, err := l.RemoveAsset(ctx, lec.ID, "video"); !errors.Is(err, canvas.ErrStudyConflict) {
			t.Fatalf("removal accessed the active checkpoint: %v", err)
		}
		return publish(dest + ".part")
	})
	if !errors.Is(err, canvas.ErrStudyConflict) {
		t.Fatalf("publishing to an occupied path = %v", err)
	}
	rel := lec.Dir + "/" + courses.DownloadedVideoFilename
	for file, want := range map[string]string{rel: "another recording", rel + ".part": "completed transfer"} {
		if got, err := os.ReadFile(l.Abs(file)); err != nil || string(got) != want {
			t.Fatalf("failed publication changed %s = %q, %v", file, got, err)
		}
	}
	if _, err := l.Store.AssetAt(ctx, lec.ID, "video", rel); !errors.Is(err, sql.ErrNoRows) {
		t.Fatalf("rejected publication registered a recording: %v", err)
	}
}

func TestVideoDownloadRecoverySettlesAnInterruptedPublication(t *testing.T) {
	for _, committed := range []bool{false, true} {
		name := "uncommitted"
		if committed {
			name = "committed"
		}
		t.Run(name, func(t *testing.T) {
			l, _ := reviewFixture(t)
			ctx := t.Context()
			course, lec, dir, err := l.EnsureLecture(ctx, "one")
			if err != nil {
				t.Fatal(err)
			}
			root, err := os.OpenRoot(l.Root)
			if err != nil {
				t.Fatal(err)
			}
			defer root.Close()
			rel := dir + "/" + courses.DownloadedVideoFilename
			part := rel + ".part"
			const payload = "recorded video"
			if err := root.WriteFile(part, []byte(payload), 0600); err != nil {
				t.Fatal(err)
			}
			checkpoint := part + ".json"
			if err := root.WriteFile(checkpoint, []byte("resume state"), 0600); err != nil {
				t.Fatal(err)
			}
			asset := store.Asset{LectureID: lec.ID, Kind: "video", Path: rel, Bytes: int64(len(payload)), Meta: json.RawMessage("{}")}
			manifest, err := l.LectureAssetManifest(ctx, root, course, lec, []store.CourseAssetChange{{After: &asset}}, true)
			if err != nil {
				t.Fatal(err)
			}
			mirror := l.BeginMirror()
			publish := func() error {
				if err := mirror.PublishArtifactFile(root, part, rel, true, nil); err != nil {
					return err
				}
				return mirror.ReplaceRooted(root, manifest.Path, manifest.Before, manifest.After)
			}
			if committed {
				err = l.Store.CommitVideoDownload(ctx, mirror.Token(), asset, 0, "", publish)
			} else {
				err = publish()
			}
			if err != nil {
				t.Fatal(err)
			}
			if _, err := Open(l.Root, l.Store); err != nil {
				t.Fatal(err)
			}
			active, absent, wantManifest := part, rel, manifest.Before
			if committed {
				active, absent, wantManifest = rel, part, manifest.After
			}
			if b, err := root.ReadFile(active); err != nil || string(b) != payload {
				t.Fatalf("recovered recording = %q, %v", b, err)
			}
			if _, err := root.Lstat(absent); !os.IsNotExist(err) {
				t.Fatalf("unexpected second payload remains: %v", err)
			}
			if b, err := root.ReadFile(manifest.Path); err != nil || !bytes.Equal(b, wantManifest) {
				t.Fatalf("recovered inventory disagrees with commit outcome: %v", err)
			}
			if b, err := root.ReadFile(checkpoint); err != nil || string(b) != "resume state" || journals(t, l) != 0 {
				t.Fatalf("recovery changed downloader checkpoint or left a journal: %q, %v", b, err)
			}
		})
	}
}
