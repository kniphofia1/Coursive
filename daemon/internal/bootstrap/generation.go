package bootstrap

import (
	"context"
	"net/http"
	"sync"

	"github.com/walkerkiller/coursive/daemon/internal/datasync"
	"github.com/walkerkiller/coursive/daemon/internal/server"
)

// RuntimeGeneration owns every request, worker, handle and deferred callback
// which can access one particular opening of the library.
type RuntimeGeneration struct {
	id      string
	epoch   uint64
	ctx     context.Context
	cancel  context.CancelFunc
	server  *server.Server
	handler http.Handler
	mu      sync.Mutex
	closing bool
	active  sync.WaitGroup
	cleanup []func()
}

func newGeneration(parent context.Context, epoch uint64) *RuntimeGeneration {
	ctx, cancel := context.WithCancel(parent)
	return &RuntimeGeneration{ctx: ctx, cancel: cancel, epoch: epoch}
}
func (g *RuntimeGeneration) closeWith(f func()) { g.cleanup = append(g.cleanup, f) }
func (g *RuntimeGeneration) acquire() bool {
	g.mu.Lock()
	defer g.mu.Unlock()
	if g.closing || g.ctx.Err() != nil {
		return false
	}
	g.active.Add(1)
	return true
}

func (g *RuntimeGeneration) Go(work func()) {
	if !g.acquire() {
		return
	}
	go func() { defer g.active.Done(); work() }()
}

func (g *RuntimeGeneration) folder(open datasync.FolderAccess) datasync.FolderAccess {
	if open == nil {
		return nil
	}
	return func(bookmark string) (string, func(), error) {
		if !g.acquire() {
			return "", nil, context.Canceled
		}
		path, release, err := open(bookmark)
		if err != nil {
			g.active.Done()
			return "", nil, err
		}
		return path, sync.OnceFunc(func() {
			defer g.active.Done()
			if release != nil {
				release()
			}
		}), nil
	}
}

func (g *RuntimeGeneration) close() {
	g.mu.Lock()
	g.closing = true
	g.mu.Unlock()
	// Parent context hooks can run inline during cancellation. Admissions
	// are already closed, so they can safely inspect this generation.
	g.cancel()
	g.active.Wait()
	if s := g.server; s != nil {
		s.StopTimers()
		if s.Data != nil {
			s.Data.StopTimers()
		}
	}
	for i := len(g.cleanup) - 1; i >= 0; i-- {
		g.cleanup[i]()
	}
}

type RuntimeSlot struct {
	mu      sync.Mutex
	current *RuntimeGeneration
}

func (s *RuntimeSlot) install(g *RuntimeGeneration) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.current != nil {
		panic("generation was not drained")
	}
	s.current = g
}
func (s *RuntimeSlot) Acquire() (*RuntimeGeneration, func()) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if g := s.current; g != nil && g.acquire() {
		return g, g.active.Done
	}
	return nil, nil
}
func (s *RuntimeSlot) Drain() {
	s.mu.Lock()
	old := s.current
	s.current = nil
	s.mu.Unlock()
	if old != nil {
		old.close()
	}
}
func (s *RuntimeSlot) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	g, release := s.Acquire()
	if g == nil {
		respond(w, 503, map[string]string{"error": "资料库正在切换"})
		return
	}
	defer release()
	if key := r.Header.Get("X-Coursive-Library"); key != "" && key != identity(g.id, g.epoch) {
		respond(w, 409, map[string]string{"error": "资料库已切换"})
		return
	}
	ctx, cancel := context.WithCancel(r.Context())
	defer cancel()
	stop := context.AfterFunc(g.ctx, cancel)
	defer stop()
	g.handler.ServeHTTP(w, r.WithContext(ctx))
}
