package icon_compiler

import "core:fmt"
import "core:math"
import "core:mem"
import "core:strconv"
import "core:strings"

// Error_Kind classifies why an SVG failed strict compilation.
Error_Kind :: enum u8 {
	None = 0,
	Missing_Svg_Root,
	Invalid_ViewBox,
	Unsupported_Element,
	Unsupported_Attribute,
	Unsupported_Transform,
	Unsupported_Style,
	Unsupported_Paint,
	Unsupported_Unit,
	Unsupported_Compound_Fill,
	Malformed_Path,
	Malformed_Numbers,
	Empty_Icon,
	Duplicate_Enum_Name,
}

// Compile_Error describes a strict validation or compilation failure.
// `detail` is allocated with the caller's allocator when non-empty; free via
// `compile_error_destroy` (or use a temp/arena allocator).
Compile_Error :: struct {
	kind:   Error_Kind,
	detail: string,
}

compile_error_destroy :: proc(err: ^Compile_Error, allocator := context.allocator) {
	if len(err.detail) > 0 {
		delete(err.detail, allocator)
	}
	err^ = {}
}

Op_Kind :: enum u8 {
	Line,
	Circle_Stroke,
	Circle_Fill,
	Rect_Stroke,
	Rect_Fill,
	Polyline,
	Path_Fill,
}

Compiled_Op :: struct {
	kind:         Op_Kind,
	a, b, c, d:   f32, // Line(x0,y0,x1,y1), Circle(cx,cy,r,0), Rect(x,y,w,h)
	e:            f32, // Rect(rx)
	pts_off:      u32,
	pts_cnt:      u16,
	closed:       bool,
	even_odd:     bool, // Path_Fill fill-rule="evenodd"
	stroke_ratio: f32,  // stroke_width / viewBox_size
}

Compiled_Icon :: struct {
	raw_name:  string, // e.g. "trash-2"
	enum_name: string, // e.g. "Trash_2"
	ops:       [dynamic]Compiled_Op,
	pts:       [dynamic][2]f32,
}

compiled_icon_destroy :: proc(ic: ^Compiled_Icon, allocator := context.allocator) {
	delete(ic.raw_name, allocator)
	delete(ic.enum_name, allocator)
	delete(ic.ops)
	delete(ic.pts)
	ic^ = {}
}

// svg_name_to_odin converts kebab/snake names like "trash-2" or "panel-right"
// into Odin Camel_Case enum identifiers ("Trash_2", "Panel_Right").
svg_name_to_odin :: proc(raw: string, allocator := context.allocator) -> string {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	cap_next := true
	prev_us := false
	for i := 0; i < len(raw); i += 1 {
		ch := raw[i]
		if ch == '-' || ch == '_' || ch == ' ' {
			if strings.builder_len(b) > 0 && !prev_us {
				strings.write_byte(&b, '_')
				prev_us = true
			}
			cap_next = true
			continue
		}
		if (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') {
			if strings.builder_len(b) == 0 && ch >= '0' && ch <= '9' {
				strings.write_byte(&b, 'I')
				strings.write_byte(&b, '_')
			}
			if cap_next && ch >= 'a' && ch <= 'z' {
				strings.write_byte(&b, ch - 'a' + 'A')
			} else {
				strings.write_byte(&b, ch)
			}
			cap_next = false
			prev_us = false
		}
	}
	if strings.builder_len(b) == 0 {
		strings.write_string(&b, "Icon")
	}
	return strings.to_string(b)
}

@(private = "file")
Svg_ViewBox :: struct {
	x, y, w, h: f32,
}

@(private = "file")
Paint_State :: struct {
	do_fill:      bool,
	do_stroke:    bool,
	stroke_width: f32,
	even_odd:     bool,
}

@(private = "file")
norm_pt :: proc(vb: Svg_ViewBox, x, y: f32) -> [2]f32 {
	s := max(vb.w, vb.h)
	ox := (s - vb.w) * 0.5
	oy := (s - vb.h) * 0.5
	return {(x - vb.x + ox) / s, (y - vb.y + oy) / s}
}

@(private = "file")
norm_len :: proc(vb: Svg_ViewBox, v: f32) -> f32 {
	return v / max(vb.w, vb.h)
}

@(private = "package")
make_err :: proc(kind: Error_Kind, al: mem.Allocator, format: string, args: ..any) -> Compile_Error {
	return Compile_Error{
		kind   = kind,
		detail = fmt.aprintf(format, ..args, allocator = al),
	}
}

