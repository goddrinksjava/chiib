package luau

import "core:testing"
import app "chiib:app"
import ui "chiib:ui"

@(test)
test_app_install_primary_script_logs_and_reload :: proc(t: ^testing.T) {
	State :: struct { logs: int }
	st: State
	a: app.Context
	app.init(&a)
	defer app.shutdown(&a)
	app.set_state(&a, &st)

	src := `
return {
	init = function() return { n = 0 } end,
	frame = function(state)
		chiib.log("hello")
		ui.label("n=" .. tostring(state.n), { key = "lbl" })
	end,
}
`
	rt := install(&a, {
		scripts = {{name = "test.luau", source = src}},
		entry = "test.luau",
		on_log = proc(a: ^app.Context, mod, msg: string) {
			app.state(a, State).logs += 1
		},
	})
	testing.expect(t, rt != nil)
	testing.expect_value(t, runtime(&a), rt)
	_, has_primary := primary_module(&a)
	testing.expect(t, has_primary)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	render_frame := proc(a: ^app.Context, ctx: ^ui.Context, now: i64) -> Error {
		ui.begin_frame(ctx, {400, 300}, 1, now)
		ui.column(ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
		err := render_primary(a, ctx)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return err
	}

	testing.expect_value(t, render_frame(&a, &ctx, 0).kind, Error_Kind.None)
	testing.expect_value(t, st.logs, 1)

	new_src := `
return {
	init = function() return { n = 0 } end,
	frame = function(state)
		chiib.log("bye")
		ui.label("n=" .. tostring(state.n), { key = "lbl" })
	end,
}
`
	rerr := reload_entry_source(&a, new_src)
	testing.expect_value(t, rerr.kind, Error_Kind.None)
	testing.expect_value(t, render_frame(&a, &ctx, 16).kind, Error_Kind.None)
	testing.expect_value(t, st.logs, 2)
}
