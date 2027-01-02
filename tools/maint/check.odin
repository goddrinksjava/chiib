package maint

import "core:fmt"
import "core:mem"
import "core:odin/ast"
import "core:odin/parser"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import bind "chiib:bindings"
import bind_gen "chiib:bindings/gen"
import bind_m3 "chiib:bindings/material3"
import bind_wdg "chiib:bindings/widgets"

@(private = "file")
Cmd_Task :: struct {
	argv: []string,
}

@(private = "file")
run_cmd_task :: proc(user: rawptr) -> (bool, string) {
	t := cast(^Cmd_Task)user
	return exec_cmd(t.argv)
}

@(private = "file")
Test_Pkg_Task :: struct {
	pkg:    string,
	tmpdir: string,
}

@(private = "file")
run_test_pkg_task :: proc(user: rawptr) -> (bool, string) {
	t := cast(^Test_Pkg_Task)user
	safe, _ := strings.replace_all(t.pkg, "/", "_", context.temp_allocator)
	out_bin := fmt.tprintf("%s/test-%s.bin", t.tmpdir, safe)
	ok, out := exec_cmd({"odin", "test", t.pkg, "-collection:chiib=.", "-o:none", "-define:ODIN_TEST_THREADS=2", fmt.tprintf("-out:%s", out_bin)})
	if !ok {
		if strings.contains(out, "no procedures with @(test)") {
			delete(out)
			return true, ""
		}
		return false, out
	}
	if strings.contains(out, "[WARN ]") {
		warn_b := strings.builder_make(context.allocator)
		has_other := false
		has_png := false
		has_160 := false
		for line in strings.split_lines(out, context.temp_allocator) {
			if !strings.contains(line, "[WARN ]") { continue }
			strings.write_string(&warn_b, line)
			strings.write_byte(&warn_b, '\n')
			if strings.contains(line, "images.test_decode_png_fixture") {
				has_png = true
				if strings.contains(line, "160B/") { has_160 = true }
			} else {
				has_other = true
			}
		}
		delete(out)
		if has_png && has_160 && !has_other {
			strings.write_string(&warn_b, "[allow] images.test_decode_png_fixture known core:image/png 160B leak")
			return true, strings.to_string(warn_b)
		}
		fmt.sbprintf(&warn_b, "unexpected leak warning in package %s", t.pkg)
		return false, strings.to_string(warn_b)
	}
	delete(out)
	return true, ""
}

@(private = "file")
Fuzz_Task :: struct {
	tmpdir: string,
}

@(private = "file")
run_fuzz_task :: proc(user: rawptr) -> (bool, string) {
	t := cast(^Fuzz_Task)user
	bin := fmt.tprintf("%s/chiib-fuzz", t.tmpdir)
	ok, out := exec_cmd({"odin", "build", "examples/fuzz", "-collection:chiib=.", "-o:none", fmt.tprintf("-out:%s", bin)})
	if !ok { return false, out }
	delete(out)
	st, stdout_b, stderr_b, perr := os.process_exec(os.Process_Desc{
		command = {bin, "-seed", "1", "-count", "500"},
	}, context.temp_allocator)
	if perr != nil || st.exit_code != 0 {
		msg := len(stderr_b) > 0 ? string(stderr_b) : string(stdout_b)
		return false, strings.clone(msg)
	}
	return true, strings.clone(string(stdout_b))
}

@(private = "file")
Shaders_Task :: struct {
	tmpdir: string,
}

@(private = "file")
compare_spv_dir :: proc(src_dir, gen_dir: string) -> (bool, string) {
	f, err := os.open(src_dir)
	if err != nil { return true, "" }
	defer os.close(f)
	entries, rerr := os.read_dir(f, -1, context.temp_allocator)
	if rerr != nil { return true, "" }
	for e in entries {
		if !strings.has_suffix(e.name, ".spv") { continue }
		a, aerr := os.read_entire_file_from_path(fmt.tprintf("%s/%s", src_dir, e.name), context.temp_allocator)
		b, berr := os.read_entire_file_from_path(fmt.tprintf("%s/%s", gen_dir, e.name), context.temp_allocator)
		if aerr != nil || berr != nil || string(a) != string(b) {
			return false, fmt.aprintf("shader drift: %s/%s", src_dir, e.name)
		}
	}
	return true, ""
}

