package bootstrap

import (
	"context"
	"crypto/rand"
	"encoding/hex"

	"fmt"
	"log/slog"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"time"

	"github.com/walkerkiller/coursive/daemon/internal/pluginfabric"

	"github.com/walkerkiller/coursive/daemon/internal/agent"
	"github.com/walkerkiller/coursive/daemon/internal/asr"
	"github.com/walkerkiller/coursive/daemon/internal/canvas"
	"github.com/walkerkiller/coursive/daemon/internal/datasync"
	"github.com/walkerkiller/coursive/daemon/internal/devicelink"
	"github.com/walkerkiller/coursive/daemon/internal/dl"
	"github.com/walkerkiller/coursive/daemon/internal/events"
	"github.com/walkerkiller/coursive/daemon/internal/jobs"
	"github.com/walkerkiller/coursive/daemon/internal/library"
	"github.com/walkerkiller/coursive/daemon/internal/lms"
	"github.com/walkerkiller/coursive/daemon/internal/mineru"
	"github.com/walkerkiller/coursive/daemon/internal/notion"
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
	Media                            canvas.NativeMedia
	PDF                              canvas.PDFProvider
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
	dataDir, addr := opts.DataDir, opts.Addr
	if err := os.MkdirAll(dataDir, 0o700); err != nil {
		return err
	}
	selected, err := selectLibrary(ctx, opts)
	if err != nil {
		return fmt.Errorf("load or publish config.json: %w", err)
	}
	cfg := config{LibraryRoot: selected}

	token := opts.Token
	if token == "" {
		var t [24]byte
		rand.Read(t[:])
		token = hex.EncodeToString(t[:])
	}

	ln, err := net.Listen("tcp", addr)
	if err != nil {
		return err
	}
	port := ln.Addr().(*net.TCPAddr).Port
	base := fmt.Sprintf("http://127.0.0.1:%d", port)
	if ln.Addr().(*net.TCPAddr).IP.String() == "::1" {
		base = "http://" + ln.Addr().String()
	}

	defer ln.Close()
	if cfg.LibraryRoot == "" {
		return fmt.Errorf("missing library path")
	}
	vault.KeyPath = filepath.Join(dataDir, "seal.key")
	sources.SetDaemonVersion(server.Version)
	h := &DaemonHost{ctx: ctx, opts: opts, root: cfg.LibraryRoot, base: base, token: token, ip: ln.Addr().(*net.TCPAddr).IP.String(), bus: events.New()}
	if opts.WebAssets != "" {
		h.settingsKey = rand.Text()
	}
	if err = h.start(); err != nil {
		return err
	}
	hs := &http.Server{Handler: h.handler(), ReadHeaderTimeout: 10 * time.Second, BaseContext: func(net.Listener) context.Context { return ctx }}
	stopped := make(chan struct{})
	go func() {
		defer close(stopped)
		<-ctx.Done()
		deadline, stop := context.WithTimeout(context.Background(), 3*time.Second)
		defer stop()
		if err := hs.Shutdown(deadline); err != nil {
			hs.Close()
		}
	}()
	ready(Ready{SettingsKey: h.settingsKey, Port: port, Token: token, Library: h.location(), Data: dataDir, Version: server.Version})
	slog.Info("daemon listening", "addr", ln.Addr().String(), "library", h.location())
	err = hs.Serve(ln)
	cancel()
	<-stopped
	h.wait.Wait()
	h.slot.Drain()
	if err == http.ErrServerClosed {
		return nil
	}
	return err
}

