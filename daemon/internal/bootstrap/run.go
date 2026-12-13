package bootstrap

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"
	"log/slog"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"sync"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/agent"
	"github.com/walkerkiller/coursive/daemon/internal/agentenv"
	"github.com/walkerkiller/coursive/daemon/internal/asr"
	"github.com/walkerkiller/coursive/daemon/internal/datasync"
	"github.com/walkerkiller/coursive/daemon/internal/dl"
	"github.com/walkerkiller/coursive/daemon/internal/events"
	"github.com/walkerkiller/coursive/daemon/internal/jobs"
	"github.com/walkerkiller/coursive/daemon/internal/library"
	"github.com/walkerkiller/coursive/daemon/internal/lms"
	"github.com/walkerkiller/coursive/daemon/internal/localasr"
	"github.com/walkerkiller/coursive/daemon/internal/media"
	"github.com/walkerkiller/coursive/daemon/internal/mineru"
	"github.com/walkerkiller/coursive/daemon/internal/notify"
	"github.com/walkerkiller/coursive/daemon/internal/pluginbridge"
	"github.com/walkerkiller/coursive/daemon/internal/server"
	"github.com/walkerkiller/coursive/daemon/internal/sources"
	"github.com/walkerkiller/coursive/daemon/internal/store"
	"github.com/walkerkiller/coursive/daemon/internal/vault"
)

type config struct {
	LibraryRoot string `json:"library_root"`
}

// WebHostConfig is passed directly to the private native WebKit owner.
type WebHostConfig struct {
	AssetKey       string `json:"assetKey"`
	Origin         string `json:"origin"`
	Token          string `json:"token"`
	HostKey        string `json:"hostKey"`
	ScheduledToken string `json:"scheduledToken"`
}

type Options struct {
	WebAssets                        string
	WebConfig                        func(WebHostConfig)
	DataDir, Library, DefaultLibrary string
	Addr, Node, AgentScript, Token   string
	ExternalProcessReason            string
	AcquireFolder                    datasync.FolderAccess
	Media                            media.MediaProvider
	PDF                              library.PDFProvider
}

type Ready struct {
	SettingsKey string `json:"settingsKey,omitempty"`
	Port        int    `json:"port"`
	Token       string `json:"token"`
	Library     string `json:"library"`
	Data        string `json:"data"`
	Version     string `json:"version"`
}

