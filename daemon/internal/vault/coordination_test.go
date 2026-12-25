package vault

import (
	"sync"
	"testing"
	"time"
)

func TestSortedEntityLeases(t *testing.T) {
	var e Entities
	release := e.Acquire("right", "left", "left")
	unrelated := make(chan struct{})
	go func() { defer e.Acquire("third")(); close(unrelated) }()
	select {
	case <-unrelated:
	case <-time.After(time.Second):
		t.Fatal("unrelated entity blocked")
	}
	release()
	n := 0
	var group sync.WaitGroup
	for i := range 300 {
		group.Go(func() {
			keys := []string{"a", "b"}
			if i%2 == 0 {
				keys[0], keys[1] = keys[1], keys[0]
			}
			defer e.Acquire(keys...)()
			n++
		})
	}
	group.Wait()
	e.Lock()
	defer e.Unlock()
	if n != 300 || len(e.active) != 0 {
		t.Fatal(n, len(e.active))
	}
}
