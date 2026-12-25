package datasync

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/bits"
	"os"
	"strings"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
)

var errLineage = errors.New("同步资料库标识或升级映射不匹配，已保留本机数据")

// MigrationMap is supplied by the controller. The exchange engine only
// understands opaque source keys and verified native destination paths.
type MigrationMap struct {
	Library string           `json:"library"`
	Paths   map[string]Route `json:"paths"`
}
type Route struct {
	Target string `json:"target"`
	Before string `json:"before"`
	After  string `json:"after"`
	Size   int64  `json:"size"`
}

func sum(raw []byte) string { return fmt.Sprintf("%x", sha256.Sum256(raw)) }
func digestOK(h string) bool {
	if len(h) != sha256.Size*2 {
		return false
	}
	_, e := hex.DecodeString(h)
	return e == nil
}

// A peer upgrading the library rewrites the marker in place, and a DAV
// server that truncates on PUT briefly serves an empty or partial record.
// Only a record that stays unreadable is reported as incompatible.
func readMarker(ctx context.Context, f *folderStorage) (folderMarker, error) {
	var b []byte
	for wait := 25 * time.Millisecond; ; wait *= 2 {
		var e error
		b, e = f.get(ctx, "library.json")
		if os.IsNotExist(e) {
			return folderMarker{}, nil
		}
		if e != nil {
			return folderMarker{}, e
		}
		if json.Valid(b) || wait > 400*time.Millisecond {
			break
		}
		select {
		case <-ctx.Done():
			return folderMarker{}, ctx.Err()
		case <-time.After(wait):
		}
	}
	m, e := decodeMarker(b)
	if e == nil && m.Version == folderVersion && (m.MigrationEpoch != 1 || !digestOK(m.MappingDigest) || !digestOK(m.BootstrapManifest)) {
		return m, errLineage
	}
	return m, e
}
func (s *Service) probe(ctx context.Context, f *folderStorage) (folderMarker, error) {
	m, e := readMarker(ctx, f)
	if e != nil {
		return m, e
	}
	if m.ID == "" {
		id := make([]byte, 16)
		rand.Read(id)
		m.ID = hex.EncodeToString(id)
		if root, err := os.OpenRoot(s.Roots.Library); err == nil {
			defer root.Close()
			if format, err := spaces.Inspect(root); err == nil {
				m.ID = format.LibraryID
			} else if !os.IsNotExist(err) {
				return m, err
			}
		}
		if s.Mapping != nil {
			m.ID = s.Mapping.Library
		}
	}
	// A valid exchange can be swapped in while this device is offline.
	// Recheck the local lineage even outside an upgrade.
	if m.Version == folderVersion {
		root, err := os.OpenRoot(s.Roots.Library)
		if err != nil {
			return m, err
		}
		format, err := spaces.Inspect(root)
		root.Close()
		if err != nil || format.LibraryID != m.ID {
			return m, errLineage
		}
	}
	if s.Mapping != nil && s.Mapping.Library != m.ID {
		return m, errLineage
	}
	if m.Version == 4 && s.Mapping == nil {
		return m, errLineage
	}
	return m, nil
}
func fetchRecord(ctx context.Context, f *folderStorage, h string, v any) error {
	if !digestOK(h) {
		return errObjectMismatch
	}
	b, e := f.get(ctx, "objects/"+h)
	if e != nil {
		return e
	}
	if sum(b) != h {
		return errObjectMismatch
	}
	if cloud, ok := f.Transport.(*CloudTransport); ok && cloud.round != nil && cloud.round.boot.hash == h && len(b) <= 8<<20 {
		cloud.round.boot.body = b
	}
	return json.Unmarshal(b, v)
}

