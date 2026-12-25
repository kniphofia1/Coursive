package pluginfabric

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"slices"
	"sync"
	"time"
)

// Executor errors are deliberately distinct so the caller can tell a plugin
// fault from a host policy decision and from cancellation.
var (
	ErrExecutorUnavailable = errors.New("plugin executor unavailable")
	ErrPluginNotPrepared   = errors.New("plugin executor not prepared")
	ErrInvocationTimeout   = errors.New("plugin invocation timed out")
	ErrInvocationCancelled = errors.New("plugin invocation cancelled")
	ErrOutputTooLarge      = errors.New("plugin output exceeds limit")
	ErrHostAPIDenied       = errors.New("host API not allowed")
	ErrModuleDenied        = errors.New("module not allowed")
	ErrExecutorBusy        = errors.New("plugin executor is busy")
)

// ExecutorCapabilities describes one optional runtime family. The host uses
// this to decide whether a contribution can run on this device.
type ExecutorCapabilities struct {
	Kind                 string
	SupportsCancellation bool
	MaxConcurrent        int
	MaxMemoryBytes       int64
	MaxDeadline          time.Duration
}

// Executor is the runtime-neutral seam for an optional plugin engine. The
// Node Pi host keeps its own path; this interface is for bounded executors
// such as the MoeJS prototype.
type Executor interface {
	Prepare(ctx context.Context, manifest *Manifest) error
	Invoke(ctx context.Context, req Invocation) (InvocationResult, error)
	Dispose(ctx context.Context, pluginID string) error
	Capabilities() ExecutorCapabilities
}

// Invocation is one bounded call into a plugin runtime. HostAPIs and Modules
// are requests, not grants: the adapter checks them against its allowlists.
type Invocation struct {
	PluginID string
	Action   string
	Input    any
	HostAPIs []string
	Modules  []string
	Deadline time.Duration
	TraceID  string
}

// Result is a successful invocation. Output is JSON-marshalled once to enforce
// the output bound before the caller sees it.
type InvocationResult struct {
	Output   any
	Duration time.Duration
}

// Limits are the host's hard bounds for an executor. A zero field means the
// adapter's default applies.
type Limits struct {
	MaxMemoryBytes int64
	MaxOutputBytes int
	MaxDeadline    time.Duration
	MaxPoolSize    int
	MaxConcurrent  int
}

// Runtime is one isolated execution context. A real MoeJS engine implements
// this behind RuntimeFactory; tests use a fake.
type ExecutorRuntime interface {
	Invoke(ctx context.Context, req Invocation) (any, error)
	Close() error
}

// RuntimeFactory creates a runtime for one prepared plugin. Compilation and
// engine setup belong here so the adapter can reuse the compiled runtime.
type RuntimeFactory interface {
	New(ctx context.Context, manifest *Manifest, limits Limits, hostAPIs, modules []string) (ExecutorRuntime, error)
}

// MetricsSnapshot is a copy safe to hand to diagnostics or a benchmark.
type MetricsSnapshot struct {
	Invocations  int64
	Errors       int64
	Cancelled    int64
	Average      time.Duration
	P50          time.Duration
	P95          time.Duration
	RSSDeltaMB   float64
	CPUTimeMS    float64
	LastDuration time.Duration
}

// Percentiles describe recent work. Lifetime counts and average stay exact.
const durationWindow = 1024

type metrics struct {
	mu          sync.Mutex
	invocations int64
	errors      int64
	cancelled   int64
	total       time.Duration
	last        time.Duration
	durations   []time.Duration
	rssDeltaMB  float64
	cpuTimeMS   float64
}

func (m *metrics) record(d time.Duration, err error, cancelled bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	m.invocations++
	m.total += d
	m.last = d
	if len(m.durations) < durationWindow {
		m.durations = append(m.durations, d)
	} else {
		m.durations[(m.invocations-1)%durationWindow] = d
	}
	if err != nil {
		m.errors++
	}
	if cancelled {
		m.cancelled++
	}
}

func (m *metrics) snapshot() MetricsSnapshot {
	m.mu.Lock()
	sorted := slices.Clone(m.durations)
	out := MetricsSnapshot{Invocations: m.invocations, Errors: m.errors, Cancelled: m.cancelled,
		RSSDeltaMB: m.rssDeltaMB, CPUTimeMS: m.cpuTimeMS, LastDuration: m.last}
	if m.invocations > 0 {
		out.Average = m.total / time.Duration(m.invocations)
	}
	m.mu.Unlock()
	if len(sorted) > 0 {
		slices.Sort(sorted)
		out.P50 = percentile(sorted, 0.50)
		out.P95 = percentile(sorted, 0.95)
	}
	return out
}