@(private = "file")
run_shaders_task :: proc(user: rawptr) -> (bool, string) {
	t := cast(^Shaders_Task)user
	shdir := fmt.tprintf("%s/shaders", t.tmpdir)
	_ = os.make_directory_all(shdir)
	ok, out := exec_cmd({"sh", "scripts/compile-vulkan-shaders.sh", shdir})
	if !ok { return false, out }
	delete(out)
	if ok1, m1 := compare_spv_dir("backends/vulkan/shaders", shdir); !ok1 { return false, m1 }
	if ok2, m2 := compare_spv_dir("examples/cad_viewport/shaders", fmt.tprintf("%s/cad_viewport", shdir)); !ok2 { return false, m2 }
	if ok3, m3 := compare_spv_dir("examples/effects/shaders", fmt.tprintf("%s/effects", shdir)); !ok3 { return false, m3 }
	return true, ""
}

@(private = "file")
Abi_Task :: struct {
	root:   string,
	tmpdir: string,
}

@(private = "file")
run_abi_task :: proc(user: rawptr) -> (bool, string) {
	t := cast(^Abi_Task)user
	cmd := fmt.tprintf(`
if command -v cc >/dev/null 2>&1 && command -v pkg-config >/dev/null 2>&1; then
  abi_cflags=""
  pkg-config --exists freetype2 2>/dev/null && abi_cflags="$abi_cflags $(pkg-config --cflags freetype2 2>/dev/null)"
  pkg-config --exists harfbuzz 2>/dev/null && abi_cflags="$abi_cflags $(pkg-config --cflags harfbuzz 2>/dev/null)"
  pkg-config --exists libpipewire-0.3 2>/dev/null && abi_cflags="$abi_cflags $(pkg-config --cflags libpipewire-0.3 2>/dev/null)"
  [ -d /usr/include/ffmpeg ] && abi_cflags="$abi_cflags -I/usr/include/ffmpeg"
  cc -std=c11 -D_GNU_SOURCE $abi_cflags scripts/verify-abi.c -o "%s/verify-abi" && "%s/verify-abi"
  if [ -f "%s/.android-deps/include/freetype2/ft2build.h" ]; then
    cc -std=c11 -D_GNU_SOURCE -I"%s/.android-deps/include/freetype2" scripts/verify-abi.c -o "%s/verify-abi-ft213" && "%s/verify-abi-ft213"
  fi
else
  echo "skip: cc or pkg-config not installed"
fi`, t.tmpdir, t.tmpdir, t.root, t.root, t.tmpdir, t.tmpdir)
	return exec_cmd({"sh", "-eu", "-c", cmd})
}

@(private = "file")
scan_doc_links_dir :: proc(dir: string, missing: ^[dynamic]string) {
	f, err := os.open(dir)
	if err != nil { return }
	defer os.close(f)
	entries, rerr := os.read_dir(f, -1, context.temp_allocator)
	if rerr != nil { return }
	for e in entries {
		full := fmt.tprintf("%s/%s", dir, e.name)
		if e.type == .Directory {
			scan_doc_links_dir(full, missing)
			continue
		}
		if !strings.has_suffix(e.name, ".odin") { continue }
		data, derr := os.read_entire_file_from_path(full, context.temp_allocator)
		if derr != nil { continue }
		s := string(data)
		needle := "docs/design/"
		for {
			idx := strings.index(s, needle)
			if idx < 0 { break }
			s = s[idx:]
			end := len(needle)
			for end < len(s) {
				c := s[end]
				ok_c := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
					(c >= '0' && c <= '9') || c == '_' || c == '.' || c == '-'
				if !ok_c { break }
				end += 1
			}
			ref := s[:end]
			if strings.has_suffix(ref, ".md") && !os.exists(ref) {
				append(missing, strings.clone(ref, context.temp_allocator))
			}
			s = s[end:]
		}
	}
}

@(private = "file")
run_doc_links_task :: proc(_: rawptr) -> (bool, string) {
	dirs := []string{
		"ui", "widgets", "render", "text", "buffer", "images", "video", "audio",
		"platform", "shell", "hot", "dev", "backends", "examples", "tools",
	}
	missing := make([dynamic]string, 0, 4, context.temp_allocator)
	for d in dirs {
		if os.exists(d) { scan_doc_links_dir(d, &missing) }
	}
	if len(missing) == 0 { return true, "" }
	b := strings.builder_make(context.allocator)
	for m in missing {
		fmt.sbprintf(&b, "missing design doc: %s\n", m)
	}
	return false, strings.to_string(b)
}

@(private = "file")
splice_generated_block :: proc(src, mod_name, replacement: string, allocator := context.allocator) -> (string, bool) {
	begin_tag := fmt.tprintf("-- BEGIN GENERATED: %s\n", mod_name)
	end_tag := fmt.tprintf("\n-- END GENERATED: %s", mod_name)
	bi := strings.index(src, begin_tag)
	if bi < 0 { return "", false }
	after_begin := bi + len(begin_tag)
	ei := strings.index(src[after_begin:], end_tag)
	if ei < 0 { return "", false }
	sb := strings.builder_make(allocator)
	strings.write_string(&sb, src[:after_begin])
	strings.write_string(&sb, replacement)
	strings.write_string(&sb, src[after_begin + ei:])
	return strings.to_string(sb), true
}

