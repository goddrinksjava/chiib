package luau_std

import bind "chiib:bindings"
import bind_wdg "chiib:bindings/widgets"
import luau "chiib:luau"
import ui "chiib:ui"
import wdg "chiib:widgets"

@(private = "file")
wdg_scope_mark :: proc(ctx: ^ui.Context, _: rawptr) -> luau.Frame_Guard_Mark {
	m := wdg.style_scope_mark(ctx)
	return luau.Frame_Guard_Mark{uintptr(m.prop), uintptr(m.theme), uintptr(m.editor), 0}
}

@(private = "file")
wdg_scope_unwind :: proc(ctx: ^ui.Context, mark: luau.Frame_Guard_Mark, _: rawptr) {
	wdg.style_scope_unwind(ctx, wdg.Style_Scope_Mark{
		prop   = rawptr(mark[0]),
		theme  = rawptr(mark[1]),
		editor = rawptr(mark[2]),
	})
}

@(private = "package")
install_widgets :: proc(rt: ^luau.Runtime, _: rawptr) {
	mod := bind.register_module(&rt.builtin_bindings, "wdg")
	bind_wdg.register(mod)
	luau.mount_binding_module(rt, mod)
	luau.add_frame_guard(rt, {
		mark   = wdg_scope_mark,
		unwind = wdg_scope_unwind,
	})
}

// widgets returns a Module_Installer that mounts the `wdg` global table and
// unwinds leaked widget style scopes on Luau frame errors.
widgets :: proc() -> luau.Module_Installer {
	return luau.Module_Installer{install = install_widgets}
}
