package luau_std

import "core:strings"
import "core:testing"
import luau "chiib:luau"
import ui "chiib:ui"

@(test)
test_luau_namespaces_mount_call_render_reload_and_gating :: proc(t: ^testing.T) {
	rt: luau.Runtime
	testing.expect(t, luau.init(&rt, {modules = {namespaces()}}))
	defer luau.destroy(&rt)

	logged: string
	rt.on_log = proc(mod, msg: string, user: rawptr) {
		out := (^string)(user)
		delete(out^)
		out^ = strings.clone(msg)
	}
	rt.log_user = &logged
	defer delete(logged)

	root_src := `
return {
	init = function()
		local ns, err = namespaces.mount({
			name = "child_a",
			entry = "main.luau",
			scripts = {
				["main.luau"] = [[
					local math_mod = require("helper")
					return {
						init = function() return { count = 1 } end,
						frame = function(st)
							st.count = st.count + 1
							-- Child must NOT have access to namespaces global.
							chiib.log("child:" .. tostring(namespaces == nil) .. ":" .. tostring(math_mod.add(st.count, 10)))
						end,
					}
				]],
				["helper.luau"] = [[
					return {
						add = function(a, b) return a + b end,
					}
				]],
			},
			sandbox = {
				modules = { "ui", "require" },
				require = { same_namespace = true },
			},
		})
		assert(ns ~= nil, "mount failed: " .. tostring(err))
		local sum, cerr = namespaces.call(ns, "helper.luau", "add", { 3, 4 })
		assert(cerr == nil and sum == 7, "call failed: " .. tostring(cerr) .. " sum=" .. tostring(sum))
		return { ns = ns, step = 0 }
	end,
	frame = function(st)
		st.step = st.step + 1
		if st.step == 1 then
			local ok, rerr = namespaces.render(st.ns)
			assert(ok, "render failed: " .. tostring(rerr))
		elseif st.step == 2 then
			local ok, rel_err = namespaces.reload(st.ns, {
				["main.luau"] = [[
					return {
						init = function() return { count = 0 } end,
						frame = function(st)
							chiib.log("reloaded:" .. tostring(st.count))
						end,
					}
				]],
			}, false)
			assert(ok, "reload failed: " .. tostring(rel_err))
			local rok, rerr = namespaces.render(st.ns)
			assert(rok, "render2 failed: " .. tostring(rerr))
			assert(namespaces.unmount(st.ns), "unmount failed")
		end
	end,
}
`
	root_id, lerr := luau.load_module(&rt, "root.luau", root_src, {})
	testing.expect_value(t, lerr.kind, luau.Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	ui.begin_frame(&ctx, {300, 200}, 1, 16)
	if ui.column_scope(&ctx, {}) {
		testing.expect_value(t, luau.render(&rt, &ctx, root_id, .Return).kind, luau.Error_Kind.None)
	}
	ui.end_frame(&ctx)
	testing.expect_value(t, logged, "child:true:12")

	ui.begin_frame(&ctx, {300, 200}, 1, 32)
	if ui.column_scope(&ctx, {}) {
		testing.expect_value(t, luau.render(&rt, &ctx, root_id, .Return).kind, luau.Error_Kind.None)
	}
	ui.end_frame(&ctx)
	// Preserved count = 2 across atomic reload!
	testing.expect_value(t, logged, "reloaded:2")
}