@(private = "file")
build_synced_luau_defs :: proc(defs_path: string, allocator := context.allocator) -> (string, bool, string) {
	data, rerr := os.read_entire_file_from_path(defs_path, context.temp_allocator)
	if rerr != nil { return "", false, fmt.aprintf("could not read %s", defs_path) }

	reg: bind.Registry
	bind.registry_init(&reg, context.allocator)
	defer bind.registry_destroy(&reg)
	wmod := bind.register_module(&reg, "wdg", "Standard desktop & cross-platform widgets.")
	bind_wdg.register(wmod)
	mmod := bind.register_module(&reg, "material3", "Material 3 design system widgets and scopes.")
	bind_m3.register(mmod)

	ir := bind.registry_to_api_ir(&reg, context.temp_allocator)
	cur := string(data)
	for &mod in ir.modules {
		block_sb := strings.builder_make(context.temp_allocator)
		bind.emit_module_luau_block(&block_sb, &mod)
		next, ok := splice_generated_block(cur, mod.name, strings.to_string(block_sb), context.temp_allocator)
		if !ok {
			return "", false, fmt.aprintf("%s missing -- BEGIN/END GENERATED: %s markers", defs_path, mod.name)
		}
		cur = next
	}
	return strings.clone(cur, allocator), true, ""
}

// verify_luau_defs_sync checks that the generated `wdg` and `material3` blocks
// in `luau/chiib.d.luau` (and `editors/vscode/chiib.d.luau` when present)
// match the canonical API IR emitted from the live registry.
verify_luau_defs_sync :: proc(defs_path: string) -> (bool, string) {
	expected, ok, err := build_synced_luau_defs(defs_path, context.temp_allocator)
	if !ok { return false, err }
	cur, rerr := os.read_entire_file_from_path(defs_path, context.temp_allocator)
	if rerr != nil { return false, fmt.aprintf("could not read %s", defs_path) }
	if string(cur) != expected {
		return false, fmt.aprintf("%s drift detected (run: odin run tools/maint -collection:chiib=. -- sync-bindings)", defs_path)
	}
	if os.exists("editors/vscode/chiib.d.luau") {
		vsc, verr := os.read_entire_file_from_path("editors/vscode/chiib.d.luau", context.temp_allocator)
		if verr != nil || string(vsc) != expected {
			return false, strings.clone("editors/vscode/chiib.d.luau drift detected (run: odin run tools/maint -collection:chiib=. -- sync-bindings)")
		}
	}
	return true, ""
}

@(private = "file")
build_canonical_api_json :: proc(allocator := context.allocator) -> (string, bool) {
	reg: bind.Registry
	bind.registry_init(&reg, context.allocator)
	defer bind.registry_destroy(&reg)

	wmod := bind.register_module(&reg, "wdg", "Standard desktop & cross-platform widgets.")
	bind_wdg.register(wmod)
	mmod := bind.register_module(&reg, "material3", "Material 3 design system widgets and scopes.")
	bind_m3.register(mmod)

	return bind.emit_registry_json(&reg, allocator)
}

verify_api_json_sync :: proc(json_path: string) -> (bool, string) {
	gen, ok := build_canonical_api_json(context.temp_allocator)
	if !ok { return false, strings.clone("failed to generate canonical api.json") }
	cur, rerr := os.read_entire_file_from_path(json_path, context.temp_allocator)
	if rerr != nil {
		return false, fmt.aprintf("missing %s (run: odin run tools/maint -collection:chiib=. -- sync-bindings)", json_path)
	}
	if string(cur) != gen {
		return false, fmt.aprintf("%s drift detected (run: odin run tools/maint -collection:chiib=. -- sync-bindings)", json_path)
	}
	return true, ""
}

@(private = "file")
M3_GENERATED_NAMES := [?]string{
	"current_scheme",
	"window_size_class",
	"shapes_scope",
	"motion_scope",
	"list_tile_scope",
	"toggle",
	"checkbox",
	"checkbox_tristate",
	"radio",
	"slider",
	"range_slider",
	"badge_dot",
	"badge_count",
	"tooltip",
	"date_picker",
	"time_picker",
	"adaptive_scaffold_scope",
	"current_scaffold_kind",
	"adaptive_nav_scope",
	"adaptive_content_scope",
	"adaptive_nav_item_scope",
	"list_detail_scope",
	"list_detail_two_pane",
	"list_detail_list",
	"list_detail_detail",
}

