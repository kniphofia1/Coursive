package datasync

import (
	"context"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"sort"
	"strings"
)

const folderFormat = "coursive-folder"
const folderVersion = 5
const profilePath = "data/profile/profile.json"

type folderMarker struct {
	MigrationEpoch    uint64 `json:"migrationEpoch"`
	MappingDigest     string `json:"mappingDigest"`
	BootstrapManifest string `json:"bootstrapManifest"`
	Format            string `json:"format"`
	Version           int    `json:"version"`
	ID                string `json:"id"`
}
type folderEntry struct {
	Entry
	Clock    map[string]uint64 `json:"clock"`
	Frontier []operation       `json:"frontier,omitempty"`
}
type folderManifest struct {
	Proposal *folderMarker `json:"proposal,omitempty"`
	Format   string        `json:"format"`
	Version  int           `json:"version"`
	Library  string        `json:"library"`
	Device   string        `json:"device"`

	Files map[string]folderEntry `json:"files"`
	State json.RawMessage        `json:"state,omitempty"`
}
type folderBase struct {
	Version int                    `json:"version"`
	Library string                 `json:"library"`
	Files   map[string]folderEntry `json:"files"`
}

func decodeMarker(b []byte) (folderMarker, error) {
	var m folderMarker
	if json.Unmarshal(b, &m) != nil || m.Format != folderFormat || (m.Version < 4 || m.Version > folderVersion) || (len(m.ID) != 32 && len(m.ID) != 64) {
		return m, errors.New("同步资料库格式不兼容，请升级应用或选择新的专用目录")
	}
	if _, err := hex.DecodeString(m.ID); err != nil {
		return m, errors.New("同步资料库标识无效")
	}
	return m, nil
}

// A pinned connection already owns the exact verified bytes for each
// acknowledged head. Decode them directly instead of copying them via
// an intermediate reader. The caller only reads the returned bytes.
func (f *folderStorage) deviceBytes(ctx context.Context, key string) ([]byte, error) {
	if c, ok := f.Transport.(*CloudTransport); ok && c.round != nil && c.pinCompression && validFolderPath(key) {
		if b := c.round.heads[key]; b != nil && int64(len(b)) <= folderRecordLimit {
			return b, nil
		}
	}
	return f.get(ctx, key)
}

// Return the expanded peer list as well as the file set. Learning state
// and acknowledgement still need every peer on a round with zero files.
// Merge only portable, validated operations before computing any local changes.
func (s *Service) mergeDeviceManifests(ctx context.Context, f *folderStorage, marker folderMarker, manifests []folderManifest, hasMapping bool, enabled func(string) bool) (map[string]folderEntry, []folderManifest, error) {
	names, e := f.devices(ctx)
	if e != nil {
		return nil, nil, e
	}
	sort.Strings(names)
	for _, name := range names {
		if !strings.HasSuffix(name, ".json") || strings.Contains(name, "sync-conflict") || !validFolderPath(name) {
			continue
		}
		b, e := f.deviceBytes(ctx, "devices/"+name)
		if e != nil {
			return nil, nil, e
		}
		var m folderManifest
		if m.UnmarshalJSON(b) != nil || m.Format != folderFormat || (m.Version < 4 || m.Version > folderVersion) || m.Library != marker.ID {
			return nil, nil, errors.New("设备清单格式不兼容或传输尚未完成，请稍后重试")
		}
		if m.Files == nil || m.Device == "" || m.Device+".json" != name {
			return nil, nil, errors.New("设备清单标识无效")
		}
		if m.Version != folderVersion {
			if !hasMapping {
				return nil, nil, errLineage
			}
			continue // A v4 peer must join from the verified bootstrap first.
		}
		if len(manifests) > 0 && manifests[0].Device == m.Device {
			manifests[0] = m
		} else {
			manifests = append(manifests, m)
		}
	}

	if len(manifests) > 0 && manifests[0].Files == nil {
		boot, _, err := s.bootstrapRecords(ctx, f, marker)
		if err != nil {
			return nil, nil, err
		}
		manifests[0] = boot[0]
	}
	combined := map[string]folderEntry{}
	for _, m := range manifests {
		for p, v := range m.Files {
			// A path can occur in every replica. The root and spelling
			// checks are per name, but the clocks belong to each operation.
			old, seen := combined[p]
			if !seen {
				if _, ok := s.Roots.Abs(p); !ok || !portablePath(p) {
					return nil, nil, fmt.Errorf("无效的同步路径：%s", p)
				}
			}
			if err := validateClocks(v); err != nil {
				return nil, nil, fmt.Errorf("%s: %w", p, err)
			}
			if enabled(p) {
				combined[p] = combine(old, v)
			}
		}
	}

	return combined, manifests, nil
}
