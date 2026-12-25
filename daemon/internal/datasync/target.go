package datasync

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
)

// The device, app process, loopback listener and credentials may all
// change while the exchange and the account that owns it stay the same.
func (c config) targetID() string {
	if c.URL == "" {
		// loadLocked supplies a default DAV collection even for file transports.
		c.Folder, c.User = "", ""
	}
	local := c.LocalFolder
	if local != "" && !strings.HasPrefix(local, "content:") && !strings.HasPrefix(local, "bookmark:") {
		local = filepath.Clean(local)
	}
	parts, _ := json.Marshal([]string{c.Kind, c.URL, c.Folder, c.User, local})
	return sum(parts)
}

func (c config) baseName(library string) string {
	return "library-base-" + library + "-" + c.targetID() + ".json"
}

// An old, unscoped baseline is admissible only for the connection that
// persisted matching entries. Keep it intact for rollback to old clients.
func (c config) readBase(dir, library string) ([]byte, error) {
	b, err := os.ReadFile(filepath.Join(dir, c.baseName(library)))
	if !os.IsNotExist(err) || c.BoundTarget != "" || !c.configured() {
		return b, err
	}
	prior, e := os.ReadFile(filepath.Join(dir, "library-base-"+library+".json"))
	if e != nil {
		return nil, e
	}
	var old folderBase
	if json.Unmarshal(prior, &old) != nil || old.Library != library {
		return nil, errLineage
	}
	// A v4 installation predates config.Base. The upgrade controller
	// validates its routes against the mapping and the offline bytes.
	if old.Version < folderVersion && len(c.Base) == 0 {
		return prior, nil
	}
	if len(c.Base) != len(old.Files) {
		return nil, errLineage
	}
	for p, f := range old.Files {
		if v, ok := c.Base[p]; !ok || v != f.Entry {
			return nil, errLineage
		}
	}
	return prior, nil
}
