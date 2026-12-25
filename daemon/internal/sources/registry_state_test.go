package sources

import (
	"bytes"
	"os"
	"path/filepath"
	"sync/atomic"
	"testing"
	"time"
)

func installedSource(t *testing.T) (*Registry, string) {
	t.Helper()
	r, _ := newRegistry(t)
	dir := pluginFolder(t, "bin/provider")
	// No live executable is needed for registry tests.
	if err := os.WriteFile(filepath.Join(dir, "bin", "provider"), []byte("v1"), 0o700); err != nil {
		t.Fatal(err)
	}
	if _, err := r.Install(dir); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(r.Stop)
	return r, dir
}

func TestRegistryBrokenStateNeverEnablesProviders(t *testing.T) {
	r, dir := installedSource(t)
	if _, err := r.SetEnabled("fake", false); err != nil {
		t.Fatal(err)
	}
	bad := []byte(`{"plugins":`)
	if err := os.WriteFile(r.statePath(), bad, 0o600); err != nil {
		t.Fatal(err)
	}
	next := &Registry{Dir: r.Dir, DataDir: r.DataDir}
	defer next.Stop()
	if err := next.Load(); err == nil {
		t.Error("silently accepted corrupted enablement state")
	}
	if len(next.Providers()) != 0 {
		t.Error("corrupt settings enabled a native plugin")
	}
	if _, err := next.Install(dir); err == nil {
		t.Error("updated a package despite broken state")
	}
	if got, err := os.ReadFile(r.statePath()); err != nil || !bytes.Equal(got, bad) {
		t.Error("lost unreadable state", err)
	}
}

func TestRegistryFailedStateCommitPreservesPackage(t *testing.T) {
	r, dir := installedSource(t)
	if err := os.Remove(r.statePath()); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(r.statePath(), 0o700); err != nil {
		t.Fatal(err)
	}
	if _, err := r.SetEnabled("fake", false); err == nil || len(r.Providers()) != 1 {
		t.Error("failed toggle changed visible state", err)
	}
	if err := os.WriteFile(filepath.Join(dir, "bin", "provider"), []byte("v2"), 0o700); err != nil {
		t.Fatal(err)
	}
	if _, err := r.Install(dir); err == nil {
		t.Error("installation reported success despite failed state commit")
	}
	if err := r.Uninstall("fake"); err == nil {
		t.Error("removal reported success despite failed state commit")
	}
	if got, err := os.ReadFile(filepath.Join(r.Dir, "fake", "bin", "provider")); err != nil || string(got) != "v1" {
		t.Fatal("failed changes lost original package", string(got), err)
	}
}

func TestRegistryInterruptedReplacementRecoversPriorTree(t *testing.T) {
	r, _ := installedSource(t)
	if _, err := r.SetEnabled("fake", false); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(filepath.Join(r.Dir, "fake"), filepath.Join(r.Dir, ".previous-fake")); err != nil {
		t.Fatal(err)
	}
	next := &Registry{Dir: r.Dir, DataDir: r.DataDir}
	defer next.Stop()
	for range 2 {
		if err := next.Load(); err != nil {
			t.Fatal(err)
		}
		if got := next.Plugins(); len(got) != 1 || got[0].ID != "fake" || got[0].Enabled {
			t.Fatal("did not recover the disabled package", got)
		}
	}
}

func TestRegistryDisabledProviderHandleCannotRestart(t *testing.T) {
	r, _ := installedSource(t)
	p, err := r.Provider("fake/main")
	if err != nil {
		t.Fatal(err)
	}
	if _, err = r.SetEnabled("fake", false); err != nil {
		t.Fatal(err)
	}
	if err = p.Call(t.Context(), "courses.list", struct{}{}, nil); err == nil {
		t.Fatal("old handle restarted disabled provider")
	}
	if _, err = os.Stat(p.DataDir); !os.IsNotExist(err) {
		t.Error("disabled provider attempted process startup", err)
	}
}

func TestRegistryObserverCanChangeEnabledState(t *testing.T) {
	r, _ := installedSource(t)
	completed := make(chan error, 1)
	var called atomic.Bool
	r.Publish = func(string, any) {
		if called.CompareAndSwap(false, true) {
			if len(r.Providers()) != 0 {
				t.Error("observer saw old snapshot")
			}
			_, err := r.SetEnabled("fake", true)
			completed <- err
		}
	}
	go func() {
		_, err := r.SetEnabled("fake", false)
		if err != nil {
			completed <- err
		}
	}()
	select {
	case err := <-completed:
		if err != nil || len(r.Providers()) != 1 {
			t.Fatal("notification failed", err)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("observer could not start the next mutation")
	}
}

func TestRegistryPackageRollbackAndBackupConflict(t *testing.T) {
	r, _ := installedSource(t)
	dest := filepath.Join(r.Dir, "fake")
	previous := filepath.Join(r.Dir, ".previous-fake")
	absent := filepath.Join(r.Dir, ".missing")
	if ok, err := replacePackage(absent, dest, previous); ok || err == nil {
		t.Fatal("missing replacement published")
	}
	if _, err := ReadManifest(dest); err != nil {
		t.Fatal("rollback lost original", err)
	}
	if err := os.Mkdir(previous, 0o700); err != nil {
		t.Fatal(err)
	}
	if ok, err := replacePackage(absent, dest, previous); ok || err == nil {
		t.Fatal("accepted an occupied backup path")
	}
	if _, err := os.Stat(previous); err != nil {
		t.Fatal("lost existing backup directory", err)
	}
}

func TestRegistryRememberDisabledPackageAcrossTemporaryAbsence(t *testing.T) {
	r, dir := installedSource(t)
	if _, err := r.SetEnabled("fake", false); err != nil {
		t.Fatal(err)
	}
	if err := os.RemoveAll(filepath.Join(r.Dir, "fake")); err != nil {
		t.Fatal(err)
	}
	if err := r.Load(); err != nil {
		t.Fatal(err)
	}
	info, err := r.Install(dir)
	if err != nil || info.Enabled {
		t.Fatal("reactivated disabled package", err)
	}
}