// compile_svg validates and lowers a single SVG file into normalized [0..1] ops.
// Returns `Compile_Error{kind != .None}` if any assumption is violated.
compile_svg :: proc(
	raw_name: string,
	svg_text: string,
	flatness: f32 = 0.12,
	allocator := context.allocator,
) -> (ic: Compiled_Icon, err: Compile_Error) {
	ic.raw_name = strings.clone(raw_name, allocator)
	ic.enum_name = svg_name_to_odin(raw_name, allocator)
	ic.ops = make([dynamic]Compiled_Op, 0, 8, allocator)
	ic.pts = make([dynamic][2]f32, 0, 32, allocator)

	vb: Svg_ViewBox
	has_svg := false
	has_vb := false
	skip_meta_depth := 0

	// Paint inheritance stack (pushed on `<svg>` and non-self-closing `<g>`).
	paint_stack: [16]Paint_State
	paint_depth := 0

	fail :: proc(ic: ^Compiled_Icon, al: mem.Allocator, e: Compile_Error) -> (Compiled_Icon, Compile_Error) {
		compiled_icon_destroy(ic, al)
		return {}, e
	}

	i := 0
	n := len(svg_text)
	for i < n {
		lt := strings.index_byte(svg_text[i:], '<')
		if lt < 0 { break }
		i += lt + 1
		if i >= n { break }

		// Skip XML comments and declarations (`<!-- ... -->`, `<?xml ... ?>`, `<!DOCTYPE ...>`).
		if svg_text[i] == '!' {
			if strings.has_prefix(svg_text[i:], "!--") {
				end_c := strings.index(svg_text[i:], "-->")
				if end_c < 0 { break }
				i += end_c + 3
				continue
			}
			gt := strings.index_byte(svg_text[i:], '>')
			if gt < 0 { break }
			i += gt + 1
			continue
		}
		if svg_text[i] == '?' {
			gt := strings.index_byte(svg_text[i:], '>')
			if gt < 0 { break }
			i += gt + 1
			continue
		}

		// Closing tag (`</g>`, `</title>`, `</svg>`, ...).
		if svg_text[i] == '/' {
			i += 1
			ts := i
			for i < n && !is_ws(svg_text[i]) && svg_text[i] != '>' { i += 1 }
			ctag := svg_text[ts:i]
			gt := strings.index_byte(svg_text[i:], '>')
			if gt >= 0 { i += gt + 1 } else { i = n }
			if ctag == "title" || ctag == "desc" || ctag == "metadata" {
				if skip_meta_depth > 0 { skip_meta_depth -= 1 }
			} else if ctag == "g" || ctag == "svg" {
				if paint_depth > 1 { paint_depth -= 1 }
			}
			continue
		}

		// Read opening tag name.
		tag_start := i
		for i < n && !is_ws(svg_text[i]) && svg_text[i] != '>' && svg_text[i] != '/' {
			i += 1
		}
		tag := svg_text[tag_start:i]

		// Scan attributes until `>` (respecting quotes).
		attr_start := i
		in_q: u8 = 0
		for i < n {
			ch := svg_text[i]
			if in_q != 0 {
				if ch == in_q { in_q = 0 }
			} else {
				if ch == '"' || ch == '\'' {
					in_q = ch
				} else if ch == '>' {
					break
				}
			}
			i += 1
		}
		attr_end := i
		self_closing := false
		if attr_end > attr_start && svg_text[attr_end - 1] == '/' {
			self_closing = true
			attr_end -= 1
		}
		attrs := svg_text[attr_start:attr_end]
		if i < n { i += 1 }

		// Ignore contents inside benign metadata tags.
		if tag == "title" || tag == "desc" || tag == "metadata" {
			if !self_closing { skip_meta_depth += 1 }
			continue
		}
		if skip_meta_depth > 0 { continue }

		// Validate forbidden attributes common to all elements.
		if v_err := validate_common_attrs(tag, attrs, allocator); v_err.kind != .None {
			return fail(&ic, allocator, v_err)
		}

		if tag == "svg" {
			has_svg = true
			if vbs, has := attr_get(attrs, "viewBox"); has {
				nums, nok := parse_num_list_strict(vbs, context.temp_allocator)
				if !nok || len(nums) != 4 || nums[2] <= 0 || nums[3] <= 0 {
					return fail(&ic, allocator, make_err(.Invalid_ViewBox, allocator, "invalid viewBox %q", vbs))
				}
				vb = {nums[0], nums[1], nums[2], nums[3]}
				has_vb = true
			} else {
				ws, hw := attr_get(attrs, "width")
				hs, hh := attr_get(attrs, "height")
				if hw && hh {
					wv, wok, wunit := parse_px_len(ws)
					hv, hok, hunit := parse_px_len(hs)
					if wunit { return fail(&ic, allocator, make_err(.Unsupported_Unit, allocator, "<svg> width=%q uses unsupported unit", ws)) }
					if hunit { return fail(&ic, allocator, make_err(.Unsupported_Unit, allocator, "<svg> height=%q uses unsupported unit", hs)) }
					if !wok || !hok || wv <= 0 || hv <= 0 {
						return fail(&ic, allocator, make_err(.Invalid_ViewBox, allocator, "<svg> invalid width=%q height=%q", ws, hs))
					}
					vb = {0, 0, wv, hv}
					has_vb = true
				}
			}
			// SVG spec defaults: fill=black, stroke=none, stroke-width=1.
			base := Paint_State{do_fill = true, do_stroke = false, stroke_width = 1.0}
			ps, p_err := apply_paint_attrs(base, tag, attrs, allocator)
			if p_err.kind != .None { return fail(&ic, allocator, p_err) }
			paint_stack[0] = ps
			paint_depth = 1
			continue
		}

		if !has_svg {
			return fail(&ic, allocator, make_err(.Missing_Svg_Root, allocator, "element <%s> appears before <svg> root", tag))
		}
		if !has_vb {
			return fail(&ic, allocator, make_err(.Invalid_ViewBox, allocator, "<svg> missing positive viewBox (or width & height)"))
		}

		cur_paint := paint_stack[paint_depth - 1]
		ps, p_err := apply_paint_attrs(cur_paint, tag, attrs, allocator)
		if p_err.kind != .None { return fail(&ic, allocator, p_err) }

		if tag == "g" {
			if !self_closing {
				if paint_depth >= len(paint_stack) {
					return fail(&ic, allocator, make_err(.Unsupported_Element, allocator, "<g> nesting exceeds %d", len(paint_stack)))
				}
				paint_stack[paint_depth] = ps
				paint_depth += 1
			}
			continue
		}

		sr := norm_len(vb, ps.stroke_width)

		switch tag {
		case "line":
			x1, e1 := attr_px_len(attrs, "x1", 0, tag, allocator); if e1.kind != .None { return fail(&ic, allocator, e1) }
			y1, e2 := attr_px_len(attrs, "y1", 0, tag, allocator); if e2.kind != .None { return fail(&ic, allocator, e2) }
			x2, e3 := attr_px_len(attrs, "x2", 0, tag, allocator); if e3.kind != .None { return fail(&ic, allocator, e3) }
			y2, e4 := attr_px_len(attrs, "y2", 0, tag, allocator); if e4.kind != .None { return fail(&ic, allocator, e4) }
			if ps.do_stroke {
				p0 := norm_pt(vb, x1, y1)
				p1 := norm_pt(vb, x2, y2)
				append(&ic.ops, Compiled_Op{kind = .Line, a = p0[0], b = p0[1], c = p1[0], d = p1[1], stroke_ratio = sr})
			}

		case "circle":
			cx, e1 := attr_px_len(attrs, "cx", 0, tag, allocator); if e1.kind != .None { return fail(&ic, allocator, e1) }
			cy, e2 := attr_px_len(attrs, "cy", 0, tag, allocator); if e2.kind != .None { return fail(&ic, allocator, e2) }
			rad, e3 := attr_px_len(attrs, "r", 0, tag, allocator); if e3.kind != .None { return fail(&ic, allocator, e3) }
			if rad > 0 {
				cp := norm_pt(vb, cx, cy)
				nr := norm_len(vb, rad)
				if ps.do_fill {
					append(&ic.ops, Compiled_Op{kind = .Circle_Fill, a = cp[0], b = cp[1], c = nr, stroke_ratio = sr})
				}
				if ps.do_stroke {
					append(&ic.ops, Compiled_Op{kind = .Circle_Stroke, a = cp[0], b = cp[1], c = nr, stroke_ratio = sr})
				}
			}

		case "ellipse":
			cx, e1 := attr_px_len(attrs, "cx", 0, tag, allocator); if e1.kind != .None { return fail(&ic, allocator, e1) }
			cy, e2 := attr_px_len(attrs, "cy", 0, tag, allocator); if e2.kind != .None { return fail(&ic, allocator, e2) }
			rx, e3 := attr_px_len(attrs, "rx", 0, tag, allocator); if e3.kind != .None { return fail(&ic, allocator, e3) }
			ry, e4 := attr_px_len(attrs, "ry", 0, tag, allocator); if e4.kind != .None { return fail(&ic, allocator, e4) }
			if rx > 0 && ry > 0 {
				if abs(rx - ry) < 1e-3 {
					cp := norm_pt(vb, cx, cy)
					nr := norm_len(vb, rx)
					if ps.do_fill {
						append(&ic.ops, Compiled_Op{kind = .Circle_Fill, a = cp[0], b = cp[1], c = nr, stroke_ratio = sr})
					}
					if ps.do_stroke {
						append(&ic.ops, Compiled_Op{kind = .Circle_Stroke, a = cp[0], b = cp[1], c = nr, stroke_ratio = sr})
					}
				} else {
					segs := clamp(int(math.ceil(max(rx, ry) * 2.5)), 16, 48)
					off := u32(len(ic.pts))
					for k in 0 ..< segs {
						ang := f32(k) * (2.0 * math.PI / f32(segs))
						append(&ic.pts, norm_pt(vb, cx + rx * math.cos(ang), cy + ry * math.sin(ang)))
					}
					cnt := u16(len(ic.pts) - int(off))
					if ps.do_fill {
						append(&ic.ops, Compiled_Op{kind = .Path_Fill, pts_off = off, pts_cnt = cnt, closed = true, even_odd = ps.even_odd, stroke_ratio = sr})
					}
					if ps.do_stroke {
						append(&ic.ops, Compiled_Op{kind = .Polyline, pts_off = off, pts_cnt = cnt, closed = true, stroke_ratio = sr})
					}
				}
			}

		case "rect":
			x, e1 := attr_px_len(attrs, "x", 0, tag, allocator); if e1.kind != .None { return fail(&ic, allocator, e1) }
			y, e2 := attr_px_len(attrs, "y", 0, tag, allocator); if e2.kind != .None { return fail(&ic, allocator, e2) }
			w, e3 := attr_px_len(attrs, "width", 0, tag, allocator); if e3.kind != .None { return fail(&ic, allocator, e3) }
			h, e4 := attr_px_len(attrs, "height", 0, tag, allocator); if e4.kind != .None { return fail(&ic, allocator, e4) }
			rx, e5 := attr_px_len(attrs, "rx", 0, tag, allocator); if e5.kind != .None { return fail(&ic, allocator, e5) }
			ry, e6 := attr_px_len(attrs, "ry", 0, tag, allocator); if e6.kind != .None { return fail(&ic, allocator, e6) }
			if rx > 0 && ry > 0 && abs(rx - ry) > 1e-3 {
				return fail(&ic, allocator, make_err(.Unsupported_Attribute, allocator, "<rect> non-uniform rx=%.2f ry=%.2f not supported", rx, ry))
			}
			rad := rx > 0 ? rx : ry
			if w > 0 && h > 0 {
				p0 := norm_pt(vb, x, y)
				nw := norm_len(vb, w)
				nh := norm_len(vb, h)
				nrad := norm_len(vb, rad)
				if ps.do_fill {
					append(&ic.ops, Compiled_Op{kind = .Rect_Fill, a = p0[0], b = p0[1], c = nw, d = nh, e = nrad, stroke_ratio = sr})
				}
				if ps.do_stroke {
					append(&ic.ops, Compiled_Op{kind = .Rect_Stroke, a = p0[0], b = p0[1], c = nw, d = nh, e = nrad, stroke_ratio = sr})
				}
			}

		case "polyline", "polygon":
			if pstr, has := attr_get(attrs, "points"); has {
				nums, nok := parse_num_list_strict(pstr, context.temp_allocator)
				if !nok || len(nums) < 4 || (len(nums) % 2) != 0 {
					return fail(&ic, allocator, make_err(.Malformed_Numbers, allocator, "<%s> malformed points=%q", tag, pstr))
				}
				closed := tag == "polygon"
				off := u32(len(ic.pts))
				for k := 0; k + 1 < len(nums); k += 2 {
					append(&ic.pts, norm_pt(vb, nums[k], nums[k + 1]))
				}
				cnt := u16(len(ic.pts) - int(off))
				if ps.do_fill {
					append(&ic.ops, Compiled_Op{kind = .Path_Fill, pts_off = off, pts_cnt = cnt, closed = true, even_odd = ps.even_odd, stroke_ratio = sr})
				}
				if ps.do_stroke {
					append(&ic.ops, Compiled_Op{kind = .Polyline, pts_off = off, pts_cnt = cnt, closed = closed, stroke_ratio = sr})
				}
			}

		case "path":
			if dstr, has := attr_get(attrs, "d"); has {
				if perr := compile_path_d(&ic, vb, dstr, ps, sr, flatness, allocator); perr.kind != .None {
					return fail(&ic, allocator, perr)
				}
			}

		case:
			return fail(&ic, allocator, make_err(.Unsupported_Element, allocator, "unsupported SVG element <%s>", tag))
		}
	}

	if !has_svg {
		return fail(&ic, allocator, make_err(.Missing_Svg_Root, allocator, "no <svg> root element found"))
	}
	if !has_vb {
		return fail(&ic, allocator, make_err(.Invalid_ViewBox, allocator, "<svg> missing positive viewBox (or width & height)"))
	}
	if len(ic.ops) == 0 {
		return fail(&ic, allocator, make_err(.Empty_Icon, allocator, "SVG produced 0 draw operations"))
	}
	return ic, {}
}

