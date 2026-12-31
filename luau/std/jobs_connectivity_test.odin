package luau_std

import "core:mem"
import "core:strings"
import "core:testing"
import cap "chiib:capabilities"
import db_pkg "chiib:db"
import luau "chiib:luau"
import plug "chiib:plugin"
import ui "chiib:ui"

@(test)
test_luau_net_lazy_watch_and_events :: proc(t: ^testing.T) {
	Watcher :: struct {
		starts: int,
		stops:  int,
	}
	w: Watcher

	h: cap.Host
	cap.host_init(&h, cap.Host_Config{
		hooks = cap.Host_Hooks{
			user = &w,
			connectivity_query = proc(u: rawptr) -> cap.Connectivity_State {
				_ = u
				return {network = .Wifi, metered = false, validated = true}
			},
			connectivity_watch_start = proc(u: rawptr, host: ^cap.Host) {
				_ = host
				(cast(^Watcher)u).starts += 1
			},
			connectivity_watch_stop = proc(u: rawptr, host: ^cap.Host) {
				_ = host
				(cast(^Watcher)u).stops += 1
			},
		},
	})
	defer cap.host_destroy(&h)

	rt: luau.Runtime
	testing.expect(t, luau.init(&rt, {modules = {net(&h)}}))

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
	init = function()
		local s = net.status()
		return { initial = s.network .. ":" .. tostring(s.online), last = "none", sub = 0 }
	end,
	frame = function(st)
		if st.sub == 0 then
			st.sub = net.subscribe(function(ev)
				st.last = ev.network .. ":" .. tostring(ev.metered) .. ":" .. tostring(ev.online)
			end)
		end
		chiib.log(st.initial .. "|" .. st.last)
	end,
}
`
	mod_id, lerr := luau.load_module(&rt, "net_test.luau", src, {})
	testing.expect_value(t, lerr.kind, luau.Error_Kind.None)
	// Still 0 starts before subscribe runs.
	testing.expect_value(t, w.starts, 0)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	ui.begin_frame(&ctx, {200, 200}, 1, 16)
	if ui.column_scope(&ctx, {}) {
		testing.expect_value(t, luau.render(&rt, &ctx, mod_id, .Return).kind, luau.Error_Kind.None)
	}
	ui.end_frame(&ctx)
	testing.expect_value(t, w.starts, 1)
	testing.expect_value(t, logged, "wifi:true|none")

	cap.connectivity_inject(&h, {network = .Cellular, metered = true, validated = true})
	ui.begin_frame(&ctx, {200, 200}, 1, 32)
	if ui.column_scope(&ctx, {}) {
		testing.expect_value(t, luau.render(&rt, &ctx, mod_id, .Return).kind, luau.Error_Kind.None)
	}
	ui.end_frame(&ctx)
	testing.expect_value(t, logged, "wifi:true|cellular:true:true")

	// Destroying runtime unsubscribes and stops the OS watcher automatically.
	luau.destroy(&rt)
	testing.expect_value(t, w.stops, 1)
}

@(test)
test_luau_jobs_schedule_and_headless_bg_coroutine :: proc(t: ^testing.T) {
	// 1. Desktop host returns (false, "unsupported_platform") in Luau.
	desktop_host: cap.Host
	cap.host_init(&desktop_host)
	defer cap.host_destroy(&desktop_host)

	Mock_Mobile :: struct {
		scheduled_id: string,
		cancelled:    bool,
	}
	mm: Mock_Mobile
	mobile_host: cap.Host
	cap.host_init(&mobile_host, cap.Host_Config{
		hooks = cap.Host_Hooks{
			user = &mm,
			job_schedule = proc(u: rawptr, spec: cap.Job_Spec) -> plug.Error {
				m := cast(^Mock_Mobile)u
				m.scheduled_id = spec.id
				return {}
			},
			job_cancel = proc(u: rawptr, id: string) -> plug.Error {
				m := cast(^Mock_Mobile)u
				if m.scheduled_id == id { m.cancelled = true }
				return {}
			},
			job_is_scheduled = proc(u: rawptr, id: string) -> (bool, plug.Error) {
				m := cast(^Mock_Mobile)u
				return m.scheduled_id == id && !m.cancelled, {}
			},
		},
	})
	defer cap.host_destroy(&mobile_host)

	// Verify desktop unsupported error from Luau.
	{
		rt: luau.Runtime
		testing.expect(t, luau.init(&rt, {modules = {jobs(&desktop_host)}}))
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
	init = function()
		local ok, err = jobs.schedule({ id = "sync_feed", network = "connected" })
		chiib.log(tostring(ok) .. ":" .. tostring(err))
		return {}
	end,
	frame = function(_) end,
}
`
		_, lerr := luau.load_module(&rt, "jobs_desktop.luau", src, {})
		testing.expect_value(t, lerr.kind, luau.Error_Kind.None)
		testing.expect_value(t, logged, "false:unsupported_platform")
	}

	// Verify mock mobile schedule / is_scheduled / cancel from Luau.
	{
		rt: luau.Runtime
		testing.expect(t, luau.init(&rt, {modules = {jobs(&mobile_host)}}))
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
	init = function()
		local ok1 = jobs.schedule({ id = "sync_feed", network = "connected", periodic_ms = 900000 })
		local s1 = jobs.is_scheduled("sync_feed")
		local ok2 = jobs.cancel("sync_feed")
		local s2 = jobs.is_scheduled("sync_feed")
		chiib.log(tostring(ok1) .. ":" .. tostring(s1) .. ":" .. tostring(ok2) .. ":" .. tostring(s2))
		return {}
	end,
	frame = function(_) end,
}
`
		_, lerr := luau.load_module(&rt, "jobs_mobile.luau", src, {})
		testing.expect_value(t, lerr.kind, luau.Error_Kind.None)
		testing.expect_value(t, logged, "true:true:true:false")
	}

	// 2. Headless Luau background job runner executing an async `db` coroutine
	// with zero ui.Context, plus hybrid Odin proxy dispatching!
	w: db_pkg.Worker
	migs := []db_pkg.Migration{
		{version = 1, name = "init", up_sql = "CREATE TABLE sync_log (id TEXT, payload TEXT);"},
	}
	testing.expect_value(t, db_pkg.worker_open(&w, {path = ":memory:", migrations = migs}), db_pkg.Error.None)
	defer db_pkg.worker_close(&w)

	bg_cfg := Bg_Job_Config{
		load_script = proc(user: rawptr, al: mem.Allocator) -> (string, bool) {
			_ = user
			return strings.clone(`
