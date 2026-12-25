package events

import (
	"testing"
	"testing/synctest"
)

func TestBackloggedSubscriberNeverStallsOthers(t *testing.T) {
	synctest.Test(t, func(t *testing.T) {
		bus := New()
		_, slow := bus.Subscribe()
		fast, unsubscribe := bus.Subscribe()
		defer unsubscribe()
		done := make(chan struct{})
		go func() {
			for i := range 2048 {
				bus.Publish("progress", i)
				<-fast
			}
			slow()
			close(done)
		}()
		synctest.Wait()
		select {
		case <-done:
		default:
			t.Fatal("backlogged observer blocked a draining observer")
		}
	})
}

func BenchmarkFanout(b *testing.B) {
	bus := New()
	for range 32 {
		bus.Subscribe()
	}
	fast, unsubscribe := bus.Subscribe()
	defer unsubscribe()
	for i := range 256 {
		bus.Publish("progress", i)
		<-fast
	}
	b.ReportAllocs()
	for b.Loop() {
		bus.Publish("progress", 42)
		<-fast
	}
}

func BenchmarkNoSubscribers(b *testing.B) {
	bus := New()
	b.ReportAllocs()
	for b.Loop() {
		bus.Publish("progress", 42)
	}
}

func TestUnsubscribeIsIdempotent(t *testing.T) {
	bus := New()
	first, removeFirst := bus.Subscribe()
	second, removeSecond := bus.Subscribe()
	removeFirst()
	removeFirst()
	bus.Publish("progress", 42)
	if len(first) != 0 || len(second) != 1 {
		t.Fatal("unsubscribed the wrong channel")
	}
	removeSecond()
	bus.Publish("progress", 43)
	if len(second) != 1 {
		t.Fatal("last removed subscriber still received events")
	}
}