// --- Strict attribute validation --------------------------------------------

@(private = "file")
validate_common_attrs :: proc(tag, attrs: string, allocator := context.allocator) -> Compile_Error {
	if _, has := attr_get(attrs, "transform"); has {
		return make_err(.Unsupported_Transform, allocator, "<%s> has unsupported transform attribute", tag)
	}
	if _, has := attr_get(attrs, "style"); has {
		return make_err(.Unsupported_Style, allocator, "<%s> has unsupported inline style attribute", tag)
	}
	if _, has := attr_get(attrs, "clip-path"); has {
		return make_err(.Unsupported_Attribute, allocator, "<%s> has unsupported clip-path attribute", tag)
	}
	if _, has := attr_get(attrs, "mask"); has {
		return make_err(.Unsupported_Attribute, allocator, "<%s> has unsupported mask attribute", tag)
	}
	if _, has := attr_get(attrs, "filter"); has {
		return make_err(.Unsupported_Attribute, allocator, "<%s> has unsupported filter attribute", tag)
	}
	if da, has := attr_get(attrs, "stroke-dasharray"); has && da != "none" && len(strings.trim_space(da)) > 0 {
		return make_err(.Unsupported_Attribute, allocator, "<%s> has unsupported stroke-dasharray=%q", tag, da)
	}
	op_attrs := [3]string{"opacity", "fill-opacity", "stroke-opacity"}
	for oa in op_attrs {
		if ov, has := attr_get(attrs, oa); has {
			v, ok, bad_u := parse_px_len(ov)
			if bad_u || !ok || abs(v - 1.0) > 1e-3 {
				return make_err(.Unsupported_Attribute, allocator, "<%s> has unsupported %s=%q (only 1.0 supported)", tag, oa, ov)
			}
		}
	}
	return {}
}

