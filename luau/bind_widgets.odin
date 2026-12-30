package luau

import "core:c"
import bind "chiib:bindings"
import bind_wdg "chiib:bindings/widgets"

@(private)
register_widget_bindings :: proc(rt: ^Runtime) {
	L := rt.L
	mod := bind.register_module(&rt.builtin_bindings, "wdg")
	bind_wdg.register(mod)
	createtable(L, 0, c.int(len(mod.procs) + len(mod.scopes)))
	mount_binding_module_into_table(L, mod)
	setglobal(L, "wdg")
}
