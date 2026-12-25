package vault

import (
	"slices"
	"sync"
)

// Entities coordinates one generation. Structural changes take exclusive access.
// Regular operations pin the structure, then acquire each distinct key in lexical
// order. Callers must not upgrade or nest leases. Release before streaming.
type Entities struct {
	sync.RWMutex
	table  sync.Mutex
	active map[string]*entryLock
}
type entryLock struct {
	gate       sync.Mutex
	references int
}

func (e *Entities) Acquire(keys ...string) func() {
	keys = slices.Clone(keys)
	slices.Sort(keys)
	keys = slices.Compact(keys)
	e.RLock()
	e.table.Lock()
	if e.active == nil {
		e.active = make(map[string]*entryLock)
	}
	entries := make([]*entryLock, len(keys))
	for i, k := range keys {
		l := e.active[k]
		if l == nil {
			l = &entryLock{}
			e.active[k] = l
		}
		l.references++
		entries[i] = l
	}
	e.table.Unlock()
	for _, l := range entries {
		l.gate.Lock()
	}
	return func() {
		for i := len(entries) - 1; i >= 0; i-- {
			entries[i].gate.Unlock()
		}
		e.table.Lock()
		for i, k := range keys {
			entries[i].references--
			if entries[i].references == 0 {
				delete(e.active, k)
			}
		}
		e.table.Unlock()
		e.RUnlock()
	}
}

// Commits orders short disk publication and the corresponding SQLite
// transaction after entity leases. An index rebuild is a separate maintenance
// operation, exclusive with publishers, and never owns the commit mutex.
type Commits struct {
	maintenance sync.RWMutex
	commit      sync.Mutex
}

func (c *Commits) Lock()           { c.maintenance.RLock(); c.commit.Lock() }
func (c *Commits) Unlock()         { c.commit.Unlock(); c.maintenance.RUnlock() }
func (c *Commits) Rebuild() func() { c.maintenance.Lock(); return c.maintenance.Unlock }

// Outside suspends the commit while reading a private lease or sizing an
// optimistic snapshot. Callers recheck the destination before publication.
func (c *Commits) Outside(read func() error) error {
	c.Unlock()
	defer c.Lock()
	return read()
}
