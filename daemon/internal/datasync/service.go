package datasync

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"log/slog"
	"maps"

	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/devicelink"
	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/vault/filecommit"
)

const (
	// ConflictDir retains displaced local files from explicit backup restores.
	ConflictDir = ".sync-conflicts"
	// TrashDir keeps library files deleted on another device.
	TrashDir = ".sync-trash"

	receivedRefreshTimeout = 30 * time.Second
	syncIndexTimeout       = 10 * time.Minute
	maxIndexTimeouts       = 3
)

var (
	ErrBusy           = errors.New("正在同步或恢复数据，请稍候")
	ErrNotConfigured  = errors.New("尚未设置 WebDAV")
	errStoredPassword = errors.New("无法读取已保存的 WebDAV 密码，请重新填写")
	errConfigSave     = errors.New("同步设置未保存，请重试")
)

// Service owns backups and the WebDAV sync.
type FolderAccess func(bookmark string) (path string, release func(), err error)

type Service struct {
	joinRetry *Settings
	hostMu    sync.Mutex
	host      *replicaHost

	sharedOnce sync.Once
	shared     *tokenUse
	// Link accepts connections from other devices.
	Link         *devicelink.Node
	Adopt        func(Candidate) error
	Mapping      *MigrationMap
	Cloud        CloudJournal
	cloudCursor  int64
	cloudTarget  string
	cloudLibrary string
	cloudHeads   map[string][]byte
	cloudBoot    cloudBootstrap
	cloudHint    verifiedHead
	watchCancel  context.CancelFunc
	seed         Transport

	Launch              func(func())
	attachmentMu        sync.Mutex
	nextAttachmentSweep time.Time
	AcquireFolder       FolderAccess
	ApplyFiles          func(func() error) error
	Roots               Roots
	App                 string // version written into backups
	HC                  *http.Client
	// State and MergeState carry the personal state kept in the index.
	State      func(ctx context.Context) ([]byte, error)
	MergeState func(ctx context.Context, b []byte) (bool, error)
	// Changed refreshes requested readers and returns the scopes that still need work.
	Changed            func(context.Context, RefreshScope) RefreshScope
	Publish            func(kind string, data any)
	Seal               func(string) (string, error)
	Unseal             func(string) (string, error)
	LearningState      func(context.Context) ([]byte, error)
	MergeLearningState func(context.Context, []byte) (bool, error)

	mu             sync.Mutex
	cfg            config
	pass           string
	loaded         bool
	loadFailed     bool
	newDevice      bool
	running        bool
	progress       *Progress
	pendingSync    *pendingSync
	idle           *folderBaseline
	restoreIdle    bool
	volumes        volumeCapabilities
	folderIO       *folderIO
	lastResume     time.Time
	saveGeneration uint64
	dirtyCanvas    string
	burst          *burst // transfer gate only
	lastPoll       time.Time
	control        operationGate // admits a single round or a connection change
	local          operationGate // metadata updates and short local publication only
	roundDone      chan struct{}
	roundCancel    context.CancelFunc
	epoch          uint64
	switching      *Switching
	switchCancel   context.CancelFunc

	indexRemaining   time.Duration // shared by all indexing under the current sync gate
	confirmedWaiters int
	cancelSyncIndex  context.CancelFunc
}

type RefreshScope struct {
	Library   bool
	Assistant bool
	Canvases  bool // file-backed readers, independent of the course index
}

// A confirmed operation can wait for its turn. Periodic sync only takes an
// immediately available slot. A waiting sender receives the released slot
// before the next nonblocking sender can acquire it.
type operationGate struct {
	once sync.Once
	slot chan struct{}
}

func (g *operationGate) channel() chan struct{} {
	g.once.Do(func() { g.slot = make(chan struct{}, 1) })
	return g.slot
}

func (g *operationGate) TryLock() bool {
	select {
	case g.channel() <- struct{}{}:
		return true
	default:
		return false
	}
}

