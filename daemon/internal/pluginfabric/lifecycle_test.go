package pluginfabric

import (
	"context"
	"errors"
	"sync/atomic"
	"testing"
	"testing/synctest"
	"time"
)

type blockingFactory struct {
	entered chan struct{}
	release chan struct{}
}

func (f blockingFactory) New(ctx context.Context, _ *Manifest, _ Limits, _, _ []string) (ExecutorRuntime, error) {
	select {
	case f.entered <- struct{}{}:
		<-f.release
	default:
	}
	return &fakeRuntime{}, nil
}

func TestExecutorReservesCapacityDuringPrepare(t *testing.T) {
	f := blockingFactory{make(chan struct{}, 1), make(chan struct{})}
	a := &MoeJSAdapter{Factory: f, Limits: Limits{MaxPoolSize: 1}}
	done := make(chan error, 1)
	go func() { done <- a.Prepare(t.Context(), manifest("one")) }()
	<-f.entered
	// A second factory can only start when the first reservation is gone.
	f.entered <- struct{}{}
	err := a.Prepare(t.Context(), manifest("two"))
	close(f.release)
	if e := <-done; e != nil {
		t.Fatal(e)
	}
	if !errors.Is(err, ErrExecutorBusy) {
		t.Fatalf("second runtime admitted: %v", err)
	}
}

type lifetimeRuntime struct {
	calls, closes atomic.Int32
	release       chan struct{}
}

func (r *lifetimeRuntime) Invoke(ctx context.Context, req Invocation) (any, error) {
	r.calls.Add(1)
	<-r.release
	return "ok", nil
}
func (r *lifetimeRuntime) Close() error { r.closes.Add(1); return nil }

func TestExecutorDisposalRejectsQueuedWork(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		rt := &lifetimeRuntime{release: make(chan struct{})}
		a := adapter(rt, Limits{MaxConcurrent: 1})
		if err := a.Prepare(t.Context(), manifest("a")); err != nil {
			t.Fatal(err)
		}
		invoke := func(ch chan error) { _, err := a.Invoke(t.Context(), Invocation{PluginID: "a"}); ch <- err }
		first, second := make(chan error, 1), make(chan error, 1)
		go invoke(first)
		synctest.Wait()
		go invoke(second)
		synctest.Wait()
		disposals := make(chan error, 2)
		for range 2 {
			go func() { disposals <- a.Dispose(t.Context(), "a") }()
		}
		synctest.Wait()
		if rt.closes.Load() != 0 {
			t.Fatal("closed before drain")
		}
		close(rt.release)
		if err := <-first; err != nil {
			t.Fatal(err)
		}
		if err := <-second; !errors.Is(err, ErrPluginNotPrepared) {
			t.Errorf("queued call: %v", err)
		}
		for range 2 {
			if err := <-disposals; err != nil {
				t.Fatal(err)
			}
		}
		if calls, closes := rt.calls.Load(), rt.closes.Load(); calls != 1 || closes != 1 {
			t.Fatalf("calls=%d closes=%d", calls, closes)
		}
	})
}

func TestExecutorCancelledDisposalStillCloses(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		rt := &lifetimeRuntime{release: make(chan struct{})}
		a := adapter(rt, Limits{})
		if err := a.Prepare(t.Context(), manifest("a")); err != nil {
			t.Fatal(err)
		}
		go func() {
			if _, err := a.Invoke(t.Context(), Invocation{PluginID: "a"}); err != nil {
				t.Error(err)
			}
		}()
		synctest.Wait()
		ctx, cancel := context.WithCancel(t.Context())
		cancel()
		if err := a.Dispose(ctx, "a"); !errors.Is(err, context.Canceled) {
			t.Fatalf("dispose: %v", err)
		}
		close(rt.release)
		synctest.Wait()
		if rt.closes.Load() != 1 {
			t.Fatal("runtime leaked after cancelled disposal")
		}
	})
}

func BenchmarkExecutorMetrics(b *testing.B) {
	var m metrics
	for i := range 50000 {
		m.record(time.Duration(i%1000), nil, false)
	}
	b.ReportAllocs()
	for b.Loop() {
		m.snapshot()
	}
}

func TestExecutorLatencyWindowKeepsLifetimeTotals(t *testing.T) {
	var m metrics
	for range durationWindow {
		m.record(time.Second, nil, false)
	}
	for range durationWindow {
		m.record(time.Millisecond, nil, false)
	}
	report := m.snapshot()
	if report.Invocations != 2*durationWindow || report.P95 != time.Millisecond || report.Average != (time.Second+time.Millisecond)/2 {
		t.Fatalf("report=%+v", report)
	}
}