@(private = "file")
apply_paint_attrs :: proc(base: Paint_State, tag, attrs: string, allocator := context.allocator) -> (Paint_State, Compile_Error) {
	ps := base
	if fl, has := attr_get(attrs, "fill"); has {
		t := strings.trim_space(fl)
		if strings.has_prefix(t, "url(") {
			return ps, make_err(.Unsupported_Paint, allocator, "<%s> has unsupported paint server fill=%q", tag, t)
		}
		ps.do_fill = t != "none" && t != "transparent"
	}
	if st, has := attr_get(attrs, "stroke"); has {
		t := strings.trim_space(st)
		if strings.has_prefix(t, "url(") {
			return ps, make_err(.Unsupported_Paint, allocator, "<%s> has unsupported paint server stroke=%q", tag, t)
		}
		ps.do_stroke = t != "none" && t != "transparent"
	}
	if sws, has := attr_get(attrs, "stroke-width"); has {
		v, ok, bad_u := parse_px_len(sws)
		if bad_u {
			return ps, make_err(.Unsupported_Unit, allocator, "<%s> stroke-width=%q uses unsupported unit", tag, sws)
		}
		if !ok || v < 0 {
			return ps, make_err(.Malformed_Numbers, allocator, "<%s> invalid stroke-width=%q", tag, sws)
		}
		ps.stroke_width = v
	}
	if fr, has := attr_get(attrs, "fill-rule"); has {
		t := strings.trim_space(fr)
		if t == "evenodd" {
			ps.even_odd = true
		} else if t == "nonzero" {
			ps.even_odd = false
		} else {
			return ps, make_err(.Unsupported_Attribute, allocator, "<%s> unsupported fill-rule=%q", tag, t)
		}
	}
	return ps, {}
}