func (s *Service) bootstrapRecords(ctx context.Context, f *folderStorage, m folderMarker) ([]folderManifest, MigrationMap, error) {
	mapping := MigrationMap{Library: m.ID, Paths: map[string]Route{}}
	if m.Version < folderVersion {
		if s.Mapping != nil {
			mapping = *s.Mapping
		}
		return nil, mapping, nil
	}
	// Older DAV peers rewrite a shared digest in place, even after an
	// election. Retry only the immutable GET on incomplete bytes and
	// verify the full digest again. Other transports keep fail-fast reads.
	readRecord := func(h string, out any) error {
		read := func() error { return fetchRecord(ctx, f, h, out) }
		if _, dav := f.Transport.(*WebDAV); dav && digestOK(h) {
			return verifyPublication(ctx, read)
		}
		return read()
	}
	if err := readRecord(m.MappingDigest, &mapping); err != nil {
		return nil, mapping, err
	}
	if err := s.validateMapping(m, mapping); err != nil {
		return nil, mapping, err
	}
	var boot folderManifest
	if e := readRecord(m.BootstrapManifest, &boot); e != nil {
		return nil, mapping, e
	}
	if boot.Version != folderVersion || boot.Format != folderFormat || boot.Library != m.ID || boot.Files == nil {
		return nil, mapping, errLineage
	}
	return []folderManifest{boot}, mapping, nil
}

func (s *Service) validateMapping(m folderMarker, mapping MigrationMap) error {
	if mapping.Library != m.ID || mapping.Paths == nil {
		return errLineage
	}
	for p, route := range mapping.Paths {
		if !validFolderPath(p) || !digestOK(route.Before) || !digestOK(route.After) || route.Size < 0 {
			return errLineage
		}
		if _, ok := s.Roots.Abs(route.Target); !ok {
			return errLineage
		}
		if s.Mapping != nil {
			if local, ok := s.Mapping.Paths[p]; ok && local != route {
				return errLineage
			}
		}
	}
	return nil
}

func (s *Service) publishRecord(ctx context.Context, f *folderStorage, v any) (string, error) {
	b, e := json.Marshal(v)
	if e != nil {
		return "", e
	}
	if len(b) > int(folderRecordLimit) {
		return "", errors.New("同步清单过大")
	}
	h := sum(b)
	if e = f.create(ctx, "objects/"+h, b); e != nil && !os.IsExist(e) {
		return "", e
	}
	var checked json.RawMessage
	return h, verifyPublication(ctx, func() error { return fetchRecord(ctx, f, h, &checked) })
}

// A competing publisher can win only after all referenced objects are
// readable. For in-place v4 upgrade a fixed, create-only device record
// elects one proposal even on filesystems without conditional replacement.
func (s *Service) publishBootstrap(ctx context.Context, f *folderStorage, old folderMarker, mapping MigrationMap, boot folderManifest) error {
	verified := map[string]bool{}
	for _, entry := range boot.Files {
		if entry.Deleted != 0 || verified[entry.Hash] {
			continue
		}
		e := verifyPublication(ctx, func() error {
			r, err := f.open(ctx, "objects/"+entry.Hash)
			if err != nil {
				return err
			}
			defer r.Close()
			return copyVerified(ctx, io.Discard, r, entry.Size, entry.Hash)
		})
		if e != nil {
			return e
		}
		verified[entry.Hash] = true
	}
	mappingID, e := s.publishRecord(ctx, f, mapping)
	if e != nil {
		return e
	}
	bootID, e := s.publishRecord(ctx, f, boot)
	if e != nil {
		return e
	}
	candidate := folderMarker{Format: folderFormat, ID: old.ID, Version: folderVersion, MigrationEpoch: 1, MappingDigest: mappingID, BootstrapManifest: bootID}
	if old.Version == 4 {
		key := sum([]byte("bootstrap:" + old.ID))[:24]
		proposal := folderManifest{Format: folderFormat, Version: folderVersion, Library: old.ID, Device: key, Files: map[string]folderEntry{}, Proposal: &candidate}
		data, _ := json.Marshal(proposal)
		name := "devices/" + key + ".json"
		if e = f.create(ctx, name, data); e != nil && !os.IsExist(e) {
			return e
		}
		saved, e := f.get(ctx, name)
		if e != nil {
			return e
		}
		var elected folderManifest
		if json.Unmarshal(saved, &elected) != nil || elected.Proposal == nil || elected.Proposal.ID != old.ID || elected.Proposal.Version != folderVersion || elected.Proposal.Format != folderFormat || elected.Proposal.MigrationEpoch != 1 {
			return errLineage
		}
		candidate = *elected.Proposal
		if _, _, e := s.bootstrapRecords(ctx, f, candidate); e != nil {
			return e
		}
	}
	b, _ := json.Marshal(candidate)
	if old.Version == 4 {
		current, e := readMarker(ctx, f)
		if e != nil {
			return e
		}
		if current.ID != old.ID {
			return errLineage
		}
		if current.Version == 4 {
			if e = f.put(ctx, "library.json", bytes.NewReader(b)); e != nil {
				return e
			}
		}
	} else if e = f.create(ctx, "library.json", b); e != nil && !os.IsExist(e) {
		return e
	}
	actual, e := readMarker(ctx, f)
	if e != nil {
		return e
	}
	if actual.ID != candidate.ID || actual.MigrationEpoch != candidate.MigrationEpoch ||
		actual.MappingDigest != candidate.MappingDigest || actual.BootstrapManifest != candidate.BootstrapManifest {
		return errLineage
	}
	_, _, e = s.bootstrapRecords(ctx, f, actual)
	return e
}

