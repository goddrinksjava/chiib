package luau_std

import "core:strings"
import "core:testing"
import "core:time"
import db_pkg "chiib:db"
import luau "chiib:luau"
import ui "chiib:ui"

@(test)
test_async_db_luau_coroutine :: proc(t: ^testing.T) {
	migs := []db_pkg.Migration{
		{
			version = 1,
			name    = "init_articles",
			up_sql  = `
				CREATE TABLE articles (id INTEGER PRIMARY KEY, title TEXT NOT NULL);
				CREATE VIRTUAL TABLE articles_fts USING fts5(title, content='articles', content_rowid='id');
				CREATE TRIGGER articles_ai AFTER INSERT ON articles BEGIN
					INSERT INTO articles_fts(rowid, title) VALUES (new.id, new.title);
				END;
			`,
		},
	}

	w: db_pkg.Worker
	testing.expect_value(t, db_pkg.worker_open(&w, {path = ":memory:", migrations = migs}), db_pkg.Error.None)
	defer db_pkg.worker_close(&w)

	rt: luau.Runtime
	testing.expect(t, luau.init(&rt, {modules = {db(&w)}}))
	defer luau.destroy(&rt)

	logged: string
	rt.on_log = proc(mod, msg: string, user: rawptr) {
		out := (^string)(user)
		delete(out^)
		out^ = strings.clone(msg)
	}
	rt.log_user = &logged
	defer delete(logged)

	src := `
return {
	init = function() return { started = false, result = "pending" } end,
	frame = function(st)
		if not st.started then
			st.started = true
			task.spawn(function()
				local ch, e1 = db.exec("INSERT INTO articles (id, title) VALUES (?, ?);", { 1, "SQLite FTS5 Coroutines" })
				if e1 ~= nil then
					st.result = "exec_err:" .. e1
					return
				end
				local q = db.fts_escape("sqlite coro")
				local res, e2 = db.query([[
					SELECT a.id, a.title
					FROM articles_fts f
					JOIN articles a ON a.id = f.rowid
					WHERE articles_fts MATCH ?;
				]], { q })
				if e2 ~= nil then
					st.result = "query_err:" .. e2
					return
				end
				st.result = tostring(ch) .. ":" .. tostring(res.row_count) .. ":" .. tostring(res.cols[1].values[1]) .. ":" .. res.cols[2].values[1]
			end)
		end
		chiib.log(st.result)
	end,
}
`
	mod_id, lerr := luau.load_module(&rt, "db_coro.luau", src, {})
	testing.expect_value(t, lerr.kind, luau.Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	for step in 0 ..< 100 {
		ui.begin_frame(&ctx, {400, 300}, 1, i64(step) * 16)
		if ui.column_scope(&ctx, ui.Options{width = ui.fill(), height = ui.fill()}) {
			rerr := luau.render(&rt, &ctx, mod_id, .Return)
			testing.expect_value(t, rerr.kind, luau.Error_Kind.None)
		}
		ui.end_frame(&ctx)
		if logged != "pending" { break }
		time.sleep(2 * time.Millisecond)
	}
	testing.expect_value(t, logged, "1:1:1:SQLite FTS5 Coroutines")
}
