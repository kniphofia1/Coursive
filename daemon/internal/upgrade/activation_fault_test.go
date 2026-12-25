package upgrade

import (
	"context"
	"errors"
	"io"
	"io/fs"
	"os"
	"path/filepath"
	"reflect"
	"syscall"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/upgrade/internal/legacy"
)

// The exchange can fail after writing part of a merged candidate. No failure
// is permission to publish it, even on the next boot.
func TestUpgradeInterruptedJoin(t *testing.T) {
	for _, fault := range []error{syscall.ENOSPC, fs.ErrPermission, io.ErrShortWrite} {
		t.Run(fault.Error(), func(t *testing.T) {
			src, shadow, _ := stageFixture(t)
			ledger, err := ReadLedger(shadow)
			if err != nil {
				t.Fatal(err)
			}
			root, err := os.OpenRoot(src)
			if err != nil {
				t.Fatal(err)
			}
			before, err := legacy.Scan(t.Context(), root)
			if err != nil {
				t.Fatal(err)
			}
			root.Close()
			_, err = ActivateJoined(t.Context(), src, nil, func(_ context.Context, dir string, l Ledger) error {
				if e := os.WriteFile(filepath.Join(dir, "interrupted"), []byte("partial"), 0600); e != nil {
					return e
				}
				return fault
			})
			if !errors.Is(err, fault) {
				t.Fatal("failure hidden", err)
			}
			for range 2 {
				if e := Recover(src); e != nil {
					t.Fatal(e)
				}
			}
			root, err = os.OpenRoot(src)
			if err != nil {
				t.Fatal(err)
			}
			after, err := legacy.Scan(t.Context(), root)
			root.Close()
			if err != nil || !reflect.DeepEqual(before, after) || HasBackup(src) {
				t.Fatal("source changed", err)
			}
			if _, e := Activate(t.Context(), src, src, nil); e == nil {
				t.Fatal("partial join published")
			}
			if err := os.RemoveAll(shadow); err != nil {
				t.Fatal(err)
			}
			if _, e := Stage(t.Context(), src, src, ledger.LibraryID, nil); e != nil {
				t.Fatal(e)
			}
			if _, e := Activate(t.Context(), src, src, nil); e != nil {
				t.Fatal(e)
			}
			if _, e := Verify(t.Context(), src+".v4.bak", src); e != nil {
				t.Fatal(e)
			}
			reopened, e := ReadLedger(src)
			if e != nil || !reflect.DeepEqual(ledger, reopened) {
				t.Fatal("reopened inventory differs", e)
			}
		})
	}
}

func TestUpgradeMissingAfterVerify(t *testing.T) {
	src, shadow, l := stageFixture(t)
	if err := os.Remove(filepath.Join(shadow, l.Outputs[0].Name)); err != nil {
		t.Fatal(err)
	}
	if _, err := Activate(t.Context(), src, src, nil); err == nil || HasBackup(src) {
		t.Fatal("published incomplete candidate")
	}
}