// Never interpret a source-only path as a removal. A matching source hash
// means the repack itself is the local baseline. A changed hash keeps the
// predecessor so the real offline edit receives a fresh device clock.
func (s *Service) translate(base *folderBase, remote MigrationMap, hashes map[string]string) error {
	if base.Version == folderVersion {
		return nil
	}
	if base.Library != remote.Library {
		return errLineage
	}
	translated := map[string]folderEntry{}
	// Track ownership even for a missing target, without synthesizing a deletion.
	aliases := map[string]bool{}
	for old, entry := range base.Files {
		route, ok := remote.Paths[old]
		local := false
		if s.Mapping != nil {
			if own, known := s.Mapping.Paths[old]; known {
				route, ok, local = own, true, true
			}
		}
		if !ok {
			if _, valid := s.Roots.Abs(old); valid && !strings.HasPrefix(old, "library/") {
				if _, taken := aliases[old]; taken {
					return errLineage
				}
				aliases[old] = false
				translated[old] = entry
			}
			continue
		}
		if !digestOK(route.After) || route.Size < 0 {
			return errLineage
		}
		// The upgrade ledger can deduplicate materials or fold metadata
		// into space.json. Only verified, unchanged inputs may share bytes.
		alias := local && entry.Deleted == 0 && entry.Hash == route.Before &&
			hashes[route.Target] == route.After && sharedOutput(route)
		if prior, taken := aliases[route.Target]; taken && !(prior && alias) {
			return errLineage
		}
		aliases[route.Target] = alias
		if hashes[route.Target] == "" {
			continue
		}
		if entry.Hash == route.Before {
			entry.Hash = route.After
			entry.Size = route.Size
			entry.Frontier = nil
		}
		if prev, exists := translated[route.Target]; exists {
			if prev.Hash != entry.Hash || prev.Size != entry.Size {
				return errLineage
			}
			entry.MTime = max(prev.MTime, entry.MTime)
			entry.Clock = joinClock(prev.Clock, entry.Clock)
		}
		translated[route.Target] = entry
	}
	base.Files = translated
	base.Version = folderVersion
	return nil
}

func sharedOutput(route Route) bool {
	parts := strings.Split(route.Target, "/")
	if len(parts) < 4 || parts[0] != "library" || parts[1] != "spaces" {
		return false
	}
	return len(parts) == 4 && parts[3] == "space.json" ||
		parts[3] == "materials" && route.Before == route.After
}

// A peer PUT may still be streaming on a DAV server without atomic object
// replacement. Re-read only during publication, always checking the full hash.
func verifyPublication(ctx context.Context, read func() error) error {
	return verifyObjectPublication(ctx, 0, read)
}

func verifyObjectPublication(ctx context.Context, size int64, read func() error) error {
	// Small records keep their 465 ms retry window. From 256 KiB onward
	// each doubling adds one backoff step, capped at about 15 s of waiting.
	retries := min(10, 5+bits.Len64(uint64(size)>>18))
	for attempt := 0; ; attempt++ {
		if err := ctx.Err(); err != nil {
			return err
		}
		e := read()
		if attempt >= retries || (!errors.Is(e, errObjectMismatch) && !errors.Is(e, io.ErrUnexpectedEOF)) {
			return e
		}
		if err := waitLocked(ctx, attempt); err != nil {
			return err
		}
	}
}
