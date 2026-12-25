package datasync

import (
	"encoding/json"
	"errors"
	"strings"
)

// Archive entries retain their root discriminator. Device manifests use
// the native spaces/, agent/ and data/profile/ namespaces on every transport.
type manifestFields folderManifest

func wirePath(name string) string {
	if strings.HasPrefix(name, "library/") {
		return strings.TrimPrefix(name, "library/")
	}
	if strings.HasPrefix(name, "data/agent/") {
		return strings.TrimPrefix(name, "data/")
	}
	return name
}
func localPath(name string) string {
	if strings.HasPrefix(name, "spaces/") || name == "migration-aliases.json" {
		return "library/" + name
	}
	if strings.HasPrefix(name, "agent/") {
		return "data/" + name
	}
	return name
}
func (m folderManifest) MarshalJSON() ([]byte, error) {
	out := manifestFields(m)
	if m.Version == folderVersion && m.Files != nil {
		out.Files = make(map[string]folderEntry, len(m.Files))
		for name, v := range m.Files {
			key := wirePath(name)
			if _, ok := out.Files[key]; ok {
				return nil, errors.New("duplicate manifest path")
			}
			out.Files[key] = v
		}
	}
	return json.Marshal(out)
}
func (m *folderManifest) UnmarshalJSON(raw []byte) error {
	var fields manifestFields
	if e := json.Unmarshal(raw, &fields); e != nil {
		return e
	}
	*m = folderManifest(fields)
	if m.Version == folderVersion && m.Files != nil {
		m.Files = make(map[string]folderEntry, len(fields.Files))
		for key, v := range fields.Files {
			name := localPath(key)
			if key != wirePath(name) {
				return errors.New("noncanonical manifest path")
			}
			m.Files[name] = v
		}
	}
	return nil
}
