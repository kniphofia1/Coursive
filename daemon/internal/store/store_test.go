package store

import (
	"context"
	"database/sql"
	"path/filepath"

	"testing"
)

func TestSearchAndNotes(t *testing.T) {
	ctx := context.Background()
	s, err := Open(filepath.Join(t.TempDir(), "t.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	if err := s.UpsertCourse(ctx, Course{ID: "1", Title: "海洋地质学"}); err != nil {
		t.Fatal(err)
	}
	if err := s.UpsertLectures(ctx, []Lecture{{ID: "10", CourseID: "1", Title: "第一讲"}}); err != nil {
		t.Fatal(err)
	}
	if err := s.ReplaceSegments(ctx, "10", []Segment{{0, 0, 1000, "今天我们讲板块构造理论"}, {1, 1000, 2000, "洋中脊扩张"}}); err != nil {
		t.Fatal(err)
	}
	if err := s.PutNote(ctx, Note{ID: "n1", CourseID: "1", LectureID: "10", Title: "板块笔记", Body: "板块构造理论要点"}); err != nil {
		t.Fatal(err)
	}
	hits, err := s.Search(ctx, "板块构造", "", 10)
	if err != nil {
		t.Fatal(err)
	}
	if len(hits) != 2 {
		t.Fatalf("want 2 hits, got %+v", hits)
	}
	hits, err = s.Search(ctx, "洋中", "1", 10)
	if err != nil || len(hits) != 1 {
		t.Fatalf("short query: %v %+v", err, hits)
	}
	// re-replace keeps FTS consistent
	if err := s.ReplaceSegments(ctx, "10", []Segment{{0, 0, 1000, "全新内容"}}); err != nil {
		t.Fatal(err)
	}
	hits, _ = s.Search(ctx, "板块构造", "", 10)
	if len(hits) != 1 || hits[0].Kind != "note" {
		t.Fatalf("after replace: %+v", hits)
	}
	cs, err := s.Courses(ctx)
	if err != nil || len(cs) != 1 {
		t.Fatal(err, cs)
	}
	ls, err := s.Lectures(ctx, "1")
	if err != nil || len(ls) != 1 || ls[0].Segments != 1 {
		t.Fatal(err, ls)
	}
}

func TestScheduleAndTimeline(t *testing.T) {
	ctx := context.Background()
	s, err := Open(filepath.Join(t.TempDir(), "t.db"))
	if err != nil {
		t.Fatal(err)
	}
	defer s.Close()
	s.UpsertCourse(ctx, Course{ID: "1", Title: "计算机视觉"})
	s.UpsertLectures(ctx, []Lecture{{ID: "10", CourseID: "1", Title: "第三讲"}})
	for i, d := range []string{"2026-10-20", "2026-10-15"} {
		if err := s.PutScheduleItem(ctx, ScheduleItem{ID: string(rune('a' + i)), Kind: "homework", Title: "作业", DueDate: d, CourseID: "1", LectureID: "10", Source: "agent"}); err != nil {
			t.Fatal(err)
		}
	}
	items, err := s.Schedule(ctx, ScheduleQuery{From: "2026-10-01"})
	if err != nil || len(items) != 2 || items[0].DueDate != "2026-10-15" || items[0].CourseTitle != "计算机视觉" {
		t.Fatalf("items %+v err %v", items, err)
	}
	items[0].Done = true
	s.PutScheduleItem(ctx, items[0])
	if open, _ := s.Schedule(ctx, ScheduleQuery{Open: true}); len(open) != 1 {
		t.Fatalf("open %d", len(open))
	}
	if err := s.ReplaceTimeline(ctx, "10", []Chapter{{StartMs: 0, EndMs: 1000, Title: "引言"}}); err != nil {
		t.Fatal(err)
	}
	if tl, _ := s.Timeline(ctx, "10"); len(tl) != 1 || tl[0].Title != "引言" {
		t.Fatalf("timeline %+v", tl)
	}
}

func TestSourceColumnsUpgradeAndKeep(t *testing.T) {
	path := filepath.Join(t.TempDir(), "old.db")
	db, err := sql.Open("sqlite", "file:"+path)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := db.Exec(`CREATE TABLE courses (id TEXT PRIMARY KEY, title TEXT NOT NULL, teacher TEXT NOT NULL DEFAULT '',
 teachers_json TEXT NOT NULL DEFAULT '[]', college TEXT NOT NULL DEFAULT '', term TEXT NOT NULL DEFAULT '', thumb TEXT NOT NULL DEFAULT '',
 start_at INTEGER NOT NULL DEFAULT 0, end_at INTEGER NOT NULL DEFAULT 0, lecture_total INTEGER NOT NULL DEFAULT 0,
 progress REAL NOT NULL DEFAULT 0, last_sub_id TEXT NOT NULL DEFAULT '', last_learn_at TEXT NOT NULL DEFAULT '',
 pinned INTEGER NOT NULL DEFAULT 0, hidden INTEGER NOT NULL DEFAULT 0, alias TEXT NOT NULL DEFAULT '', color TEXT NOT NULL DEFAULT '',
 dir TEXT NOT NULL DEFAULT '', synced_at INTEGER NOT NULL DEFAULT 0);
 INSERT INTO courses(id,title) VALUES('c1','Old');`); err != nil {
		t.Fatal(err)
	}
	db.Close()
	st, err := Open(path)
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	ctx := context.Background()
	c, err := st.Course(ctx, "c1")
	if err != nil || c.Source != "" || c.Title != "Old" {
		t.Fatalf("legacy row: %+v %v", c, err)
	}
	if err := st.UpsertCourse(ctx, Course{ID: "c1", Source: "demo/rec", URL: "https://example.edu/c1", Title: "New"}); err != nil {
		t.Fatal(err)
	}
	// a later sync without the optional fields keeps them
	if err := st.UpsertCourse(ctx, Course{ID: "c1", Title: "New"}); err != nil {
		t.Fatal(err)
	}
	if c, _ = st.Course(ctx, "c1"); c.Source != "demo/rec" || c.URL != "https://example.edu/c1" {
		t.Fatalf("source kept: %+v", c)
	}
	if err := st.UpsertLectures(ctx, []Lecture{{ID: "l1", CourseID: "c1", Title: "L", URL: "https://example.edu/l1"}}); err != nil {
		t.Fatal(err)
	}
	if l, err := st.Lecture(ctx, "l1"); err != nil || l.URL != "https://example.edu/l1" {
		t.Fatalf("lecture url: %+v %v", l, err)
	}
}

func TestExistingQueuedJobSurvivesSplit(t *testing.T) {
	filename := filepath.Join(t.TempDir(), "old.db")
	db, err := sql.Open("sqlite", "file:"+filename)
	if err != nil {
		t.Fatal(err)
	}
	oldSchema := `CREATE TABLE jobs(id TEXT PRIMARY KEY,course_id TEXT,lecture_id TEXT,kind TEXT,title TEXT DEFAULT '',state TEXT,done_bytes INTEGER DEFAULT 0,total_bytes INTEGER DEFAULT 0,progress REAL DEFAULT 0,error TEXT DEFAULT '',created_at INTEGER,updated_at INTEGER);`
	_, err = db.Exec(oldSchema)
	if err == nil {
		_, err = db.Exec(`INSERT INTO jobs(id,course_id,lecture_id,kind,state,created_at,updated_at)
		 VALUES('job','course','lecture','parse','queued',1,1)`)
	}
	closeErr := db.Close()
	if err != nil || closeErr != nil {
		t.Fatal(err, closeErr)
	}
	st, err := Open(filename)
	if err != nil {
		t.Fatal(err)
	}
	defer st.Close()
	j, err := st.Job(t.Context(), "job")
	if err != nil || j.State != "queued" {
		t.Fatalf("legacy parse job = %+v, %v", j, err)
	}
}

func TestDeviceTranscriptPolicyMigration(t *testing.T) {
	filename := filepath.Join(t.TempDir(), "library.db")
	open := func() *Store {
		st, err := Open(filename)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { st.Close() })
		return st
	}
	st := open()
	ctx := t.Context()
	if err := st.PutJob(ctx, Job{ID: "old", State: "queued", Kind: "transcript", LectureID: "l", CourseID: "c"}); err != nil {
		t.Fatal(err)
	}
	if _, err := st.DB.Exec("ALTER TABLE device.jobs DROP COLUMN local_transcript"); err != nil {
		t.Fatal(err)
	}
	if err := st.Close(); err != nil {
		t.Fatal(err)
	}
	for i := range 3 {
		st = open()
		var mode bool
		var state string
		if err := st.DB.QueryRow("SELECT local_transcript,state FROM device.jobs WHERE id='old'").Scan(&mode, &state); err != nil || mode != (i != 0) || state != "queued" {
			t.Fatal("reopen", i, err, mode, state)
		}
		if i == 0 {
			if _, err := st.DB.Exec("UPDATE device.jobs SET local_transcript=1 WHERE id='old'"); err != nil {
				t.Fatal(err)
			}
		}
		if err := st.Close(); err != nil {
			t.Fatal(err)
		}
	}
}

func TestAdditiveDeviceColumns(t *testing.T) {
	path := filepath.Join(t.TempDir(), "library.db")
	for i := 0; i < 3; i++ {
		s, err := Open(path)
		if err != nil {
			t.Fatal(err)
		}
		if i == 0 {
			_, err = s.DB.Exec(`DROP TABLE device.media_bindings;
CREATE TABLE device.media_bindings(library_id TEXT,media_id TEXT,path TEXT,PRIMARY KEY(library_id,media_id));
INSERT INTO device.media_bindings VALUES('library','id','local');`)
		} else {
			var path, sample string
			var offset int
			err = s.DB.QueryRow("SELECT path,sample_sha256,offset_ms FROM device.media_bindings WHERE media_id='id'").Scan(&path, &sample, &offset)
			if path != "local" || sample != "" || offset != 0 {
				t.Fatal(path, sample, offset, err)
			}
		}
		if err != nil {
			t.Fatal(err)
		}
		if err = s.Close(); err != nil {
			t.Fatal(err)
		}
	}
}