func (g *operationGate) Unlock() { <-g.slot }

func (g *operationGate) acquire(ctx context.Context) error {
	select {
	case g.channel() <- struct{}{}:
		if err := ctx.Err(); err != nil {
			g.Unlock()
			return err
		}
		return nil
	case <-ctx.Done():
		return ctx.Err()
	}
}

// WithLibraryWrite serializes related local updates independently of transport.
func (s *Service) WithLibraryWrite(write func() error) error {
	return s.WaitForLibraryWrite(context.Background(), write)
}

func (s *Service) WaitForLibraryWrite(ctx context.Context, write func() error) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	s.mu.Lock()
	s.confirmedWaiters++
	cancel := s.cancelSyncIndex
	s.mu.Unlock()
	if cancel != nil {
		cancel()
	}
	err := s.local.acquire(ctx)
	s.mu.Lock()
	s.confirmedWaiters--
	s.mu.Unlock()
	if err != nil {
		return err
	}
	defer s.local.Unlock()
	return write()
}

// A restore must fence both connection changes and the current round.
func (s *Service) acquireConfirmed(ctx context.Context) error {
	if err := s.control.acquire(ctx); err != nil {
		return err
	}
	s.mu.Lock()
	done, cancel := s.roundDone, s.cancelSyncIndex
	s.confirmedWaiters++
	s.mu.Unlock()
	defer func() { s.mu.Lock(); s.confirmedWaiters--; s.mu.Unlock() }()
	if cancel != nil {
		cancel()
	}
	if done != nil {
		select {
		case <-ctx.Done():
			s.control.Unlock()
			return ctx.Err()
		case <-done:
		}
	}
	if err := s.local.acquire(ctx); err != nil {
		s.control.Unlock()
		return err
	}
	return nil
}

func (s *Service) controlAvailable() bool {
	if !s.control.TryLock() {
		return false
	}
	s.mu.Lock()
	active := s.roundDone != nil || s.switchCancel != nil
	s.mu.Unlock()
	if active || !s.local.TryLock() {
		s.control.Unlock()
		return false
	}
	s.local.Unlock()
	return true
}

type config struct {
	TLSPin   string `json:"tls_pin,omitempty"`
	Embedded bool   `json:"embedded,omitempty"`
	// Linked reaches the paired device whose certificate is TLSPin.
	Linked      bool   `json:"linked,omitempty"`
	BoundTarget string `json:"bound_target,omitempty"`
	BackupOnly  bool   `json:"backup_only,omitempty"`
	FullLibrary bool   `json:"full_library_confirmed,omitempty"`
	PendingSave bool   `json:"pending_save,omitempty"`
	Kind        string `json:"kind,omitempty"`
	LocalFolder string `json:"local_folder,omitempty"`

	BridgeURL   string           `json:"bridge_url,omitempty"`
	BridgeToken string           `json:"bridge_token_sealed,omitempty"`
	URL         string           `json:"url,omitempty"`
	User        string           `json:"user,omitempty"`
	Pass        string           `json:"pass_sealed,omitempty"`
	Folder      string           `json:"folder,omitempty"`
	Auto        bool             `json:"auto"`
	Media       bool             `json:"media"`
	DeviceID    string           `json:"device_id,omitempty"`
	Base        map[string]Entry `json:"base,omitempty"` // what both sides last agreed on
	StateHash   string           `json:"state_hash,omitempty"`
	Last        *Result          `json:"last,omitempty"`
	refreshState
	Video *bool `json:"video,omitempty"`
}

// These local reader obligations survive connection changes.
type refreshState struct {
	PendingPaths       spaces.FileChanges `json:"pending_paths,omitempty"`
	PendingLibraryRoot string             `json:"pending_library_refresh,omitempty"`
	PendingCanvasRoot  string             `json:"pending_canvas_refresh,omitempty"`
	PendingAssistant   bool               `json:"pending_assistant_refresh,omitempty"`
	IndexTimeouts      int                `json:"index_timeouts,omitempty"`
}

