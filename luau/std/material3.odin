package luau_std

import bind "chiib:bindings"
import bind_m3 "chiib:bindings/material3"
import luau "chiib:luau"

@(private = "package")
install_material3 :: proc(rt: ^luau.Runtime, _: rawptr) {
	mod := bind.register_module(&rt.builtin_bindings, "material3")
	bind_m3.register(mod)
	luau.mount_binding_module(rt, mod)
}

// material3 returns a Module_Installer that mounts the `material3` global table.
material3 :: proc() -> luau.Module_Installer {
	return luau.Module_Installer{install = install_material3}
}
