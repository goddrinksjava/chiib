package db

import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"

@(test)
test_open_exec_query_soa_columns :: proc(t: ^testing.T) {
	testing.expect(t, len(version()) > 0)

	d: DB
	testing.expect_value(t, open(&d, ":memory:"), Error.None)
	defer close(&d)

	testing.expect_value(t, exec_raw(&d, `
		CREATE TABLE items (
			id INTEGER PRIMARY KEY,
			title TEXT NOT NULL,
			score REAL,
			note TEXT,
			raw BLOB,
			always_null TEXT
		);
	`), Error.None)

	ch, e1 := exec(&d, "INSERT INTO items (id, title, score, note, raw) VALUES (?, ?, ?, ?, ?);", {
		i64(1), "Alpha", f64(9.5), nil, []u8{0xDE, 0xAD},
	})
	testing.expect_value(t, e1, Error.None)
	testing.expect_value(t, ch, i64(1))

	_, e2 := exec(&d, "INSERT INTO items (id, title, score, note, raw) VALUES (?, ?, ?, ?, ?);", {
		i64(2), "Beta", nil, "has note", []u8{0xBE, 0xEF},
	})
	testing.expect_value(t, e2, Error.None)

	res, qerr := query(&d, "SELECT id, title, score, note, raw, always_null FROM items ORDER BY id;")
	testing.expect_value(t, qerr, Error.None)
	defer result_destroy(&res)

	testing.expect_value(t, res.row_count, 2)
	testing.expect_value(t, len(res.cols), 6)

	// Dense non-null int column -> nulls == nil.
	id_col, id_ok := res.cols[0].data.(Column_Int)
	testing.expect(t, id_ok)
	testing.expect(t, id_col.nulls == nil)
	testing.expect_value(t, id_col.values[0], i64(1))
	testing.expect_value(t, id_col.values[1], i64(2))

	// Dense non-null text column.
	title_col, title_ok := res.cols[1].data.(Column_Text)
	testing.expect(t, title_ok)
	testing.expect(t, title_col.nulls == nil)
	testing.expect_value(t, title_col.values[0], "Alpha")
	testing.expect_value(t, title_col.values[1], "Beta")

	// Nullable float column (row 1 is NULL).
	score_col, score_ok := res.cols[2].data.(Column_Float)
	testing.expect(t, score_ok)
	testing.expect_value(t, len(score_col.nulls), 2)
	testing.expect(t, !score_col.nulls[0])
	testing.expect(t, score_col.nulls[1])
	testing.expect_value(t, score_col.values[0], f64(9.5))

	// Nullable text column where row 0 was NULL and row 1 promoted to Column_Text.
	note_col, note_ok := res.cols[3].data.(Column_Text)
	testing.expect(t, note_ok)
	testing.expect_value(t, len(note_col.nulls), 2)
	testing.expect(t, note_col.nulls[0])
	testing.expect(t, !note_col.nulls[1])
	testing.expect_value(t, note_col.values[1], "has note")

	// Blob column.
	raw_col, raw_ok := res.cols[4].data.(Column_Blob)
	testing.expect(t, raw_ok)
	testing.expect_value(t, len(raw_col.values[0]), 2)
	testing.expect_value(t, raw_col.values[0][0], u8(0xDE))

	// All-null column stays Column_Null.
	_, null_ok := res.cols[5].data.(Column_Null)
	testing.expect(t, null_ok)
}

@(test)
test_mixed_column_fallback :: proc(t: ^testing.T) {
	d: DB
	testing.expect_value(t, open(&d, ":memory:"), Error.None)
	defer close(&d)

	testing.expect_value(t, exec_raw(&d, "CREATE TABLE bag (v);"), Error.None)
	_, _ = exec(&d, "INSERT INTO bag VALUES (?);", {i64(42)})
	_, _ = exec(&d, "INSERT INTO bag VALUES (?);", {"hello"})
	_, _ = exec(&d, "INSERT INTO bag VALUES (?);", {nil})

	res, err := query(&d, "SELECT v FROM bag;")
	testing.expect_value(t, err, Error.None)
	defer result_destroy(&res)

	mc, ok := res.cols[0].data.(Column_Mixed)
	testing.expect(t, ok)
	testing.expect_value(t, len(mc.values), 3)
	iv, _ := mc.values[0].(i64)
	sv, _ := mc.values[1].(string)
	testing.expect_value(t, iv, i64(42))
	testing.expect_value(t, sv, "hello")
	testing.expect(t, mc.values[2] == nil)
}

@(test)
test_transactions_and_migrations :: proc(t: ^testing.T) {
	path := fmt.tprintf("/tmp/chiib-db-mig-%d.sqlite", time.now()._nsec)
	defer {
		_ = os.remove(path)
		_ = os.remove(fmt.tprintf("%s-wal", path))
		_ = os.remove(fmt.tprintf("%s-shm", path))
	}

	d: DB
	testing.expect_value(t, open(&d, path), Error.None)
	defer close(&d)

	migs := []Migration{
		{
			version = 1,
			name    = "create_topics",
			up_sql  = "CREATE TABLE topics (id INTEGER PRIMARY KEY, name TEXT NOT NULL);",
		},
		{
			version = 2,
			name    = "seed_topic",
			up_proc = proc(d: ^DB) -> Error {
				_, err := exec(d, "INSERT INTO topics (id, name) VALUES (?, ?);", {i64(1), "Android"})
				return err
			},
		},
	}

	testing.expect_value(t, migrate(&d, migs), Error.None)
	v, verr := user_version(&d)
	testing.expect_value(t, verr, Error.None)
	testing.expect_value(t, v, u32(2))

	// Re-running migrate is a no-op.
	testing.expect_value(t, migrate(&d, migs), Error.None)

	// Uncommitted Tx rolls back automatically via tx_end.
	{
		tx, berr := tx_begin(&d)
		testing.expect_value(t, berr, Error.None)
		defer tx_end(&tx)
		_, ierr := exec(&d, "INSERT INTO topics (id, name) VALUES (?, ?);", {i64(2), "Temp"})
		testing.expect_value(t, ierr, Error.None)
	}

	res, qerr := query(&d, "SELECT COUNT(*) AS n FROM topics;")
	testing.expect_value(t, qerr, Error.None)
	defer result_destroy(&res)
	cnt, _ := result_value_at(&res, 0, 0)
	testing.expect_value(t, cnt.(i64), i64(1))
}

