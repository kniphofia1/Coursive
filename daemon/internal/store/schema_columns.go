package store

// ensureColumns adds columns that CREATE TABLE leaves unchanged on an existing index.
func (s *Store) ensureColumns() error {
	for _, c := range []struct{ table, name, ddl string }{
		{"schedule", "import_hash", `ALTER TABLE schedule ADD COLUMN import_hash TEXT NOT NULL DEFAULT ''`},
		{"quizzes", "canvas_id", `ALTER TABLE quizzes ADD COLUMN canvas_id TEXT NOT NULL DEFAULT ''`},
		{"courses", "prefs_updated_at", `ALTER TABLE courses ADD COLUMN prefs_updated_at INTEGER NOT NULL DEFAULT 0`},
		{"courses", "description", `ALTER TABLE courses ADD COLUMN description TEXT NOT NULL DEFAULT ''`},
		{"lectures", "sort_order", `ALTER TABLE lectures ADD COLUMN sort_order INTEGER`},
		{"courses", "source", `ALTER TABLE courses ADD COLUMN source TEXT NOT NULL DEFAULT ''`},
		{"courses", "url", `ALTER TABLE courses ADD COLUMN url TEXT NOT NULL DEFAULT ''`},
		{"lectures", "url", `ALTER TABLE lectures ADD COLUMN url TEXT NOT NULL DEFAULT ''`},
		{"jobs", "desk_owner", `ALTER TABLE jobs ADD COLUMN desk_owner TEXT NOT NULL DEFAULT ''`},
	} {
		var n int
		if err := s.DB.QueryRow(`SELECT COUNT(*) FROM pragma_table_info(?) WHERE name=?`, c.table, c.name).Scan(&n); err != nil {
			return err
		}
		if n == 0 && c.table == "jobs" {
			var exists bool
			if err := s.DB.QueryRow("SELECT EXISTS(SELECT 1 FROM main.sqlite_master WHERE type='table' AND name='jobs')").Scan(&exists); err != nil {
				return err
			}
			if !exists {
				continue
			}
		}
		if n == 0 {
			if _, err := s.DB.Exec(c.ddl); err != nil {
				return err
			}
		}
	}
	return nil
}