func (c config) configured() bool {
	return c.URL != "" || c.Kind == "folder" && (c.LocalFolder != "" || c.BridgeURL != "")
}

func (s *Service) peerName(c config) string {
	if !c.Linked || s.Link == nil {
		return ""
	}
	return s.Link.PeerName(c.TLSPin)
}

func (c config) peer() string {
	if c.Linked {
		return c.TLSPin
	}
	return ""
}

// Settings are the user-editable part of the sync configuration.
type Settings struct {
	ConfirmGeneration uint64 `json:"confirm_generation,omitempty"`
	TLSPin            string `json:"tls_pin,omitempty"`
	Pair              string `json:"pair,omitempty"`
	// Peer is the ID of a paired device that hosts the library.
	Peer          string `json:"peer,omitempty"`
	embedded      bool
	Adopt         bool   `json:"adopt,omitempty"`
	Switch        bool   `json:"switch,omitempty"`
	Cancel        uint64 `json:"cancel_switch,omitempty"`
	RestoreBridge bool   `json:"restore_bridge,omitempty"`
	Kind          string `json:"kind,omitempty"`
	LocalFolder   string `json:"local_folder,omitempty"`

	BridgeURL   string  `json:"bridge_url,omitempty"`
	BridgeToken string  `json:"bridge_token,omitempty"`
	URL         string  `json:"url"`
	User        string  `json:"user"`
	Pass        *string `json:"password,omitempty"` // nil can reuse a password for this address and user
	Folder      string  `json:"folder"`
	Auto        bool    `json:"auto"`
	Media       bool    `json:"media"`
	Video       *bool   `json:"video,omitempty"`
}

type Progress struct {
	Phase string `json:"phase,omitempty"`
	Step  string `json:"step"`
	Done  int    `json:"done"`
	Total int    `json:"total"`
	Bytes int64  `json:"bytes"`
}

type Result struct {
	Targeted    bool     `json:"targeted,omitempty"`
	Phase       string   `json:"phase,omitempty"`
	Waiting     int      `json:"waiting,omitempty"`
	Rebind      bool     `json:"rebind,omitempty"`
	At          int64    `json:"at"`
	Uploaded    int      `json:"uploaded"`
	Downloaded  int      `json:"downloaded"`
	Deleted     int      `json:"deleted"`
	Bytes       int64    `json:"bytes"`
	ConflictDir string   `json:"conflict_dir,omitempty"`
	Errors      []string `json:"errors,omitempty"`
	Error       string   `json:"error,omitempty"`
	Partial     bool     `json:"partial,omitempty"` // transfer or local refresh remains incomplete
}

type Status struct {
	TLSPin   string `json:"tls_pin,omitempty"`
	Embedded bool   `json:"embedded,omitempty"`
	// Peer is the paired device this one syncs with.
	Peer                     string     `json:"peer,omitempty"`
	PeerName                 string     `json:"peer_name,omitempty"`
	Switching                *Switching `json:"switching,omitempty"`
	BackupOnly               bool       `json:"backup_only,omitempty"`
	FolderVersion            int        `json:"folderVersion"`
	ScopeConfirmationPending bool       `json:"scope_confirmation_pending,omitempty"`
	Kind                     string     `json:"kind"`
	LocalFolder              string     `json:"local_folder,omitempty"`

	Configured  bool      `json:"configured"`
	URL         string    `json:"url,omitempty"`
	User        string    `json:"user,omitempty"`
	HasPassword bool      `json:"has_password"`
	Folder      string    `json:"folder"`
	Auto        bool      `json:"auto"`
	Media       bool      `json:"media"`
	Device      string    `json:"device"`
	Files       int       `json:"files"`
	Running     bool      `json:"running"`
	Progress    *Progress `json:"progress,omitempty"`
	Last        *Result   `json:"last,omitempty"`
	Video       *bool     `json:"video,omitempty"`
}