@(test)
test_fts5_search_and_escape :: proc(t: ^testing.T) {
	testing.expect_value(t, fts_escape("hello world"), `"hello"* "world"*`)
	testing.expect_value(t, fts_escape("C++ OR (NOT) \"broken"), `"C"* "OR"* "NOT"* "broken"*`)
	testing.expect_value(t, fts_escape("exact", prefix = false), `"exact"`)
	testing.expect_value(t, fts_escape("   !!!  "), "")

	d: DB
	testing.expect_value(t, open(&d, ":memory:"), Error.None)
	defer close(&d)

	testing.expect_value(t, exec_raw(&d, `
		CREATE TABLE articles (id INTEGER PRIMARY KEY, title TEXT, body TEXT);
		CREATE VIRTUAL TABLE articles_fts USING fts5(title, body, content='articles', content_rowid='id');
		CREATE TRIGGER articles_ai AFTER INSERT ON articles BEGIN
			INSERT INTO articles_fts(rowid, title, body) VALUES (new.id, new.title, new.body);
		END;
	`), Error.None)

	_, _ = exec(&d, "INSERT INTO articles (id, title, body) VALUES (?, ?, ?);", {
		i64(1), "Jetpack Compose Performance", "Measuring frame times on Android",
	})
	_, _ = exec(&d, "INSERT INTO articles (id, title, body) VALUES (?, ?, ?);", {
		i64(2), "SQLite FTS5 Search", "Full-text indexing with BM25 ranking",
	})

	q := fts_escape("full text rank")
	res, err := query(&d, `
		SELECT a.id, a.title
		FROM articles_fts f
		JOIN articles a ON a.id = f.rowid
		WHERE articles_fts MATCH ?
		ORDER BY bm25(articles_fts);
	`, {q})
	testing.expect_value(t, err, Error.None)
	defer result_destroy(&res)

	testing.expect_value(t, res.row_count, 1)
	id_v, _ := result_value_at(&res, 0, 0)
	testing.expect_value(t, id_v.(i64), i64(2))
}

@(test)
test_type_info_struct_scanning :: proc(t: ^testing.T) {
	Kind :: enum u8 {
		Article,
		Video,
		Codelab,
	}

	News_Row :: struct {
		id:         i64,
		title:      string,
		bookmarked: bool,
		kind:       Kind,
		image_url:  Maybe(string) `db:"header_image_url"`,
		rating:     f32,
		ignored:    int `db:"-"`,
	}

	d: DB
	testing.expect_value(t, open(&d, ":memory:"), Error.None)
	defer close(&d)

	testing.expect_value(t, exec_raw(&d, `
		CREATE TABLE news (
			id INTEGER PRIMARY KEY,
			title TEXT NOT NULL,
			bookmarked INTEGER NOT NULL,
			kind TEXT NOT NULL,
			header_image_url TEXT,
			rating REAL NOT NULL
		);
	`), Error.None)

	_, _ = exec(&d, "INSERT INTO news VALUES (?, ?, ?, ?, ?, ?);", {
		i64(10), "Now in Android #100", i64(1), "Video", "https://example.com/a.png", f64(4.5),
	})
	_, _ = exec(&d, "INSERT INTO news VALUES (?, ?, ?, ?, ?, ?);", {
		i64(11), "Offline-first Architecture", i64(0), "Codelab", nil, f64(5.0),
	})

	rows, err := query_all(&d, News_Row, "SELECT id, title, bookmarked, kind, header_image_url, rating FROM news ORDER BY id;")
	testing.expect_value(t, err, Error.None)
	defer {
		for r in rows {
			delete(r.title)
			if url, ok := r.image_url.?; ok { delete(url) }
		}
		delete(rows)
	}

	testing.expect_value(t, len(rows), 2)
	testing.expect_value(t, rows[0].id, i64(10))
	testing.expect_value(t, rows[0].title, "Now in Android #100")
	testing.expect_value(t, rows[0].bookmarked, true)
	testing.expect_value(t, rows[0].kind, Kind.Video)
	url0, ok0 := rows[0].image_url.?
	testing.expect(t, ok0)
	testing.expect_value(t, url0, "https://example.com/a.png")
	testing.expect_value(t, rows[0].rating, f32(4.5))

	testing.expect_value(t, rows[1].id, i64(11))
	testing.expect_value(t, rows[1].bookmarked, false)
	testing.expect_value(t, rows[1].kind, Kind.Codelab)
	_, ok1 := rows[1].image_url.?
	testing.expect(t, !ok1)

	one, found, oerr := query_one(&d, News_Row, "SELECT id, title, bookmarked, kind, header_image_url, rating FROM news WHERE id = ?;", {i64(11)})
	testing.expect_value(t, oerr, Error.None)
	testing.expect(t, found)
	defer {
		delete(one.title)
		if url, ok := one.image_url.?; ok { delete(url) }
	}
	testing.expect_value(t, one.title, "Offline-first Architecture")
}