@(private = "file")
generate_m3_bindings_source :: proc() -> (string, bool, string) {
	return bind_gen.generate_source("widgets/material3", {
		module_name           = "material3",
		func_name             = "register_generated",
		no_standalone         = true,
		target_pkg            = "bindings_material3",
		source_import         = "chiib:widgets/material3",
		source_alias          = "m3",
		extra_imports         = {`ui "chiib:ui"`},
		include_names         = M3_GENERATED_NAMES[:],
		preserve_scope_suffix = true,
	})
}

verify_m3_gen_sync :: proc(gen_path: string) -> (bool, string) {
	gen, ok, err := generate_m3_bindings_source()
	if !ok { return false, fmt.aprintf("failed to generate %s: %s", gen_path, err) }
	defer delete(gen)
	cur, rerr := os.read_entire_file_from_path(gen_path, context.temp_allocator)
	if rerr != nil {
		return false, fmt.aprintf("missing %s (run: odin run tools/maint -collection:chiib=. -- sync-bindings)", gen_path)
	}
	if string(cur) != gen {
		return false, fmt.aprintf("%s drift detected (run: odin run tools/maint -collection:chiib=. -- sync-bindings)", gen_path)
	}
	return true, ""
}

WDG_GENERATED_NAMES := [?]string{
	"palette",
	"titlebar",
	"diagnostics_panel",
	"kbd_chord",
	"chart_legend",
	"checkbox_tri",
}

@(private = "file")
generate_wdg_bindings_source :: proc() -> (string, bool, string) {
	return bind_gen.generate_source("widgets", {
		module_name           = "wdg",
		func_name             = "register_generated",
		no_standalone         = true,
		target_pkg            = "bindings_widgets",
		source_import         = "chiib:widgets",
		source_alias          = "wdg",
		extra_imports         = {`ui "chiib:ui"`},
		include_names         = WDG_GENERATED_NAMES[:],
		preserve_scope_suffix = true,
	})
}

verify_wdg_gen_sync :: proc(gen_path: string) -> (bool, string) {
	gen, ok, err := generate_wdg_bindings_source()
	if !ok { return false, fmt.aprintf("failed to generate %s: %s", gen_path, err) }
	defer delete(gen)
	cur, rerr := os.read_entire_file_from_path(gen_path, context.temp_allocator)
	if rerr != nil {
		return false, fmt.aprintf("missing %s (run: odin run tools/maint -collection:chiib=. -- sync-bindings)", gen_path)
	}
	if string(cur) != gen {
		return false, fmt.aprintf("%s drift detected (run: odin run tools/maint -collection:chiib=. -- sync-bindings)", gen_path)
	}
	return true, ""
}