return {
	on_job = function(job)
		if job.id == "retry_job" then
			return "retry"
		end
		local ch, err = db.exec("INSERT INTO sync_log (id, payload) VALUES (?, ?);", { job.id, job.payload })
		if err ~= nil or ch ~= 1 then
			return "failure"
		end
		return "success"
	end,
}
`, al), true
		},
		modules    = {db(&w)},
		timeout_ms = 5000,
	}

	// Hybrid Odin handler: handles "native_ping" in Odin, proxies rest to Luau.
	cap.job_set_handler(proc(ctx: cap.Job_Context, user: rawptr) -> cap.Job_Outcome {
		if ctx.id == "native_ping" { return .Success }
		return run_bg_job(cast(^Bg_Job_Config)user, ctx)
	}, &bg_cfg)
	defer cap.job_set_handler(nil, nil)

	testing.expect_value(t, cap.job_dispatch("native_ping", ""), cap.Job_Outcome.Success)
	testing.expect_value(t, cap.job_dispatch("sync_feed", `{"cursor":42}`), cap.Job_Outcome.Success)
	testing.expect_value(t, cap.job_dispatch("retry_job", ""), cap.Job_Outcome.Retry)

	// Verify the headless Luau coroutine actually committed to SQLite.
	res, qerr := db_pkg.query(&w.db, "SELECT id, payload FROM sync_log;")
	testing.expect_value(t, qerr, db_pkg.Error.None)
	defer db_pkg.result_destroy(&res)
	testing.expect_value(t, res.row_count, 1)
	id_col, _ := res.cols[0].data.(db_pkg.Column_Text)
	pay_col, _ := res.cols[1].data.(db_pkg.Column_Text)
	testing.expect_value(t, id_col.values[0], "sync_feed")
	testing.expect_value(t, pay_col.values[0], `{"cursor":42}`)
}