// --- Attribute & strict number parsing --------------------------------------

@(private = "file")
is_ws :: proc(c: u8) -> bool {
	return c == ' ' || c == '\t' || c == '\n' || c == '\r'
}

@(private = "file")
attr_get :: proc(attrs, name: string) -> (val: string, ok: bool) {
	i := 0
	n := len(attrs)
	for i < n {
		for i < n && is_ws(attrs[i]) { i += 1 }
		if i >= n { break }
		ks := i
		for i < n && !is_ws(attrs[i]) && attrs[i] != '=' { i += 1 }
		key := attrs[ks:i]
		for i < n && is_ws(attrs[i]) { i += 1 }
		if i >= n || attrs[i] != '=' { continue }
		i += 1
		for i < n && is_ws(attrs[i]) { i += 1 }
		if i >= n { break }
		q := attrs[i]
		vs, ve: int
		if q == '"' || q == '\'' {
			i += 1
			vs = i
			for i < n && attrs[i] != q { i += 1 }
			ve = i
			if i < n { i += 1 }
		} else {
			vs = i
			for i < n && !is_ws(attrs[i]) { i += 1 }
			ve = i
		}
		if key == name {
			return attrs[vs:ve], true
		}
	}
	return "", false
}

// parse_px_len parses a unitless or `px` numeric length. Any other trailing
// suffix (`%`, `em`, `pt`, etc.) sets `unsupported_unit = true`.
@(private = "file")
parse_px_len :: proc(s: string) -> (val: f32, ok: bool, unsupported_unit: bool) {
	t := strings.trim_space(s)
	end := 0
	has_dot := false
	has_exp := false
	for end < len(t) {
		c := t[end]
		if c >= '0' && c <= '9' {
			end += 1
		} else if (c == '+' || c == '-') && (end == 0 || t[end - 1] == 'e' || t[end - 1] == 'E') {
			end += 1
		} else if c == '.' && !has_dot && !has_exp {
			has_dot = true
			end += 1
		} else if (c == 'e' || c == 'E') && !has_exp && end > 0 {
			has_exp = true
			end += 1
		} else {
			break
		}
	}
	if end == 0 { return 0, false, false }
	suffix := strings.trim_space(t[end:])
	if len(suffix) > 0 && suffix != "px" {
		return 0, false, true
	}
	v, pok := strconv.parse_f32(t[:end])
	return v, pok, false
}

@(private = "file")
attr_px_len :: proc(attrs, name: string, def: f32, tag: string, allocator := context.allocator) -> (f32, Compile_Error) {
	s, has := attr_get(attrs, name)
	if !has { return def, {} }
	v, ok, bad_u := parse_px_len(s)
	if bad_u {
		return 0, make_err(.Unsupported_Unit, allocator, "<%s> %s=%q uses unsupported unit", tag, name, s)
	}
	if !ok {
		return 0, make_err(.Malformed_Numbers, allocator, "<%s> invalid %s=%q", tag, name, s)
	}
	return v, {}
}

@(private = "file")
parse_num_list_strict :: proc(s: string, allocator := context.temp_allocator) -> ([]f32, bool) {
	out := make([dynamic]f32, 0, 16, allocator)
	i := 0
	for {
		path_skip_sep(s, &i)
		if i >= len(s) { break }
		v, ok := path_read_num(s, &i)
		if !ok { return nil, false }
		append(&out, v)
	}
	return out[:], true
}

// --- SVG Path `d` parser & flattener ----------------------------------------

@(private = "file")
path_skip_sep :: proc(s: string, i: ^int) {
	for i^ < len(s) {
		c := s[i^]
		if is_ws(c) || c == ',' { i^ += 1 } else { break }
	}
}

@(private = "file")
path_read_num :: proc(s: string, i: ^int) -> (f32, bool) {
	path_skip_sep(s, i)
	if i^ >= len(s) { return 0, false }
	start := i^
	if s[i^] == '+' || s[i^] == '-' { i^ += 1 }
	has_digit := false
	for i^ < len(s) && s[i^] >= '0' && s[i^] <= '9' {
		has_digit = true
		i^ += 1
	}
	if i^ < len(s) && s[i^] == '.' {
		i^ += 1
		for i^ < len(s) && s[i^] >= '0' && s[i^] <= '9' {
			has_digit = true
			i^ += 1
		}
	}
	if !has_digit {
		i^ = start
		return 0, false
	}
	if i^ < len(s) && (s[i^] == 'e' || s[i^] == 'E') {
		e_pos := i^
		i^ += 1
		if i^ < len(s) && (s[i^] == '+' || s[i^] == '-') { i^ += 1 }
		exp_digits := false
		for i^ < len(s) && s[i^] >= '0' && s[i^] <= '9' {
			exp_digits = true
			i^ += 1
		}
		if !exp_digits { i^ = e_pos }
	}
	v, ok := strconv.parse_f32(s[start:i^])
	return v, ok
}

