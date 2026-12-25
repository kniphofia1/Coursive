package upgrade

import (
	"encoding/json"
	"github.com/walkerkiller/coursive/daemon/internal/testfixture/v4"
	"os"
	"path/filepath"
	"testing"
)

func TestDeviceTranscriptChangedAfterStage(t *testing.T) {
	source, data := v4.Build(t), t.TempDir()
	dir := filepath.Join(data, "agent", "sessions", "nested")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	logPath := filepath.Join(dir, "transcript.jsonl")
	put := func(name, s string) {
		t.Helper()
		if err := os.WriteFile(name, []byte(s), 0600); err != nil {
			t.Fatal(err)
		}
	}
	body := `{"type":"session","id":"from-device","version":3}`
	put(logPath, body)
	put(filepath.Join(dir, "unrelated.json"), "unrelated")
	put(filepath.Join(data, "agent", "keys.json"), "unrelated")
	in := Inputs{DataDir: data}
	l, err := in.Stage(t.Context(), source, source, "shared-library", nil)
	if err != nil {
		t.Fatal(err)
	}
	shadow := source + ".migrating"
	t.Cleanup(func() { os.RemoveAll(shadow) })
	if l.Counts.Conversations != 2 {
		t.Fatal(l.Counts)
	}
	for _, item := range l.Inputs {
		if filepath.Base(item.Name) == "keys.json" || filepath.Base(item.Name) == "unrelated.json" {
			t.Fatal(item.Name)
		}
	}
	if _, err := Verify(t.Context(), source, shadow); err == nil {
		t.Fatal("manual verification included device input")
	}
	if _, err := in.Verify(t.Context(), source, shadow); err != nil {
		t.Fatal(err)
	}
	put(logPath, body+"\n"+`{"type":"message","id":"later"}`)
	if _, err := in.Verify(t.Context(), source, shadow); err == nil {
		t.Fatal("accepted stale transcript")
	}
	if _, err := in.Activate(t.Context(), source, nil, nil); err == nil {
		t.Fatal("activated stale transcript")
	}
	if _, err := os.Stat(source + ".v4.bak"); !os.IsNotExist(err) {
		t.Fatal("moved live source", err)
	}
	if _, err := os.Stat(filepath.Join(source, "courses")); err != nil {
		t.Fatal(err)
	}
}

func TestDeviceTranscriptPreservedFromDataDir(t *testing.T) {
	source, data := v4.Build(t), t.TempDir()
	dir := filepath.Join(data, "agent", "sessions")
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	for name, body := range map[string]string{
		"a_ok.jsonl":       `{"type":"session","id":"from-device","version":3}` + "\n",
		"b_conflict.jsonl": `{"type":"session","id":"from-device","version":3}` + "\n",
		"c_cut.jsonl":      `{"type":"sess`,
	} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(body), 0600); err != nil {
			t.Fatal(err)
		}
	}
	in := Inputs{DataDir: data}
	l, err := in.Stage(t.Context(), source, source, "shared-library", nil)
	if err != nil {
		t.Fatal(err)
	}
	shadow := source + ".migrating"
	t.Cleanup(func() { os.RemoveAll(shadow) })
	if _, err := in.Verify(t.Context(), source, shadow); err != nil {
		t.Fatal(err)
	}
	found := false
	for _, r := range l.Repairs {
		if r.Kind == "records_preserved" && r.Count == 2 {
			found = true
		}
	}
	if !found {
		t.Fatalf("expected 2 preserved device transcripts, got %+v", l.Repairs)
	}
}

func TestCleanupIgnoresExternalDeviceInputs(t *testing.T) {
	for _, tc := range []struct {
		name           string
		stripExternal  bool
		tamperBackup   string
		wantCleanupErr bool
	}{
		{name: "recorded external flag"},
		{name: "legacy beta5 ledger without external flag", stripExternal: true},
		{name: "tampered backup extra file still rejected", stripExternal: true, tamperBackup: "extra", wantCleanupErr: true},
		{name: "deleted backup session file still rejected on beta5 ledger", stripExternal: true, tamperBackup: "delete-backup-session", wantCleanupErr: true},
	} {
		t.Run(tc.name, func(t *testing.T) {
			source, data := v4.Build(t), t.TempDir()
			if tc.tamperBackup != "delete-backup-session" {
				if err := os.RemoveAll(filepath.Join(source, "agent")); err != nil {
					t.Fatal(err)
				}
			}
			dir := filepath.Join(data, "agent", "sessions")
			if err := os.MkdirAll(dir, 0700); err != nil {
				t.Fatal(err)
			}
			if err := os.WriteFile(filepath.Join(dir, "s1.jsonl"), []byte(`{"type":"session","id":"from-device","version":3}`+"\n"), 0600); err != nil {
				t.Fatal(err)
			}
			if tc.tamperBackup != "delete-backup-session" {
				if err := os.WriteFile(filepath.Join(data, "agent", "sessions-meta.json"), []byte(`{}`), 0600); err != nil {
					t.Fatal(err)
				}
			}
			in := Inputs{DataDir: data}
			if _, err := in.Stage(t.Context(), source, source, "shared-library", nil); err != nil {
				t.Fatal(err)
			}
			if _, err := in.Activate(t.Context(), source, nil, nil); err != nil {
				t.Fatal(err)
			}
			if tc.stripExternal {
				ledgerPath := filepath.Join(source, ledgerName)
				raw, err := os.ReadFile(ledgerPath)
				if err != nil {
					t.Fatal(err)
				}
				var l Ledger
				if err := json.Unmarshal(raw, &l); err != nil {
					t.Fatal(err)
				}
				for i := range l.Inputs {
					l.Inputs[i].External = false
				}
				out, err := json.Marshal(l)
				if err != nil {
					t.Fatal(err)
				}
				if err := os.WriteFile(ledgerPath, out, 0600); err != nil {
					t.Fatal(err)
				}
			}
			switch tc.tamperBackup {
			case "extra":
				if err := os.WriteFile(filepath.Join(source+".v4.bak", "extra.txt"), []byte("tampered"), 0600); err != nil {
					t.Fatal(err)
				}
			case "delete-backup-session":
				if err := os.Remove(filepath.Join(source+".v4.bak", "agent", "sessions-meta.json")); err != nil {
					t.Fatal(err)
				}
			}
			err := Cleanup(t.Context(), source, "shared-library")
			if tc.wantCleanupErr {
				if err == nil {
					t.Fatal("expected cleanup error for tampered backup")
				}
				return
			}
			if err != nil {
				t.Fatalf("Cleanup failed: %v", err)
			}
			if HasBackup(source) {
				t.Fatal("backup directory still exists after cleanup")
			}
		})
	}
}