func (h *DaemonHost) open(g *RuntimeGeneration, rebuild bool) error {
	opts, base, token, ctx, bus := h.opts, h.base, h.token, g.ctx, h.bus
	cfg := config{LibraryRoot: h.root}
	dataDir, node, agentScript := opts.DataDir, opts.Node, opts.AgentScript
	missing, err := prepareLibraryIndex(ctx, h.root)
	if err != nil {
		return fmt.Errorf("verify library index: %w", err)
	}
	root, err := vault.CreateRoot(cfg.LibraryRoot, 0o755)
	if err != nil {
		return err
	}
	root.Close()
	st, err := store.Open(filepath.Join(cfg.LibraryRoot, "library.db"))
	if err != nil {
		return err
	}
	g.closeWith(func() { st.Close() })
	moved, err := h.movedFrom(ctx)
	if err != nil {
		return err
	}
	if moved != "" {
		if err = st.RelocateMedia(ctx, moved, cfg.LibraryRoot); err != nil {
			return err
		}
	}
	lib, err := library.Open(cfg.LibraryRoot, st)
	if err != nil {
		return err
	}

	lib.PDF = opts.PDF
	lib.Media = opts.Media
	g.id = lib.Native.Snapshot().Format.LibraryID
	rebuild, err = st.PrepareIndex(ctx, g.id, server.Version, rebuild || missing)
	if err != nil {
		return err
	}
	if rebuild {
		if _, err = lib.Reindex(ctx); err != nil {
			return fmt.Errorf("rebuild library: %w", err)
		}
	}
	if err = st.ConfirmIndex(ctx, g.id, server.Version); err != nil {
		return err
	}
	// Downloads and API clients honour the system's proxy environment.
	transport := http.DefaultTransport.(*http.Transport).Clone()
	eng := dl.New(transport, dl.Options{MaxConns: 8})
	g.closeWith(transport.CloseIdleConnections)
	reg := &sources.Registry{UnavailableReason: opts.ExternalProcessReason, Dir: filepath.Join(dataDir, "plugins", "sources"), DataDir: filepath.Join(dataDir, "sources"),
		Publish: bus.Publish}
	if err := reg.Load(); err != nil {
		slog.Warn("source plugins", "err", err)
	}
	g.closeWith(reg.Stop)
	// The market reads the signed official index; COURSIVE_PLUGIN_INDEX names
	// a local, unsigned index.json instead (docs/specs/0025-plugin-marketplace.md).
	market := &sources.Market{OfflinePreview: os.Getenv("COURSIVE_PREVIEW_CHILD") == "1", Index: os.Getenv("COURSIVE_PLUGIN_INDEX"), IndexURL: sources.OfficialIndex, Keys: sources.OfficialKeys,
		Cache: filepath.Join(dataDir, "plugins", ".index"), Staging: filepath.Join(dataDir, "plugins", ".staging"),
		Registry: reg, HTTP: &http.Client{Transport: transport, Timeout: 5 * time.Minute}}
	market.Config = func(ctx context.Context) sources.MirrorConfig {
		kv, _ := st.Settings(ctx)
		return sources.ParseMirrorConfig(kv[sources.MirrorSetting])
	}
	os.RemoveAll(market.Staging)
	mgr := jobs.New(st, lib, nil, eng, asr.NewPool(filepath.Join(dataDir, "asr-usage.json")), bus)

	rt := &agent.EnvManager{Dir: filepath.Join(dataDir, "runtime"), FlagNode: node,
		Publish: func(in agent.EnvInstall) { bus.Publish("runtime", in) }}
	if agentScript != "" {
		rt.AgentDir = filepath.Dir(filepath.Dir(agentScript)) // agent/src/host.mjs → agent
	}
	node, _ = rt.Node() // -node, else the Node.js an in-app install left
	hostKey := rand.Text()
	scheduledToken := rand.Text()
	var sup agent.AgentTransport = &agent.Supervisor{Node: node, Script: agentScript, Token: token, Env: []string{
		"COURSIVE_URL=" + base,
		"COURSIVE_LIBRARY_SESSION=" + identity(g.id, g.epoch),
		"COURSIVE_HOST_KEY=" + hostKey,
		"COURSIVE_SCHEDULED_TOKEN=" + scheduledToken,
		"AGENT_DATA_DIR=" + filepath.Join(dataDir, "agent"), "LIBRARY_ROOT=" + cfg.LibraryRoot,
	}}
	var hostHandler http.Handler
	var settingsKey string
	if opts.WebAssets != "" {
		storage, err := agent.OpenHostStorage(filepath.Join(dataDir, "agent"), cfg.LibraryRoot, opts.WebAssets)
		if err != nil {

			return err
		}
		g.closeWith(func() { storage.Close() })
		settingsKey = h.settingsKey
		grants, err := agent.OpenProviderGrants(dataDir, os.DirFS(opts.WebAssets))
		if err != nil {

			return err
		}
		web := &agent.WebHost{Grants: grants, SettingsKey: settingsKey, AssetKey: rand.Text(), ScheduledToken: scheduledToken, WebTransport: &agent.WebTransport{Origin: base, Token: token, HostKey: hostKey}, Storage: storage, Assets: os.DirFS(opts.WebAssets)}
		sup = web
		hostHandler = web.Handler()
		rt.Embedded = true
		opts.WebConfig(WebHostConfig{Origin: base, Token: token, HostKey: hostKey, ScheduledToken: scheduledToken, AssetKey: web.AssetKey})
	}
	parser := mineru.NewService(filepath.Join(dataDir, "mineru.json"), vault.Seal, vault.Unseal)
	mgr.ParseCourseware = parser.ParseDirect
	rt.Restart = sup.Restart
	local := &asr.LocalManager{Dir: filepath.Join(dataDir, "asr")}
	srv := &server.Server{Launch: g.Go, DeskPairFile: filepath.Join(dataDir, "active-desk.json"), DeskOrigin: base, Token: token, HostKey: hostKey, ScheduledToken: scheduledToken, Sources: reg, Market: market, St: st, Lib: lib, Jobs: mgr, Eng: eng, Bus: bus, Agent: sup, EmbeddedHost: hostHandler, Runtime: rt, Ctx: ctx, MinerU: parser, Local: local}
	if ip := h.ip; ip == "127.0.0.1" || ip == "::1" {
		cleanup, err := srv.EnableAppBridge(filepath.Join(dataDir, "app-desk.json"))
		if err != nil {

			return err
		}
		g.closeWith(cleanup)
	}
	local.Publish = srv.OnLocalASR
	// The assistant host is the plugin registry, the executor and the source
	// of the approval mode until the Plugin Fabric store lands.
	srv.Speech.System = pluginfabric.SystemVoice
	hostPlugins := &agent.Plugins{Agent: sup, Builtins: srv.PluginProviders}
	srv.PluginActions = &pluginbridge.Bridge{Registry: hostPlugins, Executor: hostPlugins, Approvals: hostPlugins}
	srv.PluginWebPages = hostPlugins
	srv.DocumentParsers = hostPlugins.DocumentParsers
	// Only the Node host loads local ink observers.
	if nodeHost, ok := sup.(*agent.Supervisor); ok {
		lib.PublishInk = pluginfabric.InkBus(ctx, nodeHost.PublishInk)
	}
	srv.PluginWebPreview = os.Getenv("COURSIVE_WEBUI_PREVIEW") == "1"
	srv.Notes = events.OpenFeed(filepath.Join(dataDir, "notifications.json"), func(it events.Notification) {
		bus.Publish("notification", it)
	})
	srv.ApplySettings(ctx)
	mgr.Source = srv.Source
	mgr.ASR.Media = opts.Media
	srv.LMS = &lms.Service{Path: filepath.Join(dataDir, "lms.json"), Sources: srv.LMSSources, Notify: srv.Notes.Add,
		Publish: bus.Publish, Fetch: func(ctx context.Context, a sources.Address, dest string) error {
			return eng.Fetch(ctx, dl.Request{URL: a.URL, Header: a.Header(), Dest: dest}, nil)
		}}

	g.server = srv
	g.closeWith(func() { mgr.WaitActive(); srv.WaitStudyMedia() })
	srv.Notion = &notion.Service{Path: filepath.Join(dataDir, "notion.json"), Docs: srv.NotionDocs, Publish: bus.Publish,
		HC: &http.Client{Timeout: 2 * time.Minute, Transport: transport}}
	link, err := devicelink.Open(dataDir, devicelink.Port)
	if err != nil {
		// Only sync between devices needs it. The library stays usable.
		slog.Warn("device links unavailable", "err", err)
	} else {
		link.Name = datasync.DeviceName
		link.Seal, link.Unseal = vault.Seal, vault.Unseal
		link.Changed = func() { bus.Publish("devices_changed", nil) }
		link.Here = srv.Here
		srv.ServeCards(link)
		srv.ServeWork(link)
		link.Elsewhere = func() { bus.Publish("places_changed", nil) }
		g.closeWith(link.Close)
	}
	srv.Data = &datasync.Service{Link: link, Adopt: h.adopt, Cloud: st, Launch: g.Go, AcquireFolder: g.folder(opts.AcquireFolder), Roots: datasync.Roots{Library: cfg.LibraryRoot, Data: dataDir}, App: server.Version,
		State: srv.UserState, MergeState: srv.MergeUserState, ApplyFiles: lib.ApplySyncFiles, LearningState: srv.LearningState, MergeLearningState: srv.MergeLearningState, Changed: srv.DataArrived, Publish: bus.Publish,
		Seal: vault.Seal, Unseal: vault.Unseal}
	if moved != "" {
		srv.Data.LibraryMoved(moved)
		if err = h.settleMoved(ctx); err != nil {
			return err
		}
	}
	if err = h.prepareReplication(srv.Data); err != nil {
		return err
	}
	if e := srv.Data.ResumeHost(); e != nil {
		slog.Warn("sync host unavailable", "err", e)
	}
	g.closeWith(srv.Data.StopHost)
	if link != nil {
		if e := link.Resume(); e != nil {
			slog.Warn("paired devices cannot connect", "err", e)
		}
		g.Go(func() { link.Run(ctx) })
		g.Go(func() { srv.FollowCards(ctx, link) })
		g.Go(func() { srv.FollowWork(ctx, link) })
	}
	g.handler = srv.Handler()
	g.Go(func() { reg.Refresh(ctx) })
	g.Go(func() { mgr.Run(ctx) })
	g.Go(func() { srv.Data.Run(ctx) })
	g.Go(func() { srv.RunWatcher(ctx) })
	g.Go(func() { sup.Run(ctx) })
	g.Go(func() {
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

	return nil
}