@(private = "file")
path_read_flag :: proc(s: string, i: ^int) -> (bool, bool) {
	path_skip_sep(s, i)
	if i^ >= len(s) { return false, false }
	if s[i^] == '0' { i^ += 1; return false, true }
	if s[i^] == '1' { i^ += 1; return true, true }
	return false, false
}

@(private = "file")
is_path_cmd :: proc(c: u8) -> bool {
	switch c {
	case 'M', 'm', 'L', 'l', 'H', 'h', 'V', 'v', 'C', 'c', 'S', 's', 'Q', 'q', 'T', 't', 'A', 'a', 'Z', 'z':
		return true
	}
	return false
}

@(private = "file")
compile_path_d :: proc(
	ic: ^Compiled_Icon,
	vb: Svg_ViewBox,
	d: string,
	ps: Paint_State,
	sr: f32,
	flatness: f32,
	allocator := context.allocator,
) -> Compile_Error {
	sub := make([dynamic][2]f32, 0, 32, context.temp_allocator)
	filled_subpaths := 0

	flush_sub :: proc(
		ic: ^Compiled_Icon, vb: Svg_ViewBox, sub: ^[dynamic][2]f32,
		closed: bool, ps: Paint_State, sr: f32, filled_subpaths: ^int,
	) {
		if len(sub) == 0 { return }
		if closed && len(sub) >= 2 {
			dx := sub[len(sub) - 1][0] - sub[0][0]
			dy := sub[len(sub) - 1][1] - sub[0][1]
			if dx * dx + dy * dy < 1e-6 {
				pop(sub)
			}
		}
		if len(sub) == 1 {
			if ps.do_stroke {
				p0 := norm_pt(vb, sub[0][0], sub[0][1])
				append(&ic.ops, Compiled_Op{kind = .Line, a = p0[0], b = p0[1], c = p0[0] + 0.001, d = p0[1], stroke_ratio = sr})
			}
			clear(sub)
			return
		}
		if len(sub) == 2 && !closed && !ps.do_fill {
			if ps.do_stroke {
				p0 := norm_pt(vb, sub[0][0], sub[0][1])
				p1 := norm_pt(vb, sub[1][0], sub[1][1])
				append(&ic.ops, Compiled_Op{kind = .Line, a = p0[0], b = p0[1], c = p1[0], d = p1[1], stroke_ratio = sr})
			}
			clear(sub)
			return
		}
		off := u32(len(ic.pts))
		for p in sub {
			append(&ic.pts, norm_pt(vb, p[0], p[1]))
		}
		cnt := u16(len(ic.pts) - int(off))
		if ps.do_fill {
			filled_subpaths^ += 1
			append(&ic.ops, Compiled_Op{kind = .Path_Fill, pts_off = off, pts_cnt = cnt, closed = true, even_odd = ps.even_odd, stroke_ratio = sr})
		}
		if ps.do_stroke {
			append(&ic.ops, Compiled_Op{kind = .Polyline, pts_off = off, pts_cnt = cnt, closed = closed, stroke_ratio = sr})
		}
		clear(sub)
	}

	cx, cy: f32 = 0, 0
	sx, sy: f32 = 0, 0
	last_cp_x, last_cp_y: f32 = 0, 0
	last_cmd: u8 = 0
	cmd: u8 = 0
	i := 0

	for i < len(d) {
		path_skip_sep(d, &i)
		if i >= len(d) { break }
		if is_path_cmd(d[i]) {
			cmd = d[i]
			i += 1
		} else if cmd == 0 {
			return make_err(.Malformed_Path, allocator, "unexpected token %q in <path d> at offset %d", d[i:min(i+8, len(d))], i)
		}

		switch cmd {
		case 'M', 'm':
			x, ok1 := path_read_num(d, &i)
			y, ok2 := path_read_num(d, &i)
			if !ok1 || !ok2 { return make_err(.Malformed_Path, allocator, "truncated M/m command in <path d> at offset %d", i) }
			flush_sub(ic, vb, &sub, false, ps, sr, &filled_subpaths)
			if cmd == 'm' { x += cx; y += cy }
			cx, cy = x, y
			sx, sy = x, y
			append(&sub, [2]f32{cx, cy})
			last_cmd = cmd
			cmd = cmd == 'M' ? 'L' : 'l'

		case 'L', 'l':
			x, ok1 := path_read_num(d, &i)
			y, ok2 := path_read_num(d, &i)
			if !ok1 || !ok2 { return make_err(.Malformed_Path, allocator, "truncated L/l command in <path d> at offset %d", i) }
			if cmd == 'l' { x += cx; y += cy }
			cx, cy = x, y
			append(&sub, [2]f32{cx, cy})
			last_cmd = cmd

		case 'H', 'h':
			x, ok1 := path_read_num(d, &i)
			if !ok1 { return make_err(.Malformed_Path, allocator, "truncated H/h command in <path d> at offset %d", i) }
			if cmd == 'h' { x += cx }
			cx = x
			append(&sub, [2]f32{cx, cy})
			last_cmd = cmd

		case 'V', 'v':
			y, ok1 := path_read_num(d, &i)
			if !ok1 { return make_err(.Malformed_Path, allocator, "truncated V/v command in <path d> at offset %d", i) }
			if cmd == 'v' { y += cy }
			cy = y
			append(&sub, [2]f32{cx, cy})
			last_cmd = cmd

		case 'C', 'c':
			x1, o1 := path_read_num(d, &i)
			y1, o2 := path_read_num(d, &i)
			x2, o3 := path_read_num(d, &i)
			y2, o4 := path_read_num(d, &i)
			x3, o5 := path_read_num(d, &i)
			y3, o6 := path_read_num(d, &i)
			if !(o1 && o2 && o3 && o4 && o5 && o6) { return make_err(.Malformed_Path, allocator, "truncated C/c command in <path d> at offset %d", i) }
			if cmd == 'c' {
				x1 += cx; y1 += cy
				x2 += cx; y2 += cy
				x3 += cx; y3 += cy
			}
			flatten_cubic(&sub, {cx, cy}, {x1, y1}, {x2, y2}, {x3, y3}, flatness, 0)
			last_cp_x, last_cp_y = x2, y2
			cx, cy = x3, y3
			last_cmd = cmd

		case 'S', 's':
			x2, o1 := path_read_num(d, &i)
			y2, o2 := path_read_num(d, &i)
			x3, o3 := path_read_num(d, &i)
			y3, o4 := path_read_num(d, &i)
			if !(o1 && o2 && o3 && o4) { return make_err(.Malformed_Path, allocator, "truncated S/s command in <path d> at offset %d", i) }
			if cmd == 's' {
				x2 += cx; y2 += cy
				x3 += cx; y3 += cy
			}
			x1, y1 := cx, cy
			if last_cmd == 'C' || last_cmd == 'c' || last_cmd == 'S' || last_cmd == 's' {
				x1 = 2 * cx - last_cp_x
				y1 = 2 * cy - last_cp_y
			}
			flatten_cubic(&sub, {cx, cy}, {x1, y1}, {x2, y2}, {x3, y3}, flatness, 0)
			last_cp_x, last_cp_y = x2, y2
			cx, cy = x3, y3
			last_cmd = cmd

		case 'Q', 'q':
			x1, o1 := path_read_num(d, &i)
			y1, o2 := path_read_num(d, &i)
			x2, o3 := path_read_num(d, &i)
			y2, o4 := path_read_num(d, &i)
			if !(o1 && o2 && o3 && o4) { return make_err(.Malformed_Path, allocator, "truncated Q/q command in <path d> at offset %d", i) }
			if cmd == 'q' {
				x1 += cx; y1 += cy
				x2 += cx; y2 += cy
			}
			flatten_quad(&sub, {cx, cy}, {x1, y1}, {x2, y2}, flatness, 0)
			last_cp_x, last_cp_y = x1, y1
			cx, cy = x2, y2
			last_cmd = cmd

		case 'T', 't':
			x2, o1 := path_read_num(d, &i)
			y2, o2 := path_read_num(d, &i)
			if !(o1 && o2) { return make_err(.Malformed_Path, allocator, "truncated T/t command in <path d> at offset %d", i) }
			if cmd == 't' { x2 += cx; y2 += cy }
			x1, y1 := cx, cy
			if last_cmd == 'Q' || last_cmd == 'q' || last_cmd == 'T' || last_cmd == 't' {
				x1 = 2 * cx - last_cp_x
				y1 = 2 * cy - last_cp_y
			}
			flatten_quad(&sub, {cx, cy}, {x1, y1}, {x2, y2}, flatness, 0)
			last_cp_x, last_cp_y = x1, y1
			cx, cy = x2, y2
			last_cmd = cmd

		case 'A', 'a':
			rx, o1 := path_read_num(d, &i)
			ry, o2 := path_read_num(d, &i)
			rot, o3 := path_read_num(d, &i)
			large_arc, o4 := path_read_flag(d, &i)
			sweep, o5 := path_read_flag(d, &i)
			x, o6 := path_read_num(d, &i)
			y, o7 := path_read_num(d, &i)
			if !(o1 && o2 && o3 && o4 && o5 && o6 && o7) { return make_err(.Malformed_Path, allocator, "truncated A/a command in <path d> at offset %d", i) }
			if cmd == 'a' { x += cx; y += cy }
			flatten_arc(&sub, {cx, cy}, {x, y}, rx, ry, rot, large_arc, sweep, flatness)
			cx, cy = x, y
			last_cmd = cmd

		case 'Z', 'z':
			flush_sub(ic, vb, &sub, true, ps, sr, &filled_subpaths)
			cx, cy = sx, sy
			last_cmd = cmd
			cmd = 0
		}
	}
	flush_sub(ic, vb, &sub, false, ps, sr, &filled_subpaths)

	if ps.do_fill && filled_subpaths > 1 {
		return make_err(.Unsupported_Compound_Fill, allocator, "filled <path> has %d subpaths (compound filled paths / holes are not supported)", filled_subpaths)
	}
	return {}
}