func (s *Service) path() string { return filepath.Join(s.Roots.Data, "sync.json") }

func (s *Service) loadLocked() {
	if s.loaded {
		return
	}
	s.loaded = true
	b, err := os.ReadFile(s.path())
	if err == nil {
		var stored config
		if err = json.Unmarshal(b, &stored); err == nil {
			s.cfg = stored
			s.restoreIdle = stored.Last.converged() && !stored.PendingSave && s.pendingRefreshLocked() == (RefreshScope{})
		}
	}
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		// Never replace damaged credentials or refresh receipts with defaults.
		s.loadFailed = true
		slog.Warn("datasync: could not read settings, preserving file")
	}
	if s.cfg.configured() && s.cfg.Video == nil {
		s.cfg.Video = new(s.cfg.Media)
	}
	if s.cfg.URL != "" && s.cfg.Kind != "cloud" {
		s.cfg.Kind = "webdav"
	}
	s.newDevice = s.cfg.DeviceID == ""
	if s.newDevice {
		var b [6]byte
		rand.Read(b[:])
		s.cfg.DeviceID = hex.EncodeToString(b[:])
	}
	if s.cfg.Folder == "" {
		s.cfg.Folder = "Coursive"
	}
}

// DeviceID identifies this installation in portable per-device records.
func (s *Service) DeviceID() string {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.loadLocked()
	if s.newDevice {
		s.saveLocked()
	}
	return s.cfg.DeviceID
}

func (s *Service) saveLocked() {
	// Background receipts have no synchronous caller. Persistence logs a failure.
	s.persistConfigLocked(s.cfg)
}

func (s *Service) persistConfigLocked(next config) error {
	if s.loadFailed {
		return errConfigSave
	}
	b, err := json.MarshalIndent(next, "", "  ")
	if err == nil {
		err = os.MkdirAll(filepath.Dir(s.path()), 0755)
	}
	if err == nil {
		err = filecommit.WriteFile(s.path(), b, 0600)
	}
	if err != nil {
		slog.Warn("datasync: save settings failed", "err", err)
		return errConfigSave
	}
	s.newDevice = false
	return nil
}

func (s *Service) installConnectionLocked(next config, pass string) error {
	if next.configured() {
		next.BoundTarget = next.targetID()
		if s.cfg.configured() && s.cfg.targetID() == next.BoundTarget {
			next.BoundTarget = s.cfg.BoundTarget
		}
	}
	if err := s.persistConfigLocked(next); err != nil {
		return err
	}
	s.cfg, s.pass = next, pass
	if s.switchCancel != nil {
		s.switchCancel = nil
	}
	s.resetAutomaticSyncLocked()
	return nil
}

func (s *Service) publish(kind string, data any) {
	if s.Publish != nil {
		s.Publish(kind, data)
	}
}

func (s *Service) pendingRefreshLocked() RefreshScope {
	return RefreshScope{
		Library:   s.cfg.PendingLibraryRoot == filepath.Clean(s.Roots.Library),
		Canvases:  s.cfg.PendingCanvasRoot == filepath.Clean(s.Roots.Library),
		Assistant: s.cfg.PendingAssistant,
	}
}

