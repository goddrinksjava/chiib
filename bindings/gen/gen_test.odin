package bindings_gen

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"

@(test)
test_generate_public_surface_with_directives :: proc(t: ^testing.T) {
	dir := fmt.tprintf("/tmp/chiib-bindgen-test-%d", os.get_pid())
	defer _ = os.remove_all(dir)
	testing.expect(t, os.mkdir_all(dir) == nil)

	src := `package demo

// Widget options.
Widget_Opts :: struct {
	// Visible field docs.
	visible: int,
	_hidden: int,
}

// Widget mode.
Widget_Mode :: enum u8 { A, B }

// Does a thing.
do_thing :: proc(x: i32, flag: ^bool) -> i32 { return x }

// bind: skip
public_but_skipped :: proc() {}

@(private = "file")
hidden_proc :: proc() {}

// bind: name=alias_name
// bind: doc=Aliased docs.
aliased :: proc() {}

// generic procs are skipped
generic_proc :: proc(x: $T) -> T { return x }

// Scoped section.
@(deferred_in=section_end)
section_scope :: proc(x: i32) -> bool { _ = x; return true }
section_end :: proc(x: i32) { _ = x }
`
	testing.expect(t, os.write_entire_file(fmt.tprintf("%s/demo.odin", dir), transmute([]u8)src) == nil)

	out, ok, err := generate(dir, {module_name = "demo_mod", doc = "Demo bindings"})
	testing.expectf(t, ok, "generate failed: %s", err)
	content_bytes, rerr := os.read_entire_file(out, context.allocator)
	testing.expect(t, rerr == nil)
	content := string(content_bytes)
	defer delete(content_bytes)

	testing.expect(t, strings.contains(content, "register_bindings_generated :: proc(m: ^bind.Module)"))
	testing.expect(t, strings.contains(content, `bind.add_type_docs(m, "Widget_Opts", type_info_of(Widget_Opts), "Widget options.", []bind.Field_Doc{{field = "visible", doc = "Visible field docs."}})`))
	testing.expect(t, strings.contains(content, `bind.add_enum(m, "Widget_Mode", type_info_of(Widget_Mode), "Widget mode.")`))
	testing.expect(t, strings.contains(content, `_bind_do_thing :: proc(call: ^bind.Call`), "direct Host_IO wrapper emitted")
	testing.expect(t, strings.contains(content, `bind.inout_push_io(call, _a1)`), "in_out pointer push emitted")
	testing.expect(t, strings.contains(content, `{name = "flag", type_str = "boolean", role = .In_Out}`), "Proc_Spec param name & In_Out role")
	testing.expect(t, strings.contains(content, `name = "alias_name", doc = "Aliased docs."`), "aliased proc spec")
	testing.expect(t, strings.contains(content, `name = "section", doc = "Scoped section."`), "deferred_in scope generated")
	testing.expect(t, strings.contains(content, `role = .Scope_Body`), "Scope_Body role emitted")
	testing.expect(t, !strings.contains(content, `_bind_section_end`), "scope closer not exposed")
	testing.expect(t, !strings.contains(content, "public_but_skipped"), "bind: skip excludes")
	testing.expect(t, !strings.contains(content, "hidden_proc"), "private excludes")
	testing.expect(t, !strings.contains(content, "generic_proc"), "generic excludes")
	testing.expect(t, strings.contains(content, `bind.register_module(reg, "demo_mod", "Demo bindings")`))

	// A hand-written register_bindings suppresses the generated wrapper.
	hook := `package demo

import bind "chiib:bindings"

register_bindings :: proc(reg: ^bind.Registry) {
	m := bind.register_module(reg, "demo_mod")
	register_bindings_generated(m)
}
`
	testing.expect(t, os.write_entire_file(fmt.tprintf("%s/hooks.odin", dir), transmute([]u8)hook) == nil)
	src2, ok2, err2 := generate_source(dir, {module_name = "demo_mod"})
	defer delete(src2)
	testing.expectf(t, ok2, "generate_source failed: %s", err2)
	testing.expect(t, !strings.contains(src2, "register_bindings :: proc(reg: ^bind.Registry)"), "hand-written hook keeps ownership")
	testing.expect(t, strings.contains(src2, "register_bindings_generated :: proc(m: ^bind.Module)"))
}