@(private = "file")
flatten_cubic :: proc(out: ^[dynamic][2]f32, p0, p1, p2, p3: [2]f32, tol: f32, depth: int) {
	dx := p3[0] - p0[0]
	dy := p3[1] - p0[1]
	d2 := abs((p1[0] - p3[0]) * dy - (p1[1] - p3[1]) * dx)
	d3 := abs((p2[0] - p3[0]) * dy - (p2[1] - p3[1]) * dx)
	if depth >= 7 || (d2 + d3) * (d2 + d3) <= tol * tol * (dx * dx + dy * dy + 1e-6) {
		append(out, p3)
		return
	}
	p01 := [2]f32{(p0[0] + p1[0]) * 0.5, (p0[1] + p1[1]) * 0.5}
	p12 := [2]f32{(p1[0] + p2[0]) * 0.5, (p1[1] + p2[1]) * 0.5}
	p23 := [2]f32{(p2[0] + p3[0]) * 0.5, (p2[1] + p3[1]) * 0.5}
	p012 := [2]f32{(p01[0] + p12[0]) * 0.5, (p01[1] + p12[1]) * 0.5}
	p123 := [2]f32{(p12[0] + p23[0]) * 0.5, (p12[1] + p23[1]) * 0.5}
	mid := [2]f32{(p012[0] + p123[0]) * 0.5, (p012[1] + p123[1]) * 0.5}
	flatten_cubic(out, p0, p01, p012, mid, tol, depth + 1)
	flatten_cubic(out, mid, p123, p23, p3, tol, depth + 1)
}

