package icon_compiler

import "core:strings"
import "core:testing"

@(test)
test_svg_name_to_odin :: proc(tst: ^testing.T) {
	a := svg_name_to_odin("trash-2"); defer delete(a)
	testing.expect_value(tst, a, "Trash_2")

	b := svg_name_to_odin("panel-right"); defer delete(b)
	testing.expect_value(tst, b, "Panel_Right")

	c := svg_name_to_odin("x"); defer delete(c)
	testing.expect_value(tst, c, "X")

	d := svg_name_to_odin("2fa"); defer delete(d)
	testing.expect_value(tst, d, "I_2fa")
}

@(test)
test_compile_svg_valid_primitives_groups_and_paths :: proc(tst: ^testing.T) {
	svg := `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2">
		<title>Sample</title>
		<circle cx="12" cy="12" r="3"/>
		<rect x="3" y="3" width="18" height="18" rx="2"/>
		<line x1="6" y1="6" x2="18" y2="18"/>
		<g stroke-width="1.5">
			<path d="M4 12a8 8 0 0116 0c0 4-4 8-8 8z"/>
		</g>
	</svg>`

	ic, err := compile_svg("sample-gear", svg)
	defer compiled_icon_destroy(&ic)
	defer compile_error_destroy(&err)
	testing.expect_value(tst, err.kind, Error_Kind.None)
	testing.expect_value(tst, ic.enum_name, "Sample_Gear")
	testing.expect_value(tst, len(ic.ops), 4)
	testing.expect_value(tst, ic.ops[0].kind, Op_Kind.Circle_Stroke)
	testing.expect_value(tst, ic.ops[1].kind, Op_Kind.Rect_Stroke)
	testing.expect_value(tst, ic.ops[2].kind, Op_Kind.Line)
	testing.expect_value(tst, ic.ops[3].kind, Op_Kind.Polyline)
	testing.expect(tst, ic.ops[3].closed, "path Z marks polyline closed")
	testing.expect(tst, abs(ic.ops[3].stroke_ratio - (1.5 / 24.0)) < 1e-4, "<g> stroke-width inherited")
	testing.expect(tst, len(ic.pts) >= 8, "arc + cubic flattened into smooth vertices")

	code, gerr := generate_odin([]Compiled_Icon{ic}, Codegen_Opts{pkg_name = "icons", enum_name = "Icon"})
	defer delete(code)
	defer compile_error_destroy(&gerr)
	testing.expect_value(tst, gerr.kind, Error_Kind.None)
	testing.expect(tst, strings.contains(code, "Sample_Gear,"), "enum contains Sample_Gear")
	testing.expect(tst, strings.contains(code, "dl_draw :: proc("), "generated dl_draw proc")
	testing.expect(tst, strings.contains(code, "draw_user :: proc("), "generated draw_user adapter")
}

@(test)
test_strict_validation_rejects_all_unsupported_assumptions :: proc(tst: ^testing.T) {
	Case :: struct {
		name:     string,
		svg:      string,
		expected: Error_Kind,
	}
	cases := [?]Case{
		{"missing svg root", `<path d="M0 0L10 10"/>`, .Missing_Svg_Root},
		{"missing viewBox", `<svg><line x1="0" y1="0" x2="10" y2="10"/></svg>`, .Invalid_ViewBox},
		{"zero viewBox", `<svg viewBox="0 0 0 24"><line x1="0" y1="0" x2="10" y2="10"/></svg>`, .Invalid_ViewBox},
		{"transform attr", `<svg viewBox="0 0 24 24"><g transform="rotate(45)"><line x1="0" y1="0" x2="10" y2="10"/></g></svg>`, .Unsupported_Transform},
		{"inline style", `<svg viewBox="0 0 24 24"><rect x="2" y="2" width="10" height="10" style="fill:red"/></svg>`, .Unsupported_Style},
		{"unsupported tag <use>", `<svg viewBox="0 0 24 24"><use href="#a"/></svg>`, .Unsupported_Element},
		{"unsupported tag <linearGradient>", `<svg viewBox="0 0 24 24"><defs><linearGradient id="g"/></defs></svg>`, .Unsupported_Element},
		{"paint server url()", `<svg viewBox="0 0 24 24"><rect x="1" y="1" width="10" height="10" fill="url(#g)"/></svg>`, .Unsupported_Paint},
		{"stroke-dasharray", `<svg viewBox="0 0 24 24" stroke="currentColor"><line x1="1" y1="1" x2="10" y2="10" stroke-dasharray="2 2"/></svg>`, .Unsupported_Attribute},
		{"partial opacity", `<svg viewBox="0 0 24 24"><circle cx="12" cy="12" r="5" opacity="0.5"/></svg>`, .Unsupported_Attribute},
		{"percentage unit", `<svg viewBox="0 0 24 24"><circle cx="50%" cy="12" r="5"/></svg>`, .Unsupported_Unit},
		{"non-uniform rect rx ry", `<svg viewBox="0 0 24 24"><rect x="2" y="2" width="20" height="20" rx="2" ry="6"/></svg>`, .Unsupported_Attribute},
		{"malformed path", `<svg viewBox="0 0 24 24" stroke="currentColor"><path d="M1 2 C 3 4"/></svg>`, .Malformed_Path},
		{"unknown path token", `<svg viewBox="0 0 24 24" stroke="currentColor"><path d="X 1 2"/></svg>`, .Malformed_Path},
		{"compound filled path", `<svg viewBox="0 0 24 24" fill="currentColor"><path d="M0 0h24v24H0z M6 6h12v12H6z"/></svg>`, .Unsupported_Compound_Fill},
		{"empty icon", `<svg viewBox="0 0 24 24"></svg>`, .Empty_Icon},
	}

	for c in cases {
		ic, err := compile_svg(c.name, c.svg)
		defer compiled_icon_destroy(&ic)
		defer compile_error_destroy(&err)
		testing.expectf(tst, err.kind == c.expected, "%s: expected %v, got %v (%s)", c.name, c.expected, err.kind, err.detail)
	}

	// Duplicate enum names rejected by generate_odin.
	ic1, e1 := compile_svg("foo-bar", `<svg viewBox="0 0 24 24" stroke="currentColor"><line x1="1" y1="1" x2="5" y2="5"/></svg>`)
	defer compiled_icon_destroy(&ic1); defer compile_error_destroy(&e1)
	ic2, e2 := compile_svg("foo_bar", `<svg viewBox="0 0 24 24" stroke="currentColor"><line x1="1" y1="1" x2="5" y2="5"/></svg>`)
	defer compiled_icon_destroy(&ic2); defer compile_error_destroy(&e2)
	code, dup_err := generate_odin([]Compiled_Icon{ic1, ic2}, Codegen_Opts{})
	defer delete(code); defer compile_error_destroy(&dup_err)
	testing.expect_value(tst, dup_err.kind, Error_Kind.Duplicate_Enum_Name)
}