// verify_widgets_binding_coverage parses `widgets/` AST and fails if any
// exported widget procedure (first param `^ui.Context`, not `@(private)` and
// not `// bind: skip`) is missing from the registered `wdg` binding module.
verify_widgets_binding_coverage :: proc() -> (bool, string) {
	reg: bind.Registry
	bind.registry_init(&reg, context.allocator)
	defer bind.registry_destroy(&reg)
	m := bind.register_module(&reg, "wdg")
	bind_wdg.register(m)

	bound: map[string]bool
	defer delete(bound)
	for f in m.procs { bound[f.name] = true }

	caller_alloc := context.allocator
	arena: mem.Dynamic_Arena
	mem.dynamic_arena_init(&arena)
	defer mem.dynamic_arena_destroy(&arena)
	context.allocator = mem.dynamic_arena_allocator(&arena)
	pkg, pok := parser.parse_package_from_path("widgets")
	context.allocator = caller_alloc
	if !pok || pkg == nil {
		return false, strings.clone("failed to parse widgets/ package for coverage check")
	}

	is_helper_name :: proc(name: string) -> bool {
		// Style resolvers, manual begin/end pairs (when scope/wrapper exists),
		// low-level pop/push/mark/unwind helpers, and non-widget queries.
		skip_suffixes := [?]string{
			"_style_themed", "_style_default", "_end", "_end_with_title",
			"_scope_end", "_close", "_open", "_mark", "_unwind",
			"_row_begin", "_cell_begin", "_cell_end", "_second",
			"_header", "_footer", "_title", "_ideal_height",
			"_begin", "_signal", "_push", "_pop", "_host_key",
		}
		for suf in skip_suffixes {
			if strings.has_suffix(name, suf) { return true }
		}
		skip_prefixes := [?]string{
			"push_", "pop_", "style_scope_", "popup_host", "popup_shadow",
			"overlay_surface", "apply_overlay_", "current_style",
			"editor_sync_", "editor_apply_", "editor_set_", "editor_clear_",
			"editor_select_", "editor_can_", "editor_draw", "editor_geo",
			"editor_height_", "editor_reveal", "editor_style_", "editor_vertical_",
			"graph_view_", "graph_world_", "graph_screen_", "graph_node_rect",
			"graph_port_", "graph_camera_", "text_field_default",
			"number_input_f32", "number_input_fixed", "number_input_int",
			"piece_", "row_doc_", "row_target", "doc_byte_", "byte_at_",
			"caret_pos_", "expand_tabs", "field_text_", "key_press_",
			"key_shift_", "line_rows", "measure_prefix", "offset_at",
			"password_mask", "process_text_", "shape_piece",
			"icon_button_glyph", "vector_icon_button",
		}
		for pre in skip_prefixes {
			if strings.has_prefix(name, pre) { return true }
		}
		return false
	}

	has_skip_directive :: proc(docs: ^ast.Comment_Group) -> bool {
		if docs == nil { return false }
		for c in docs.list {
			lower := strings.to_lower(c.text, context.temp_allocator)
			if strings.contains(lower, "bind: skip") || strings.contains(lower, "bind:skip") {
				return true
			}
		}
		return false
	}

	is_private_decl :: proc(vd: ^ast.Value_Decl) -> bool {
		for attr in vd.attributes {
			if attr == nil { continue }
			for elem in attr.elems {
				if elem == nil { continue }
				#partial switch e in elem.derived_expr {
				case ^ast.Ident:
					if e.name == "private" || e.name == "test" || e.name == "init" || e.name == "fini" { return true }
				case ^ast.Field_Value:
					if id, ok := e.field.derived_expr.(^ast.Ident); ok {
						if id.name == "private" { return true }
					}
				}
			}
		}
		return false
	}

	matches_bound :: proc(bound: ^map[string]bool, name: string) -> bool {
		if bound[name] { return true }
		if strings.has_suffix(name, "_scope") && bound[name[:len(name) - len("_scope")]] { return true }
		if name == "segmented_control" && bound["segmented"] { return true }
		if name == "toast_push" && bound["toast_push"] { return true }
		return false
	}

	missing: [dynamic]string
	defer delete(missing)
	for path, file in pkg.files {
		if file == nil || strings.has_suffix(path, "_test.odin") { continue }
		for stmt in file.decls {
			vd, is_vd := stmt.derived_stmt.(^ast.Value_Decl)
			if !is_vd || vd == nil || len(vd.names) != 1 || len(vd.values) != 1 { continue }
			if is_private_decl(vd) || has_skip_directive(vd.docs) { continue }
			id, ok := vd.names[0].derived_expr.(^ast.Ident)
			if !ok { continue }
			pl, is_pl := vd.values[0].derived_expr.(^ast.Proc_Lit)
			if !is_pl || pl == nil || pl.type == nil || pl.type.generic || pl.type.params == nil { continue }
			if len(pl.type.params.list) == 0 { continue }
			f0 := pl.type.params.list[0]
			if f0 == nil || f0.type == nil { continue }
			lo, hi := f0.type.pos.offset, f0.type.end.offset
			if lo < 0 || hi <= lo || hi > len(file.src) { continue }
			t0 := strings.trim_space(file.src[lo:hi])
			if t0 != "^ui.Context" { continue }
			if is_helper_name(id.name) { continue }
			if !matches_bound(&bound, id.name) {
				append(&missing, id.name)
			}
		}
	}
	if len(missing) > 0 {
		slice.sort(missing[:])
		return false, fmt.aprintf("unbound widgets in chiib:widgets (add to WDG_GENERATED_NAMES, bindings/widgets/, or mark `// bind: skip`): %s",
			strings.join(missing[:], ", ", context.temp_allocator))
	}
	return true, ""
}