@(private = "file")
flatten_quad :: proc(out: ^[dynamic][2]f32, p0, p1, p2: [2]f32, tol: f32, depth: int) {
	mx := (p0[0] + 2 * p1[0] + p2[0]) * 0.25
	my := (p0[1] + 2 * p1[1] + p2[1]) * 0.25
	cx := (p0[0] + p2[0]) * 0.5
	cy := (p0[1] + p2[1]) * 0.5
	ex := mx - cx
	ey := my - cy
	if depth >= 7 || ex * ex + ey * ey <= tol * tol {
		append(out, p2)
		return
	}
	p01 := [2]f32{(p0[0] + p1[0]) * 0.5, (p0[1] + p1[1]) * 0.5}
	p12 := [2]f32{(p1[0] + p2[0]) * 0.5, (p1[1] + p2[1]) * 0.5}
	mid := [2]f32{(p01[0] + p12[0]) * 0.5, (p01[1] + p12[1]) * 0.5}
	flatten_quad(out, p0, p01, mid, tol, depth + 1)
	flatten_quad(out, mid, p12, p2, tol, depth + 1)
}

@(private = "file")
flatten_arc :: proc(out: ^[dynamic][2]f32, p1, p2: [2]f32, rx_in, ry_in, x_rot_deg: f32, large_arc, sweep: bool, tol: f32) {
	if p1[0] == p2[0] && p1[1] == p2[1] { return }
	rx := abs(rx_in)
	ry := abs(ry_in)
	if rx < 1e-6 || ry < 1e-6 {
		append(out, p2)
		return
	}
	phi := f64(x_rot_deg) * (math.PI / 180.0)
	cphi := math.cos(phi)
	sphi := math.sin(phi)

	dx2 := f64(p1[0] - p2[0]) * 0.5
	dy2 := f64(p1[1] - p2[1]) * 0.5
	x1p := cphi * dx2 + sphi * dy2
	y1p := -sphi * dx2 + cphi * dy2

	rxd := f64(rx)
	ryd := f64(ry)
	lam := (x1p * x1p) / (rxd * rxd) + (y1p * y1p) / (ryd * ryd)
	if lam > 1.0 {
		s := math.sqrt(lam)
		rxd *= s
		ryd *= s
	}

	num := max(rxd * rxd * ryd * ryd - rxd * rxd * y1p * y1p - ryd * ryd * x1p * x1p, 0.0)
	den := max(rxd * rxd * y1p * y1p + ryd * ryd * x1p * x1p, 1e-12)
	k := math.sqrt(num / den)
	if large_arc == sweep { k = -k }
	cxp := k * (rxd * y1p / ryd)
	cyp := k * (-ryd * x1p / rxd)

	mx := f64(p1[0] + p2[0]) * 0.5
	my := f64(p1[1] + p2[1]) * 0.5
	cx := cphi * cxp - sphi * cyp + mx
	cy := sphi * cxp + cphi * cyp + my

	vec_angle :: proc(ux, uy, vx, vy: f64) -> f64 {
		dot := ux * vx + uy * vy
		ulen := math.sqrt(ux * ux + uy * uy)
		vlen := math.sqrt(vx * vx + vy * vy)
		c := clamp(dot / max(ulen * vlen, 1e-12), -1.0, 1.0)
		ang := math.acos(c)
		if ux * vy - uy * vx < 0 { ang = -ang }
		return ang
	}

	ux := (x1p - cxp) / rxd
	uy := (y1p - cyp) / ryd
	vx := (-x1p - cxp) / rxd
	vy := (-y1p - cyp) / ryd
	theta1 := vec_angle(1, 0, ux, uy)
	dtheta := vec_angle(ux, uy, vx, vy)
	if !sweep && dtheta > 0 { dtheta -= 2.0 * math.PI }
	if sweep && dtheta < 0 { dtheta += 2.0 * math.PI }

	rmax := max(rxd, ryd)
	step_ang := math.acos(clamp(1.0 - f64(tol) / max(rmax, 1e-3), -1.0, 1.0)) * 2.0
	if step_ang < 0.05 { step_ang = 0.05 }
	segs := clamp(int(math.ceil(abs(dtheta) / step_ang)), 2, 48)
	for s := 1; s <= segs; s += 1 {
		t := theta1 + dtheta * (f64(s) / f64(segs))
		ct := math.cos(t)
		st := math.sin(t)
		px := cphi * (rxd * ct) - sphi * (ryd * st) + cx
		py := sphi * (rxd * ct) + cphi * (ryd * st) + cy
		append(out, [2]f32{f32(px), f32(py)})
	}
}
