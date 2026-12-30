package luau_std

import http "chiib:http"
import luau "chiib:luau"

@(private = "file")
install_all :: proc(rt: ^luau.Runtime, user: rawptr) {
	install_widgets(rt, nil)
	install_material3(rt, nil)
	install_mobile(rt, nil)
	install_http(rt, user)
	install_ws(rt, user)
}

// all returns a Module_Installer that mounts `wdg`, `material3`, `platform`,
// `http`, and `ws` (using `http_client`, which may be nil if networking is unused).
all :: proc(http_client: ^http.Client = nil) -> luau.Module_Installer {
	return luau.Module_Installer{
		install = install_all,
		user    = http_client,
	}
}