// Run serves until the caller cancels ctx. ready publishes a single initialized instance.
func Run(ctx context.Context, opts Options, ready func(Ready)) error {
	ctx, cancel := context.WithCancel(ctx)
	defer cancel()
	dataDir, libRoot, addr := opts.DataDir, opts.Library, opts.Addr
	node, agentScript := opts.Node, opts.AgentScript
	if err := os.MkdirAll(dataDir, 0o700); err != nil {
		return err
	}
	// The retired integration stored its sealed token and page index together.
	notionPath := filepath.Join(dataDir, "notion.json")
	if info, err := os.Lstat(notionPath); err == nil {
		if info.IsDir() {
			return errors.New("unexpected directory at retired Notion credential path")
		}
		if err := os.Remove(notionPath); err != nil && !os.IsNotExist(err) {
			return err
		}
	} else if !os.IsNotExist(err) {
		return err
	}
	cfgPath := filepath.Join(dataDir, "config.json")
	var cfg config
	if b, err := os.ReadFile(cfgPath); err == nil {
		json.Unmarshal(b, &cfg)
	}
	if libRoot != "" {
		cfg.LibraryRoot = libRoot
	}
	if cfg.LibraryRoot == "" {
		cfg.LibraryRoot = opts.DefaultLibrary
	}
	b, _ := json.MarshalIndent(cfg, "", "  ")
	if err := os.WriteFile(cfgPath, b, 0o600); err != nil {
		return err
	}

	token := opts.Token
	if token == "" {
		var t [24]byte
		rand.Read(t[:])
		token = hex.EncodeToString(t[:])
	}

	if err := os.MkdirAll(cfg.LibraryRoot, 0o755); err != nil {
		return err
	}
	st, err := store.Open(filepath.Join(cfg.LibraryRoot, "library.db"))
	if err != nil {
		return err
	}
	defer st.Close()
	lib, err := library.Open(cfg.LibraryRoot, st)
	if err != nil {
		return err
	}

	lib.PDF = opts.PDF
	lib.Media = opts.Media
	bus := events.New()
	vault.KeyPath = filepath.Join(dataDir, "seal.key")
	// Downloads and API clients honour the system's proxy environment.
	transport := http.DefaultTransport.(*http.Transport).Clone()
	eng := dl.New(transport, dl.Options{MaxConns: 8})
	sources.SetDaemonVersion(server.Version)
	reg := &sources.Registry{UnavailableReason: opts.ExternalProcessReason, Dir: filepath.Join(dataDir, "plugins", "sources"), DataDir: filepath.Join(dataDir, "sources"),
		Publish: bus.Publish}
	if err := reg.Load(); err != nil {
		slog.Warn("source plugins", "err", err)
	}
	defer reg.Stop()
	// The market reads the signed official index; COURSIVE_PLUGIN_INDEX names
	// a local, unsigned index.json instead (docs/specs/0025-plugin-marketplace.md).
	market := &sources.Market{Index: os.Getenv("COURSIVE_PLUGIN_INDEX"), IndexURL: sources.OfficialIndex, Keys: sources.OfficialKeys,
		Cache: filepath.Join(dataDir, "plugins", ".index"), Staging: filepath.Join(dataDir, "plugins", ".staging"),
		Registry: reg, HTTP: &http.Client{Transport: transport, Timeout: 5 * time.Minute}}
	market.Config = func(ctx context.Context) sources.MirrorConfig {
		kv, _ := st.Settings(ctx)
		return sources.ParseMirrorConfig(kv[sources.MirrorSetting])
	}
	os.RemoveAll(market.Staging)
	mgr := jobs.New(st, lib, nil, eng, asr.NewPool(filepath.Join(dataDir, "asr-usage.json")), bus)

	ln, err := net.Listen("tcp", addr)
	if err != nil {
		return err
	}
	port := ln.Addr().(*net.TCPAddr).Port
	base := fmt.Sprintf("http://127.0.0.1:%d", port)
	if ln.Addr().(*net.TCPAddr).IP.String() == "::1" {
		base = "http://" + ln.Addr().String()
	}

	rt := &agentenv.Manager{Dir: filepath.Join(dataDir, "runtime"), FlagNode: node,
		Publish: func(in agentenv.Install) { bus.Publish("runtime", in) }}
	if agentScript != "" {
		rt.AgentDir = filepath.Dir(filepath.Dir(agentScript)) // agent/src/host.mjs → agent
	}
	node, _ = rt.Node() // -node, else the Node.js an in-app install left
	hostKey := rand.Text()
	scheduledToken := rand.Text()
	var sup agent.AgentTransport = &agent.Supervisor{Node: node, Script: agentScript, Token: token, Env: []string{
		"COURSIVE_URL=" + base,
		"COURSIVE_HOST_KEY=" + hostKey,
		"COURSIVE_SCHEDULED_TOKEN=" + scheduledToken,
		"AGENT_DATA_DIR=" + filepath.Join(dataDir, "agent"), "LIBRARY_ROOT=" + cfg.LibraryRoot,
	}}
	var hostHandler http.Handler
	var settingsKey string
	if opts.WebAssets != "" {
		storage, err := agent.OpenHostStorage(filepath.Join(dataDir, "agent"), cfg.LibraryRoot, opts.WebAssets)
		if err != nil {
			ln.Close()
			return err
		}
		defer storage.Close()
		settingsKey = rand.Text()
		grants, err := agent.OpenProviderGrants(dataDir, os.DirFS(opts.WebAssets))
		if err != nil {
			ln.Close()
			return err
		}
		web := &agent.WebHost{Grants: grants, SettingsKey: settingsKey, AssetKey: rand.Text(), ScheduledToken: scheduledToken, WebTransport: &agent.WebTransport{Origin: base, Token: token, HostKey: hostKey}, Storage: storage, Assets: os.DirFS(opts.WebAssets)}
		sup = web
		hostHandler = web.Handler()
		rt.Embedded = true
		opts.WebConfig(WebHostConfig{Origin: base, Token: token, HostKey: hostKey, ScheduledToken: scheduledToken, AssetKey: web.AssetKey})
	}
	parser := mineru.NewService(filepath.Join(dataDir, "mineru.json"), vault.Seal, vault.Unseal)
	mgr.ParseCourseware = parser.Parse
	rt.Restart = sup.Restart
	local := &localasr.Manager{Dir: filepath.Join(dataDir, "asr")}
	srv := &server.Server{DeskPairFile: filepath.Join(dataDir, "active-desk.json"), DeskOrigin: base, Token: token, HostKey: hostKey, ScheduledToken: scheduledToken, Sources: reg, Market: market, St: st, Lib: lib, Jobs: mgr, Eng: eng, Bus: bus, Agent: sup, EmbeddedHost: hostHandler, Runtime: rt, Ctx: ctx, MinerU: parser, Local: local}
	if ip := ln.Addr().(*net.TCPAddr).IP.String(); ip == "127.0.0.1" || ip == "::1" {
		cleanup, err := srv.EnableAppBridge(filepath.Join(dataDir, "app-desk.json"))
		if err != nil {
			ln.Close()
			return err
		}
		defer cleanup()
	}
	local.Publish = srv.OnLocalASR
	// The assistant host is the plugin registry, the executor and the source
	// of the approval mode until the Plugin Fabric store lands.
	srv.Speech.System = pluginfabric.SystemVoice
	hostPlugins := &agent.Plugins{Agent: sup, Builtins: srv.PluginProviders}
	srv.PluginActions = &pluginbridge.Bridge{Registry: hostPlugins, Executor: hostPlugins, Approvals: hostPlugins}
	srv.PluginWebPages = hostPlugins
	srv.DocumentParsers = hostPlugins.DocumentParsers
	lib.PublishInk = pluginfabric.InkBus(ctx, func(ctx context.Context, event pluginfabric.InkEvent) {
		_ = sup.Call(ctx, "POST", "/events/card-ink", event, nil)
	})
	srv.PluginWebPreview = os.Getenv("COURSIVE_WEBUI_PREVIEW") == "1"
	srv.Notes = notify.Open(filepath.Join(dataDir, "notifications.json"), func(it notify.Item) { bus.Publish("notification", it) })
	srv.ApplySettings(ctx)
	mgr.Source = srv.Source
	mgr.ASR.Media = opts.Media
	srv.LMS = &lms.Service{Path: filepath.Join(dataDir, "lms.json"), Sources: srv.LMSSources, Notify: srv.Notes.Add,
		Publish: bus.Publish, Fetch: func(ctx context.Context, a sources.Address, dest string) error {
			return eng.Fetch(ctx, dl.Request{URL: a.URL, Header: a.Header(), Dest: dest}, nil)
		}}

	var workers sync.WaitGroup
	defer func() {
		cancel()
		workers.Wait()
		if opts.WebAssets != "" {
			mgr.WaitActive()
		}
	}()
	workers.Go(func() { reg.Refresh(ctx) })
	workers.Go(func() { mgr.Run(ctx) })
	srv.Data = &datasync.Service{AcquireFolder: opts.AcquireFolder, Roots: datasync.Roots{Library: cfg.LibraryRoot, Data: dataDir}, App: server.Version,
		State: srv.UserState, MergeState: srv.MergeUserState, ApplyFiles: lib.ApplySyncFiles, LearningState: srv.LearningState, MergeLearningState: srv.MergeLearningState, Changed: srv.DataArrived, Publish: bus.Publish,
		Seal: vault.Seal, Unseal: vault.Unseal}
	workers.Go(func() { srv.Data.Run(ctx) })
	workers.Go(func() { srv.RunWatcher(ctx) })
	workers.Go(func() { sup.Run(ctx) })
	workers.Go(func() {
		t := time.NewTicker(2 * time.Second)
		defer t.Stop()
		last := sup.Status()
		for {
			select {
			case <-ctx.Done():
				return
			case <-t.C:
				if cur := sup.Status(); cur != last {
					last = cur
					bus.Publish("agent", cur)
				}
			}
		}
	})

	hs := &http.Server{Handler: srv.Handler(), ReadHeaderTimeout: 10 * time.Second}
	if opts.WebAssets != "" {
		hs.BaseContext = func(net.Listener) context.Context { return ctx }
	}
	workers.Go(func() {
		<-ctx.Done()
		if opts.WebAssets != "" {
			// Stop returns to UIKit on a deadline. Keep the database owned until
			// cancelled request handlers have left their native callbacks.
			_ = hs.Shutdown(context.Background())
			srv.WaitStudyMedia()
			return
		}
		sctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
		defer cancel()
		if err := hs.Shutdown(sctx); err != nil {
			hs.Close()
		}
	})
	ready(Ready{SettingsKey: settingsKey, Port: port, Token: token, Library: cfg.LibraryRoot, Data: dataDir, Version: server.Version})
	slog.Info("daemon listening", "addr", ln.Addr().String(), "library", cfg.LibraryRoot)
	if err := hs.Serve(ln); err != nil && err != http.ErrServerClosed {
		return err
	}
	return nil
}
