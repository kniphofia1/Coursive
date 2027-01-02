package store

import (
	"context"
	"database/sql"
	"database/sql/driver"
	_ "embed"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"strings"

	"github.com/walkerkiller/coursive/daemon/internal/vault"
	"modernc.org/sqlite"
)

//go:embed durable.sql
var durableSchema string

// ATTACH is per physical connection. Use a connector scoped to one library
// so reopening connections cannot inherit a different library's state.
type libraryConnector struct {
	driver.Connector
	device, learning string
}

func (c libraryConnector) Connect(ctx context.Context) (driver.Conn, error) {
	conn, err := c.Connector.Connect(ctx)
	if err != nil {
		return nil, err
	}
	exec := conn.(driver.ExecerContext)
	for _, db := range []struct{ alias, file string }{{"device", c.device}, {"learning", c.learning}} {
		if _, err = exec.ExecContext(ctx, "ATTACH DATABASE ? AS "+db.alias, []driver.NamedValue{{Ordinal: 1, Value: db.file}}); err != nil {
			conn.Close()
			return nil, err
		}
	}
	return conn, nil
}

func openIndex(filename string) (*sql.DB, error) {
	abs, err := vault.ExternalPath(filename)
	if err != nil {
		return nil, err
	}
	dir := filepath.Dir(abs)
	root, err := vault.OpenExternalRoot(dir)
	if err != nil {
		return nil, err
	}
	defer root.Close()
	file := func(base string) string {
		if filepath.Base(abs) != "library.db" {
			base = filepath.Base(abs) + "." + base
		}
		return filepath.Join(dir, base)
	}
	device, learning := file("device.db"), file("learning.db")
	for _, name := range []string{device, learning} {
		f, e := vault.At(root).OpenFile(filepath.Base(name), os.O_CREATE|os.O_RDWR, 0600)
		if e != nil {
			return nil, e
		}
		if e = f.Close(); e != nil {
			return nil, e
		}
	}
	p := filepath.ToSlash(abs)
	if !strings.HasPrefix(p, "/") {
		p = "/" + p
	}
	uri := url.URL{Scheme: "file", Path: p}
	base, err := sqlite.NewConnector(uri.String() + "?_pragma=journal_mode(WAL)&_pragma=foreign_keys(1)&_pragma=busy_timeout(5000)&_pragma=synchronous(NORMAL)")
	if err != nil {
		return nil, err
	}
	return sql.OpenDB(libraryConnector{base, device, learning}), nil
}

// Copy before retiring each source table. Attached WAL commits need not be
// atomic across files. The second transaction only drops verified copies.
func (s *Store) splitDatabases() error {
	if _, err := s.DB.Exec(durableSchema); err != nil {
		return err
	}
	// Keep upgrades additive even on a device whose index was just rebuilt.
	for _, c := range []struct{ table, name, definition string }{
		{"jobs", "local_transcript", "INTEGER NOT NULL DEFAULT 0"},
		{"jobs", "desk_owner", "TEXT NOT NULL DEFAULT ''"},
		{"media_bindings", "sha256", "TEXT NOT NULL DEFAULT ''"},
		{"media_bindings", "sample_sha256", "TEXT NOT NULL DEFAULT ''"},
		{"media_bindings", "size", "INTEGER NOT NULL DEFAULT 0"},
		{"media_bindings", "offset_ms", "INTEGER NOT NULL DEFAULT 0"},
		{"sync_outbox", "size", "INTEGER NOT NULL DEFAULT 0"},
		{"sync_cursors", "receipt", "TEXT NOT NULL DEFAULT ''"},
		{"library_checks", "pending_rebuild", "INTEGER NOT NULL DEFAULT 0"},
	} {
		var exists bool
		if err := s.DB.QueryRow(`SELECT EXISTS(SELECT 1 FROM pragma_table_info(?,'device') WHERE name=?)`, c.table, c.name).Scan(&exists); err != nil {
			return err
		}
		if !exists {
			if _, err := s.DB.Exec("ALTER TABLE device." + c.table + " ADD COLUMN " + c.name + " " + c.definition); err != nil {
				return err
			}
		}
	}
	for _, t := range []struct{ db, name, cols, source string }{
		{"device", "activity_reports", "id,at", ""},
		{"device", "settings", "key,value", ""},
		{"device", "desk_viewports", "canvas_id,x,y,width,height", ""},
		{"device", "jobs", jobColumns + ",desk_owner", ""},
		{"learning", "playback", "lecture_id,position_ms,duration_ms,speed,updated_at", ""},
		{"learning", "bookmarks", "id,lecture_id,t_ms,label,created_at,sync_id,updated_at,deleted", ""},
		{"learning", "canvas_visits", "canvas_id,kind,id,opened_at", "CASE kind WHEN 'lecture' THEN 'lec:' ELSE 'nb:' END||id,kind,id,opened_at"},
	} {
		var exists bool
		if err := s.DB.QueryRow("SELECT EXISTS(SELECT 1 FROM main.sqlite_master WHERE type='table' AND name=?)", t.name).Scan(&exists); err != nil {
			return err
		}
		if !exists {
			continue
		}
		if t.source == "" {
			t.source = t.cols
		}
		dest := t.db + "." + t.name
		from := "SELECT " + t.source + " FROM main." + t.name
		if _, err := s.DB.Exec("INSERT OR IGNORE INTO " + dest + "(" + t.cols + ") " + from); err != nil {
			return err
		}
		if err := s.retireTable(t.name, from+" EXCEPT SELECT "+t.cols+" FROM "+dest); err != nil {
			return err
		}
	}
	for _, rows := range []providerRows{providerCourses, providerLectures} {
		if err := rows.initialize(s.DB); err != nil {
			return err
		}
	}
	if err := s.captureProviderDetails(); err != nil {
		return err
	}
	_, err := s.DB.Exec(`INSERT INTO learning.course_preferences
 SELECT id,pinned,hidden,alias,color,MAX(prefs_updated_at,1) FROM courses
 WHERE prefs_updated_at>0 OR pinned OR hidden OR alias<>'' OR color<>''
 ON CONFLICT(id) DO NOTHING`)
	return err
}

func (s *Store) retireTable(name, difference string) error {
	tx, err := s.DB.Begin()
	if err != nil {
		return err
	}
	defer tx.Rollback()
	var conflict bool
	if err = tx.QueryRow("SELECT EXISTS(" + difference + ")").Scan(&conflict); err != nil {
		return err
	}
	if conflict {
		return fmt.Errorf("conflicting durable state for %s", name)
	}
	if _, err = tx.Exec("DROP TABLE main." + name); err != nil {
		return err
	}
	return tx.Commit()
}