// IndexChanges snapshots the pending publication receipt during Changed.
func (s *Service) IndexChanges() spaces.FileChanges {
	if s == nil {
		return nil
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	prior := s.pendingRefreshLocked()
	if !prior.Library && !prior.Canvases {
		return nil
	}
	return maps.Clone(s.cfg.PendingPaths)
}

func (s *Service) indexPausedLocked() bool {
	return s.cfg.IndexTimeouts >= maxIndexTimeouts && s.pendingRefreshLocked().Library
}

func (scope RefreshScope) union(other RefreshScope) RefreshScope {
	return RefreshScope{
		Library:   scope.Library || other.Library,
		Assistant: scope.Assistant || other.Assistant,
		Canvases:  scope.Canvases || other.Canvases,
	}
}

// Keep the receipt even when an apply callback unwinds after installing files.
func (s *Service) recordArrivals(arrived installedFiles, checkRoots func() error) {
	if s.Changed == nil || arrived.RefreshScope == (RefreshScope{}) || checkRoots() != nil {
		return
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	prior := s.pendingRefreshLocked()
	if s.cfg.PendingPaths == nil || (!prior.Library && !prior.Canvases) {
		s.cfg.PendingPaths = spaces.FileChanges{}
	}
	maps.Copy(s.cfg.PendingPaths, arrived.paths)
	if scope := prior.union(arrived.RefreshScope); scope != prior || len(arrived.paths) > 0 {
		s.savePendingRefreshLocked(scope, false)
	}
}

// refreshFiles runs synchronously under the caller's operation gate. This
// keeps installation, pending work and manifest publication in one round.
func (s *Service) refreshFiles(ctx context.Context, arrived RefreshScope, budget time.Duration) RefreshScope {
	if s.Changed == nil {
		return RefreshScope{}
	}
	s.mu.Lock()
	s.loadLocked()
	pending := s.pendingRefreshLocked()
	syncing := s.running
	s.mu.Unlock()
	scope := pending.union(arrived)
	if scope == (RefreshScope{}) {
		return scope
	}
	checkRoots, err := s.Roots.retainIdentity()
	if err != nil {
		return scope
	}
	// Persist the union once after installation, before any reader can fail.
	if pending != scope {
		pending = scope
		s.savePendingRefresh(pending, false)
	}
	failed, timedOut := s.refreshReaders(ctx, scope, syncing, budget)
	if (failed != pending || timedOut) && checkRoots() == nil {
		s.savePendingRefresh(failed, timedOut)
	}
	return failed
}

func (s *Service) refreshReaders(ctx context.Context, scope RefreshScope, syncing bool, budget time.Duration) (RefreshScope, bool) {
	timeout := receivedRefreshTimeout
	if scope.Library && ctx.Err() == nil && budget > 0 {
		timeout = budget
		if syncing {
			timeout = min(budget, s.indexRemaining)
		}
	}
	// Already installed files still need to be visible after cancellation.
	refresh, cancel := context.WithTimeout(context.WithoutCancel(ctx), timeout)
	defer cancel()
	if syncing && scope.Library {
		s.setProgress(&Progress{Step: "更新资料库索引", Phase: "indexing"})
		s.mu.Lock()
		if s.confirmedWaiters > 0 {
			s.mu.Unlock()
			return scope, false
		}
		s.cancelSyncIndex = cancel
		s.mu.Unlock()
		start := time.Now()
		defer func() {
			s.indexRemaining -= time.Since(start)
			s.mu.Lock()
			s.cancelSyncIndex = nil
			s.mu.Unlock()
		}()
	}
	if timeout > receivedRefreshTimeout {
		// Shutdown gives an active import only the ordinary cleanup window.
		stop := context.AfterFunc(ctx, func() {
			select {
			case <-refresh.Done():
			case <-time.After(receivedRefreshTimeout):
				cancel()
			}
		})
		defer stop()
	}
	failed := s.Changed(refresh, scope)
	if scope.Library && refresh.Err() != nil {
		failed.Library = true
	}
	timedOut := syncing && scope.Library && refresh.Err() == context.DeadlineExceeded && ctx.Err() == nil
	return failed, timedOut
}

func (s *Service) savePendingRefresh(scope RefreshScope, timedOut bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.savePendingRefreshLocked(scope, timedOut)
}

func (s *Service) savePendingRefreshLocked(scope RefreshScope, timedOut bool) {
	prior := s.pendingRefreshLocked()
	if scope.Library {
		s.cfg.PendingLibraryRoot = filepath.Clean(s.Roots.Library)
		if !prior.Library {
			s.cfg.IndexTimeouts = 0
		}
		if timedOut {
			s.cfg.IndexTimeouts++
		}
	} else if prior.Library {
		s.cfg.PendingLibraryRoot = ""
		s.cfg.IndexTimeouts = 0
	}
	if scope.Canvases {
		s.cfg.PendingCanvasRoot = filepath.Clean(s.Roots.Library)
	} else if prior.Canvases {
		s.cfg.PendingCanvasRoot = ""
	}
	if !scope.Library && !scope.Canvases {
		s.cfg.PendingPaths = nil
	}
	s.cfg.PendingAssistant = scope.Assistant
	s.saveLocked()
}

// LibraryMoved keeps unfinished index work after the library changed folders.
func (s *Service) LibraryMoved(from string) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.loadLocked()
	old, now := filepath.Clean(from), filepath.Clean(s.Roots.Library)
	changed := false
	for _, pending := range []*string{&s.cfg.PendingLibraryRoot, &s.cfg.PendingCanvasRoot} {
		if *pending == old {
			*pending, changed = now, true
		}
	}
	if changed {
		s.restoreIdle = false
		s.saveLocked()
	}
}

func (s *Service) deviceName() string { return DeviceName() }

// DeviceName labels this device in the remote manifest, in backups and on
// paired devices. The Android app passes the phone's model since the guest has
// no hostname.
func DeviceName() string {
	if d := os.Getenv("COURSIVE_DEVICE"); d != "" {
		return d
	}
	h, _ := os.Hostname()
	return h
}

func (s *Service) Status() Status {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.loadLocked()
	c := s.cfg
	kind := c.Kind
	if kind == "" {
		kind = "webdav"
	}
	return Status{TLSPin: c.TLSPin, Embedded: c.Embedded, Peer: c.peer(), PeerName: s.peerName(c), Switching: s.switching, BackupOnly: c.BackupOnly, FolderVersion: folderVersion, Kind: kind, LocalFolder: c.LocalFolder, Configured: c.configured(), URL: c.URL, User: c.User, HasPassword: c.Pass != "", Folder: c.Folder,
		ScopeConfirmationPending: c.configured() && !c.FullLibrary, Auto: c.Auto && c.FullLibrary, Media: c.Media, Video: c.Video, Device: s.deviceName(), Files: len(c.Base), Running: s.running,
		Progress: s.progress, Last: c.Last}
}

// normalize checks a WebDAV address and folder.
func normalize(raw, folder string) (string, string, error) {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil || (u.Scheme != "https" && u.Scheme != "http") || u.Host == "" {
		return "", "", errors.New("请填写以 https:// 或 http:// 开头的 WebDAV 地址")
	}
	for _, segment := range strings.Split(u.EscapedPath(), "/") {
		decoded, _ := url.PathUnescape(segment)
		if decoded != segment && (decoded == "." || decoded == "..") {
			return "", "", errors.New("WebDAV 地址不能包含转义的路径跳转")
		}
	}
	// Resolve literal dot segments without treating an escaped slash as a
	// separator. The credential key and outgoing request share this URL.
	u = (&url.URL{}).ResolveReference(u)
	escaped := u.EscapedPath()
	if !strings.HasSuffix(escaped, "/") {
		escaped += "/"
	}
	u.Path, _ = url.PathUnescape(escaped)
	u.RawPath = escaped
	if _, err := syncBase(u); err != nil {
		return "", "", err
	}
	folder = strings.Trim(strings.ReplaceAll(strings.TrimSpace(folder), "\\", "/"), "/")
	if folder == "" {
		folder = "Coursive"
	}
	for _, seg := range strings.Split(folder, "/") {
		if seg == "" || seg == "." || seg == ".." {
			return "", "", errors.New("同步目录名称不正确")
		}
	}
	return u.String(), folder, nil
}

func (s *Service) client(rawURL, folder, user, pass string) (*Client, error) {
	u, err := url.Parse(rawURL)
	if err != nil {
		return nil, err
	}
	dir := strings.TrimSuffix(u.String(), "/") + "/"
	if folder != "" {
		segs := strings.Split(folder, "/")
		for i, seg := range segs {
			segs[i] = url.PathEscape(seg)
		}
		dir += strings.Join(segs, "/") + "/"
	}
	base, err := url.Parse(dir)
	if err != nil {
		return nil, err
	}
	hc := s.HC
	if hc == nil {
		hc = &http.Client{Transport: &http.Transport{Proxy: http.ProxyFromEnvironment, ResponseHeaderTimeout: time.Minute}}
	}
	endpoint, err := registerEndpoint(base)
	if err != nil {
		return nil, err
	}
	return &Client{base: endpoint, User: user, Pass: pass, HC: hc}, nil
}

// Saved credentials belong to the normalized base address and account.
func (s *Service) webdavPassword(address, user string, supplied *string) (string, error) {
	if supplied != nil {
		return *supplied, nil
	}
	s.mu.Lock()
	s.loadLocked()
	sameOwner := s.cfg.URL == address && s.cfg.User == user
	pass, sealed := s.pass, s.cfg.Pass
	s.mu.Unlock()
	if !sameOwner {
		return "", nil
	}
	if pass != "" || sealed == "" {
		return pass, nil
	}
	// The vault may call back into Status. Only open the matching account.
	if s.Unseal != nil {
		if plain, err := s.Unseal(sealed); err == nil && plain != "" {
			return plain, nil
		}
	}
	return "", errStoredPassword
}

// Configure checks and installs a connection between sync and restore rounds.
func (s *Service) Configure(ctx context.Context, in Settings) (Status, error) {
	if err := ctx.Err(); err != nil {
		return Status{}, err
	}
	if !s.controlAvailable() {
		return Status{}, ErrBusy
	}
	if in.Kind != "" && in.Kind != "webdav" && in.Kind != "cloud" && in.Kind != "folder" {
		s.control.Unlock()
		return Status{}, errors.New("不支持的同步方式")
	}
	s.mu.Lock()
	epoch := s.epoch
	s.mu.Unlock()
	status, err := s.configureFolder(ctx, in, epoch)
	s.control.Unlock()
	if err == nil {
		s.publish("sync_changed", map[string]string{"what": "folder"})
	}
	return status, err
}

// SetAuto turns automatic sync on or off without checking the account.
func (s *Service) SetAuto(auto bool) (Status, error) {
	s.mu.Lock()
	s.loadLocked()
	next := s.cfg
	next.Auto = auto
	if auto {
		next.FullLibrary = true
	}
	if err := s.persistConfigLocked(next); err != nil {
		s.mu.Unlock()
		return Status{}, err
	}
	s.cfg = next
	if !auto {
		s.cancelWatchLocked()
		s.cancelPendingSyncLocked()
	}
	s.mu.Unlock()
	return s.Status(), nil
}

// Disconnect forgets the account between rounds. Files on both sides stay.
func (s *Service) Disconnect() error {
	if !s.controlAvailable() {
		return ErrBusy
	}
	s.mu.Lock()
	s.loadLocked()
	err := s.disconnectLocked()
	s.mu.Unlock()
	s.control.Unlock()
	if err != nil {
		return err
	}
	s.StopHost()
	s.publish("sync_changed", map[string]string{"what": "disconnect"})
	return nil
}

func (s *Service) setProgress(p *Progress) {
	s.mu.Lock()
	s.progress = p
	s.mu.Unlock()
	if p != nil {
		s.publish("sync_progress", p)
	}
}
