package luau

import "core:testing"
import app "chiib:app"
import bind "chiib:bindings"
import plug "chiib:plugin"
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
		ui.label("n=" .. tostring(state.n), { key = ui.key("lbl") })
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
		ui.label("n=" .. tostring(state.n), { key = ui.key("lbl") })
	end,
}
`
	rerr := reload_entry_source(&a, new_src)
	testing.expect_value(t, rerr.kind, Error_Kind.None)
	testing.expect_value(t, render_frame(&a, &ctx, 16).kind, Error_Kind.None)
	testing.expect_value(t, st.logs, 2)
}

@(private = "file")
install_reg_add_handler :: proc(call: ^bind.Call, _: []plug.Value, _: rawptr) -> ([]plug.Value, bind.Error) {
	a, _ := call.io.arg_i64(call.io.user, 0)
	b, _ := call.io.arg_i64(call.io.user, 1)
	call.io.push_i64(call.io.user, a + b)
	call.io.ret_count += 1
	return nil, {}
}

@(test)
test_app_bindings_registry_auto_mounted_in_luau :: proc(t: ^testing.T) {
	a: app.Context
	app.init(&a)
	defer app.shutdown(&a)

	reg := bind.install(&a)
	testing.expect(t, reg != nil)
	mod := bind.register_module(reg, "maps", "Maps")
	bind.add_fast_proc(mod, bind.Proc_Spec{name = "add", doc = "Adds."}, install_reg_add_handler)

	rt := install(&a, {})
	testing.expect(t, rt != nil)
	testing.expect_value(t, runtime(&a), rt)

	src := `
return {
	frame = function(_state)
		assert(maps.add(2, 3) == 5)
	end,
}
`
	mod_id, err := load_module(rt, "use_maps.luau", src)
	testing.expect_value(t, err.kind, Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "host"), width = ui.fill(), height = ui.fill()})
	rerr := render(rt, &ctx, mod_id)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expect_value(t, rerr.kind, Error_Kind.None)
}
