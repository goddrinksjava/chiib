package luau_std

import "core:strings"
import "core:testing"
import i18n_pkg "chiib:i18n"
import luau "chiib:luau"
import ui "chiib:ui"

@(test)
test_luau_i18n_fluent_spans_and_format :: proc(t: ^testing.T) {
	b: i18n_pkg.Bundle
	i18n_pkg.bundle_init(&b, "en")
	defer i18n_pkg.bundle_destroy(&b)
	_ = i18n_pkg.bundle_add_ftl(&b, "en", `
welcome = Hello, <bold>{ $name }</bold>!
items = { $n ->
    [one] { $n } item
   *[other] { $n } items
}
`)
	i18n_pkg.bundle_set_locale(&b, "en-US")

	rt: luau.Runtime
	testing.expect(t, luau.init(&rt, {modules = {i18n(&b)}}))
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
	init = function() return {} end,
	frame = function(_st)
		local spans = i18n.t_spans("welcome", { name = "Odin" })
		local plural = i18n.t("items", { n = 1500 })
		chiib.log(spans[2].tag .. ":" .. spans[2].text .. "|" .. plural .. "|" .. i18n.format_int(4200))
	end,
}
`
	mod_id, lerr := luau.load_module(&rt, "i18n_test.luau", src, {})
	testing.expect_value(t, lerr.kind, luau.Error_Kind.None)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	if ui.column_scope(&ctx, ui.Options{width = ui.fill(), height = ui.fill()}) {
		rerr := luau.render(&rt, &ctx, mod_id, .Return)
		testing.expect_value(t, rerr.kind, luau.Error_Kind.None)
	}
	ui.end_frame(&ctx)
	testing.expect_value(t, logged, "bold:Odin|1,500 items|4,200")
}