cmd_sync_bindings :: proc(root: string, args: []string) -> int {
	_ = root
	check_only := false
	for a in args {
		if a == "--check" { check_only = true }
	}
	if check_only {
		if ok, msg := verify_m3_gen_sync("bindings/material3/gen.odin"); !ok {
			fmt.eprintln(msg)
			delete(msg)
			return 1
		}
		if ok, msg := verify_wdg_gen_sync("bindings/widgets/gen.odin"); !ok {
			fmt.eprintln(msg)
			delete(msg)
			return 1
		}
		if ok, msg := verify_widgets_binding_coverage(); !ok {
			fmt.eprintln(msg)
			delete(msg)
			return 1
		}
		if ok, msg := verify_api_json_sync("bindings/api.json"); !ok {
			fmt.eprintln(msg)
			delete(msg)
			return 1
		}
		fmt.println("bindings/material3/gen.odin, bindings/widgets/gen.odin, coverage & bindings/api.json: up to date")
		return 0
	}
	m3_src, m3_ok, m3_err := generate_m3_bindings_source()
	if !m3_ok {
		fmt.eprintf("maint sync-bindings: failed to generate bindings/material3/gen.odin: %s\n", m3_err)
		return 1
	}
	defer delete(m3_src)
	if werr := os.write_entire_file("bindings/material3/gen.odin", transmute([]u8)m3_src); werr != nil {
		fmt.eprintln("maint sync-bindings: failed to write bindings/material3/gen.odin")
		return 1
	}
	fmt.printf("wrote bindings/material3/gen.odin (%d bytes)\n", len(m3_src))

	wdg_src, wdg_ok, wdg_err := generate_wdg_bindings_source()
	if !wdg_ok {
		fmt.eprintf("maint sync-bindings: failed to generate bindings/widgets/gen.odin: %s\n", wdg_err)
		return 1
	}
	defer delete(wdg_src)
	if werr := os.write_entire_file("bindings/widgets/gen.odin", transmute([]u8)wdg_src); werr != nil {
		fmt.eprintln("maint sync-bindings: failed to write bindings/widgets/gen.odin")
		return 1
	}
	fmt.printf("wrote bindings/widgets/gen.odin (%d bytes)\n", len(wdg_src))

	gen, ok := build_canonical_api_json(context.temp_allocator)
	if !ok {
		fmt.eprintln("maint sync-bindings: failed to generate api.json")
		return 1
	}
	if werr := os.write_entire_file("bindings/api.json", transmute([]u8)gen); werr != nil {
		fmt.eprintln("maint sync-bindings: failed to write bindings/api.json")
		return 1
	}
	fmt.printf("wrote bindings/api.json (%d bytes)\n", len(gen))

	defs, dok, derr := build_synced_luau_defs("luau/chiib.d.luau", context.temp_allocator)
	if !dok {
		fmt.eprintln(derr)
		return 1
	}
	if werr := os.write_entire_file("luau/chiib.d.luau", transmute([]u8)defs); werr != nil {
		fmt.eprintln("maint sync-bindings: failed to write luau/chiib.d.luau")
		return 1
	}
	fmt.printf("wrote luau/chiib.d.luau (%d bytes)\n", len(defs))
	if os.exists("editors/vscode") {
		_ = os.write_entire_file("editors/vscode/chiib.d.luau", transmute([]u8)defs)
		fmt.printf("wrote editors/vscode/chiib.d.luau (%d bytes)\n", len(defs))
	}
	return 0
}

@(private = "file")
run_luau_defs_task :: proc(_: rawptr) -> (bool, string) {
	if ok, msg := verify_m3_gen_sync("bindings/material3/gen.odin"); !ok {
		return false, msg
	}
	if ok, msg := verify_wdg_gen_sync("bindings/widgets/gen.odin"); !ok {
		return false, msg
	}
	if ok, msg := verify_widgets_binding_coverage(); !ok {
		return false, msg
	}
	if ok, msg := verify_luau_defs_sync("luau/chiib.d.luau"); !ok {
		return false, msg
	}
	return verify_api_json_sync("bindings/api.json")
}

cmd_sync_luau_defs :: proc(root: string, args: []string) -> int {
	_ = root
	check_only := false
	for a in args {
		if a == "--check" { check_only = true }
	}
	ok, msg := verify_luau_defs_sync("luau/chiib.d.luau")
	if !ok {
		fmt.eprint(msg)
		delete(msg)
		return 1
	}
	if !check_only && os.exists("editors/vscode") {
		if data, err := os.read_entire_file_from_path("luau/chiib.d.luau", context.temp_allocator); err == nil {
			_ = os.write_entire_file("editors/vscode/chiib.d.luau", data)
		}
	}
	fmt.println("luau/chiib.d.luau: all registered wdg & material3 bindings declared")
	return 0
}

