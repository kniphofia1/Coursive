package bootstrap

import (
	"os"
	"path/filepath"
	"testing"

	"github.com/walkerkiller/coursive/daemon/internal/spaces"
	"github.com/walkerkiller/coursive/daemon/internal/store"
)

func TestIndexRepairPreservesV5AndDeviceBindings(t *testing.T) {
	dir := t.TempDir()
	r, err := os.OpenRoot(dir)
	if err != nil {
		t.Fatal(err)
	}
	defer r.Close()
	cat, err := spaces.Initialize(r)
	if err != nil {
		t.Fatal(err)
	}
	marker, err := r.ReadFile(spaces.Marker)
	if err != nil {
		t.Fatal(err)
	}
	id := cat.Snapshot().Format.LibraryID
	index := filepath.Join(dir, "library.db")
	st, err := store.Open(index)
	if err != nil {
		t.Fatal(err)
	}
	if _, err = st.DB.Exec(`INSERT INTO device.media_bindings(library_id,media_id,path,offset_ms) VALUES(?,'sample','local.mp4',127)`, id); err != nil {
		t.Fatal(err)
	}
	if err = st.Close(); err != nil {
		t.Fatal(err)
	}
	for _, mode := range []string{"damaged", "missing"} {
		if mode == "damaged" {
			err = os.WriteFile(index, []byte("bad sqlite"), 0600)
		} else {
			err = os.Remove(index)
			if err == nil {
				err = os.WriteFile(index+"-wal", []byte("orphan"), 0600)
			}
		}
		if err != nil {
			t.Fatal(err)
		}
		if rebuild, err := prepareLibraryIndex(t.Context(), dir); err != nil || !rebuild {
			t.Fatal(mode, rebuild, err)
		}
		st, err = store.Open(index)
		if err != nil {
			t.Fatal(err)
		}
		if _, err = st.PrepareIndex(t.Context(), id, "new", true); err != nil {
			t.Fatal(err)
		}
		if err = st.Close(); err != nil {
			t.Fatal(err)
		}
		st, err = store.Open(index)
		if err != nil {
			t.Fatal(err)
		}
		if rebuild, err := st.PrepareIndex(t.Context(), id, "new", false); err != nil || !rebuild {
			t.Fatal("missed interrupted rebuild", err)
		}
		var offset int
		if err = st.DB.QueryRow("SELECT offset_ms FROM device.media_bindings WHERE library_id=?", id).Scan(&offset); err != nil || offset != 127 {
			t.Fatal(err, offset)
		}
		if err = st.ConfirmIndex(t.Context(), id, "new"); err != nil {
			t.Fatal(err)
		}
		if rebuild, err := st.PrepareIndex(t.Context(), id, "new", false); err != nil || rebuild {
			t.Fatal(err, rebuild)
		}
		if err = st.Close(); err != nil {
			t.Fatal(err)
		}
		if got, err := r.ReadFile(spaces.Marker); err != nil || string(got) != string(marker) {
			t.Fatal("altered library marker", err)
		}
		if _, err := spaces.Open(r); err != nil {
			t.Fatal(err)
		}
	}
}