func percentile(sorted []time.Duration, p float64) time.Duration {
	if len(sorted) == 0 {
		return 0
	}
	index := int(float64(len(sorted)-1) * p)
	return sorted[index]
}

type preparedPlugin struct {
	ready      chan struct{}
	prepareErr error
	runtime    ExecutorRuntime
	sem        chan struct{}
	wg         sync.WaitGroup
	closing    chan struct{}
	closed     chan struct{}
	closeErr   error
	hostAPIs   map[string]bool
	modules    map[string]bool
}

// MoeJSAdapter is the optional bounded executor prototype. It owns a runtime
// per prepared plugin, a concurrency semaphore and the host allowlists. It
// never holds a daemon token, the vault or a database handle.
type MoeJSAdapter struct {
	Factory  RuntimeFactory
	Limits   Limits
	HostAPIs []string
	Modules  []string

	mu      sync.Mutex
	plugins map[string]*preparedPlugin
	metrics metrics
}

const (
	defaultMaxOutputBytes = 1 << 20
	defaultMaxDeadline    = 5 * time.Second
	defaultMaxConcurrent  = 4
	defaultMaxPoolSize    = 32
)

func (a *MoeJSAdapter) limits() Limits {
	l := a.Limits
	if l.MaxOutputBytes <= 0 {
		l.MaxOutputBytes = defaultMaxOutputBytes
	}
	if l.MaxDeadline <= 0 {
		l.MaxDeadline = defaultMaxDeadline
	}
	if l.MaxConcurrent <= 0 {
		l.MaxConcurrent = defaultMaxConcurrent
	}
	if l.MaxPoolSize <= 0 {
		l.MaxPoolSize = defaultMaxPoolSize
	}
	return l
}

func (a *MoeJSAdapter) Capabilities() ExecutorCapabilities {
	l := a.limits()
	return ExecutorCapabilities{Kind: "moejs", SupportsCancellation: true, MaxConcurrent: l.MaxConcurrent,
		MaxMemoryBytes: l.MaxMemoryBytes, MaxDeadline: l.MaxDeadline}
}

// Prepare compiles one plugin runtime. It is idempotent for the same plugin id.
func (a *MoeJSAdapter) Prepare(ctx context.Context, manifest *Manifest) error {
	if a.Factory == nil {
		return ErrExecutorUnavailable
	}
	if manifest == nil || manifest.Coursive.ID == "" {
		return fmt.Errorf("plugin manifest has no id")
	}
	id := manifest.Coursive.ID
	a.mu.Lock()
	if a.plugins == nil {
		a.plugins = map[string]*preparedPlugin{}
	}
	if existing := a.plugins[id]; existing != nil {
		select {
		case <-existing.closing:
			a.mu.Unlock()
			return ErrExecutorBusy
		default:
		}
		a.mu.Unlock()
		select {
		case <-existing.closing:
			return ErrExecutorBusy
		case <-existing.ready:
			return existing.prepareErr
		case <-ctx.Done():
			return ctx.Err()
		}
	}
	l := a.limits()
	if len(a.plugins) >= l.MaxPoolSize {
		a.mu.Unlock()
		return fmt.Errorf("%w: runtime pool is full", ErrExecutorBusy)
	}
	// A pending compilation occupies a pool slot. Disposal can start while
	// the factory runs, but cannot close the runtime until it returns.
	p := &preparedPlugin{ready: make(chan struct{}), closing: make(chan struct{}), closed: make(chan struct{}),
		sem: make(chan struct{}, l.MaxConcurrent), hostAPIs: setOf(a.HostAPIs), modules: setOf(a.Modules)}
	a.plugins[id] = p
	a.mu.Unlock()

	runtime, err := a.Factory.New(ctx, manifest, l, a.HostAPIs, a.Modules)
	a.mu.Lock()
	defer a.mu.Unlock()
	p.runtime = runtime
	if err != nil {
		p.prepareErr = fmt.Errorf("prepare plugin %s: %w", id, err)
		delete(a.plugins, id)
	} else {
		select {
		case <-p.closing:
			p.prepareErr = ErrExecutorBusy
		default:
		}
	}
	close(p.ready)
	return p.prepareErr
}

