package datasync

import (
	"context"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"time"

	dp "github.com/walkerkiller/coursive/daemon/internal/displayprofile"
)

// A photo deletion is garbage collection. Resolve it against the winning profile
// after the ordinary causal merge so a concurrent rename can keep the old photo.
func selectProfileImage(ctx context.Context, f *folderStorage, profile dp.Profile, device, stage string, files map[string]folderEntry, staged map[string]string, unavailable map[string]error) error {
	wanted := ""
	if profile.Kind == "file" {
		wanted = "data/profile/" + profile.Value
	}
	now := time.Now().UnixMilli()
	for p, e := range files {
		if p == wanted || e.Deleted != 0 || !strings.HasPrefix(p, "data/profile/avatar-") {
			continue
		}
		clock := joinClock(e.Clock, nil)
		clock[device]++
		files[p] = folderEntry{Clock: clock, Entry: Entry{Deleted: now, MTime: now}}
	}
	if wanted == "" {
		return nil
	}
	old, ok := files[wanted]
	if ok && old.Deleted == 0 {
		return nil
	}
	// Content-addressed exchange objects survive peer deletion. Verify the
	// original bytes before advancing the image's deletion clock.
	digest, _, _ := strings.Cut(strings.TrimPrefix(profile.Value, "avatar-"), ".")
	src, err := f.open(ctx, "objects/"+digest)
	var image []byte
	if err == nil {
		defer src.Close()
		image, _, err = dp.Read(src, profile.Value)
	}
	if err != nil {
		if !ok {
			old.Entry = Entry{MTime: now, Deleted: now}
		}
		files[wanted] = old
		unavailable[wanted] = fmt.Errorf("%s: %w", wanted, err)
		return nil
	}
	dst := filepath.Join(stage, digest)
	if err := os.WriteFile(dst, image, 0600); err != nil {
		return err
	}
	staged[digest] = dst
	clock := joinClock(old.Clock, nil)
	clock[device]++
	files[wanted] = folderEntry{Clock: clock, Entry: Entry{Hash: digest, Size: int64(len(image)), MTime: profile.UpdatedAt}}
	return nil
}