cmd_check :: proc(root: string, args: []string) -> int {
	_ = args
	jobs_n := default_jobs()
	when ODIN_OS == .Linux {
		if !os.exists("images/vector_shim/lib/linux_amd64/libchiib_vector.a") {
			fmt.eprintln("missing images/vector_shim/lib/linux_amd64/libchiib_vector.a; run: sh scripts/build-vector-shim.sh")
			return 1
		}
		if !os.exists("db/sqlite/lib/linux_amd64/libchiib_sqlite.a") {
			fmt.eprintln("missing db/sqlite/lib/linux_amd64/libchiib_sqlite.a; run: sh scripts/build-sqlite.sh --linux")
			return 1
		}
		if !os.exists("i18n/icu4x_shim/lib/linux_amd64/libchiib_icu4x.a") {
			fmt.eprintln("missing i18n/icu4x_shim/lib/linux_amd64/libchiib_icu4x.a; run: sh scripts/build-icu4x.sh --linux")
			return 1
		}
	}

	tmpdir := fmt.tprintf("/tmp/chiib-maint-check-%d", os.get_pid())
	_ = os.make_directory_all(tmpdir)
	defer _ = os.remove_all(tmpdir)

	fmt.printf("== odin check (test-less) + odin test (JOBS=%d) ==\n", jobs_n)
	phase1 := make([dynamic]Job, 0, 48)
	defer delete(phase1)
	cmd_tasks := make([dynamic]Cmd_Task, 0, 64)
	defer delete(cmd_tasks)
	test_tasks := make([dynamic]Test_Pkg_Task, 0, 48)
	defer delete(test_tasks)

	check_pkgs := []string{"icons", "platform/mobile", "bindings/widgets", "bindings/material3"}
	for pkg in check_pkgs {
		full_argv := make([]string, 5, context.temp_allocator)
		full_argv[0] = "odin"; full_argv[1] = "check"; full_argv[2] = pkg
		full_argv[3] = "-collection:chiib=."; full_argv[4] = "-no-entry-point"
		append(&cmd_tasks, Cmd_Task{argv = full_argv})
	}
	android_check_pkgs := []string{
		"platform/android", "widgets/material3", "http", "images", "images/loader", "images/loader/std", "text",
		"audio/aaudio", "video/android", "backends/vulkan", "shell",
	}
	if ndk, ok := os.lookup_env("ODIN_ANDROID_NDK", context.temp_allocator); !ok || len(ndk) == 0 {
		_ = os.set_env("ODIN_ANDROID_NDK", "/tmp")
	}
	for pkg in android_check_pkgs {
		full_argv := make([]string, 7, context.temp_allocator)
		full_argv[0] = "odin"; full_argv[1] = "check"; full_argv[2] = pkg
		full_argv[3] = "-collection:chiib=."; full_argv[4] = "-target:linux_arm64"
		full_argv[5] = "-subtarget:android"; full_argv[6] = "-no-entry-point"
		append(&cmd_tasks, Cmd_Task{argv = full_argv})
	}
	for _, i in check_pkgs {
		append(&phase1, Job{
			name = fmt.tprintf("check:%s", check_pkgs[i]),
			fn   = run_cmd_task,
			user = &cmd_tasks[i],
		})
	}
	for _, i in android_check_pkgs {
		append(&phase1, Job{
			name = fmt.tprintf("check-android:%s", android_check_pkgs[i]),
			fn   = run_cmd_task,
			user = &cmd_tasks[len(check_pkgs) + i],
		})
	}

	base_tests := []string{
		"app", "logging", "ui", "widgets", "widgets/material3", "hot", "render",
		"text", "buffer", "images", "images/loader", "images/loader/std", "video", "audio", "audio/aaudio", "video/android",
		"platform", "platform/android", "backends/software", "http", "http/inspect",
		"icons/compiler", "plugin", "capabilities", "bindings", "storage", "db", "i18n", "luau", "luau/std",
	}
	for pkg in base_tests {
		append(&test_tasks, Test_Pkg_Task{pkg = pkg, tmpdir = tmpdir})
	}
	when ODIN_OS == .Linux {
		linux_tests := []string{
			"shell", "inspect", "inspect/remote", "dev", "platform/dbus",
			"platform/wayland", "backends/vulkan", "audio/pipewire", "video/ffmpeg",
		}
		for pkg in linux_tests {
			append(&test_tasks, Test_Pkg_Task{pkg = pkg, tmpdir = tmpdir})
		}
	}
	for &t in test_tasks {
		append(&phase1, Job{
			name = fmt.tprintf("test:%s", t.pkg),
			fn   = run_test_pkg_task,
			user = &t,
		})
	}

	ui_insp_argv := []string{
		"odin", "test", "ui", "-collection:chiib=.", "-o:none",
		"-define:CHIIB_INSPECT=true", fmt.tprintf("-out:%s/test-ui-inspect.bin", tmpdir),
	}
	ui_insp_task := Cmd_Task{argv = ui_insp_argv}
	append(&phase1, Job{name = "test:ui-inspect", fn = run_cmd_task, user = &ui_insp_task})

	if !run_jobs(phase1[:], jobs_n) { return 1 }

	fmt.printf("== examples build + fuzz + shaders + ABI + docs + defs (JOBS=%d) ==\n", jobs_n)
	phase2 := make([dynamic]Job, 0, 48)
	defer delete(phase2)
	p2_cmds := make([dynamic]Cmd_Task, 0, 48)
	defer delete(p2_cmds)

	fuzz_t := Fuzz_Task{tmpdir = tmpdir}
	shaders_t := Shaders_Task{tmpdir = tmpdir}
	abi_t := Abi_Task{root = root, tmpdir = tmpdir}
	append(&phase2, Job{name = "fuzz", fn = run_fuzz_task, user = &fuzz_t})
	append(&phase2, Job{name = "shaders", fn = run_shaders_task, user = &shaders_t})
	append(&phase2, Job{name = "abi", fn = run_abi_task, user = &abi_t})
	append(&phase2, Job{name = "doc-links", fn = run_doc_links_task})
	append(&phase2, Job{name = "luau-defs-sync", fn = run_luau_defs_task})

	examples := []string{
		"counter", "imageview", "settings", "editor", "graph", "cad_viewport",
		"dataview", "multiwindow", "workbench", "perf", "layout_bench", "effects",
		"subsurface", "video", "svg_demo", "inline_flow", "telemetry", "input_studio",
	}
	for ex in examples {
		argv := make([]string, 6, context.temp_allocator)
		argv[0] = "odin"; argv[1] = "build"; argv[2] = fmt.tprintf("examples/%s", ex)
		argv[3] = "-collection:chiib=."; argv[4] = "-o:none"
		argv[5] = fmt.tprintf("-out:%s/chiib-ex-%s", tmpdir, ex)
		append(&p2_cmds, Cmd_Task{argv = argv})
	}
	when ODIN_OS == .Linux {
		tools := []struct { name, path, extra: string }{
			{"tool:chiib-hot", "tools/chiib-hot", "-define:CHIIB_INSPECT=true"},
			{"tool:chiib", "tools/chiib", ""},
			{"tool:chiib-rpc", "tools/chiib-rpc", ""},
			{"tool:chiib-dap", "tools/chiib-dap", ""},
			{"tool:chiib-icons", "tools/chiib-icons", ""},
			{"tool:chiib-inspect", "tools/chiib-inspect", ""},
			{"tool:maint", "tools/maint", ""},
		}
		for tl in tools {
			if len(tl.extra) > 0 {
				argv := make([]string, 7, context.temp_allocator)
				argv[0] = "odin"; argv[1] = "build"; argv[2] = tl.path
				argv[3] = tl.extra; argv[4] = "-collection:chiib=."; argv[5] = "-o:none"
				argv[6] = fmt.tprintf("-out:%s/%s", tmpdir, filepath.base(tl.path))
				append(&p2_cmds, Cmd_Task{argv = argv})
			} else {
				argv := make([]string, 6, context.temp_allocator)
				argv[0] = "odin"; argv[1] = "build"; argv[2] = tl.path
				argv[3] = "-collection:chiib=."; argv[4] = "-o:none"
				argv[5] = fmt.tprintf("-out:%s/%s", tmpdir, filepath.base(tl.path))
				append(&p2_cmds, Cmd_Task{argv = argv})
			}
		}
		wb_argv := make([]string, 8, context.temp_allocator)
		wb_argv[0] = "odin"; wb_argv[1] = "build"; wb_argv[2] = "examples/workbench"
		wb_argv[3] = "-build-mode:dll"; wb_argv[4] = "-define:CHIIB_HOT=true"
		wb_argv[5] = "-collection:chiib=."; wb_argv[6] = "-o:none"
		wb_argv[7] = fmt.tprintf("-out:%s/workbench.so", tmpdir)
		append(&p2_cmds, Cmd_Task{argv = wb_argv})
	}

	idx := 0
	for ex in examples {
		append(&phase2, Job{name = fmt.tprintf("example:%s", ex), fn = run_cmd_task, user = &p2_cmds[idx]})
		idx += 1
	}
	when ODIN_OS == .Linux {
		tool_names := []string{
			"tool:chiib-hot", "tool:chiib", "tool:chiib-rpc", "tool:chiib-dap",
			"tool:chiib-icons", "tool:chiib-inspect", "tool:maint", "hot-dll:workbench",
		}
		for tn in tool_names {
			append(&phase2, Job{name = tn, fn = run_cmd_task, user = &p2_cmds[idx]})
			idx += 1
		}
	}

	if !run_jobs(phase2[:], jobs_n) { return 1 }
	fmt.println("check OK")
	return 0
}