// Invoke runs one action with a deadline, concurrency bound and output bound.
// A cancelled or timed-out call never records a successful result.
func (a *MoeJSAdapter) Invoke(ctx context.Context, req Invocation) (InvocationResult, error) {
	a.mu.Lock()
	p := a.plugins[req.PluginID]
	a.mu.Unlock()
	if p == nil {
		return InvocationResult{}, ErrPluginNotPrepared
	}
	for _, api := range req.HostAPIs {
		if !p.hostAPIs[api] {
			return InvocationResult{}, fmt.Errorf("%w: %s", ErrHostAPIDenied, api)
		}
	}
	for _, module := range req.Modules {
		if !p.modules[module] {
			return InvocationResult{}, fmt.Errorf("%w: %s", ErrModuleDenied, module)
		}
	}

	l := a.limits()
	deadline := req.Deadline
	if deadline <= 0 || deadline > l.MaxDeadline {
		deadline = l.MaxDeadline
	}
	callCtx, cancel := context.WithTimeout(ctx, deadline)
	defer cancel()

	select {
	case <-p.ready:
		if p.prepareErr != nil {
			return InvocationResult{}, ErrPluginNotPrepared
		}
	default:
		return InvocationResult{}, ErrPluginNotPrepared
	}
	select {
	case p.sem <- struct{}{}:
		defer func() { <-p.sem }()
	case <-p.closing:
		return InvocationResult{}, ErrPluginNotPrepared
	case <-callCtx.Done():
		a.metrics.record(0, callCtx.Err(), true)
		return InvocationResult{}, invocationContextError(callCtx)
	}

	// Serialize admission against closing. A queued call may have acquired
	// the semaphore at the same moment that disposal started.
	a.mu.Lock()
	select {
	case <-p.closing:
		a.mu.Unlock()
		return InvocationResult{}, ErrPluginNotPrepared
	default:
		p.wg.Add(1)
	}
	a.mu.Unlock()
	defer p.wg.Done()
	if callCtx.Err() != nil {
		a.metrics.record(0, callCtx.Err(), true)
		return InvocationResult{}, invocationContextError(callCtx)
	}
	start := time.Now()
	out, err := p.runtime.Invoke(callCtx, req)
	duration := time.Since(start)
	if callCtx.Err() != nil {
		a.metrics.record(duration, callCtx.Err(), true)
		return InvocationResult{}, invocationContextError(callCtx)
	}
	if err != nil {
		a.metrics.record(duration, err, false)
		return InvocationResult{}, err
	}
	encoded, err := json.Marshal(out)
	if err != nil {
		a.metrics.record(duration, err, false)
		return InvocationResult{}, fmt.Errorf("plugin output is not JSON: %w", err)
	}
	if len(encoded) > l.MaxOutputBytes {
		a.metrics.record(duration, ErrOutputTooLarge, false)
		return InvocationResult{}, fmt.Errorf("%w: %d > %d", ErrOutputTooLarge, len(encoded), l.MaxOutputBytes)
	}
	a.metrics.record(duration, nil, false)
	return InvocationResult{Output: out, Duration: duration}, nil
}

func invocationContextError(ctx context.Context) error {
	if errors.Is(ctx.Err(), context.DeadlineExceeded) {
		return fmt.Errorf("%w: %v", ErrInvocationTimeout, ctx.Err())
	}
	return fmt.Errorf("%w: %v", ErrInvocationCancelled, ctx.Err())
}

// Dispose closes one plugin runtime. It is safe to call more than once.
func (a *MoeJSAdapter) Dispose(ctx context.Context, pluginID string) error {
	a.mu.Lock()
	p := a.plugins[pluginID]
	if p == nil {
		a.mu.Unlock()
		return nil
	}
	select {
	case <-p.closing:
	default:
		close(p.closing)
		// One owner drains and closes even if all callers stop waiting.
		go a.drain(pluginID, p)
	}
	a.mu.Unlock()
	select {
	case <-p.closed:
		return p.closeErr
	case <-ctx.Done():
		return ctx.Err()
	}
}

func (a *MoeJSAdapter) drain(id string, p *preparedPlugin) {
	<-p.ready
	p.wg.Wait()
	if p.runtime != nil {
		p.closeErr = p.runtime.Close()
	}
	a.mu.Lock()
	if a.plugins[id] == p {
		delete(a.plugins, id)
	}
	close(p.closed)
	a.mu.Unlock()
}

// Metrics returns a copy of the adapter's counters.
func (a *MoeJSAdapter) Metrics() MetricsSnapshot { return a.metrics.snapshot() }
