package datasync

import "testing"

func TestDatabaseSidecarsArePrivate(t *testing.T) {
	for _, db := range []string{"library.db", "device.db", "learning.db", "Device.DB"} {
		for _, suffix := range []string{"", "-wal", "-shm", "-journal"} {
			if _, ok := (Roots{}).Abs("library/" + db + suffix); ok {
				t.Errorf("portable database %s%s", db, suffix)
			}
		}
	}
}
