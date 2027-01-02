package widgets

// Declarative Agent-to-UI (A2UI) surface renderer for `chiib:widgets`.
//
// Follows A2UI's flat adjacency-list component model + reactive data model
// (`surfaceUpdate`, `dataModelUpdate`, `beginRendering`, `userAction`).
// Standard components map directly onto `chiib:widgets`; `.Custom` delegates
// to an app callback so domain views (`Diff_Viewer`, `Table`, `Graph`, etc.)
// compose seamlessly inside agent-authored surfaces.

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import ui "chiib:ui"

// A2UI_Kind identifies a component in an `A2UI_Surface`.
A2UI_Kind :: enum u8 {
	Column,
	Row,
	Card,
	Divider,
	Text,
	Badge,
	Kv_Row,
	Progress,
	Button,
	Text_Field,
	Toggle,
	Choice_Picker,
	Slider,
	Custom,
}

// A2UI_Text_Role maps declarative text hierarchy onto theme typography roles.
A2UI_Text_Role :: enum u8 {
	Body,
	Title,
	Small,
	Caption,
	Mono,
}

// A2UI_Value is a typed entry in a surface's reactive data model.
A2UI_Value :: union {
	string,
	bool,
	i64,
	f64,
}

// A2UI_Component describes one node in the surface's flat component table.
A2UI_Component :: struct {
	id:          string,
	kind:        A2UI_Kind,
	children:    []string, // child component IDs (for Column, Row, Card)
	text:        string,   // literal label / title / value
	secondary:   string,   // placeholder / kv value / custom type name
	bind_key:    string,   // data model key for reactive value or two-way input
	action:      string,   // action name emitted on Button click or Toggle change
	tone:        Badge_Tone,
	text_role:   A2UI_Text_Role,
	options:     []string, // choices for Choice_Picker
	min_val:     f32,
	max_val:     f32,
	gap:         f32,      // logical dp gap (0 = theme default)
	weight:      f32,      // flex grow weight when > 0
	disabled:    bool,
}

// A2UI_Action is emitted when a user interacts with an A2UI component.
A2UI_Action :: struct {
	surface_id:   string,
	component_id: string,
	action:       string,
}

// A2UI_Custom_Proc renders a `.Custom` component (`comp.secondary` names the
// custom catalog type, e.g. `"DiffReview"`, `"ResultGrid"`).
A2UI_Custom_Proc :: #type proc(ctx: ^ui.Context, surface: ^A2UI_Surface, comp: ^A2UI_Component, user: rawptr)

// A2UI_Render_Opts configures optional custom component rendering.
A2UI_Render_Opts :: struct {
	on_custom: A2UI_Custom_Proc,
	user:      rawptr,
}

// A2UI_Surface holds a declarative component table, reactive data model,
// managed text-input states, and actions emitted during the current frame.
A2UI_Surface :: struct {
	id:              string,
	root_id:         string,
	components:      [dynamic]A2UI_Component,
	data:            map[string]A2UI_Value,
	owned_strings:   [dynamic]string,
	inputs:          map[string]Text_Input_State,
	pending_actions: [dynamic]A2UI_Action,
}

// a2ui_surface_init initializes `s` with a surface id and root component id.
a2ui_surface_init :: proc(s: ^A2UI_Surface, id: string, root_id := "root") {
	s.id = id
	s.root_id = root_id
}

// a2ui_surface_destroy releases all dynamic memory owned by `s`.
a2ui_surface_destroy :: proc(s: ^A2UI_Surface) {
	if s == nil { return }
	for _, &inp in s.inputs {
		text_input_state_destroy(&inp)
	}
	delete(s.inputs)
	delete(s.data)
	for str in s.owned_strings {
		delete(str)
	}
	delete(s.owned_strings)
	for c in s.components {
		delete(c.children)
		delete(c.options)
	}
	delete(s.components)
	delete(s.pending_actions)
	s^ = {}
}

// a2ui_upsert_component inserts or replaces a component by `comp.id`.
// Clones `children` and `options` slice headers so callers may pass stack-local
// arrays safely.
a2ui_upsert_component :: proc(s: ^A2UI_Surface, comp: A2UI_Component) {
	c := comp
	if len(comp.children) > 0 {
		ch := make([]string, len(comp.children))
		copy(ch, comp.children)
		c.children = ch
	} else {
		c.children = nil
	}
	if len(comp.options) > 0 {
		op := make([]string, len(comp.options))
		copy(op, comp.options)
		c.options = op
	} else {
		c.options = nil
	}
	for &existing in s.components {
		if existing.id == c.id {
			delete(existing.children)
			delete(existing.options)
			existing = c
			return
		}
	}
	append(&s.components, c)
}

// a2ui_set_data updates a key in the surface's reactive data model.
// String values are cloned so callers need not keep source buffers alive.
a2ui_set_data :: proc(s: ^A2UI_Surface, key: string, val: A2UI_Value) {
	k := key
	if _, exists := s.data[key]; !exists {
		k = strings.clone(key)
		append(&s.owned_strings, k)
	}
	if str, is_str := val.(string); is_str {
		owned := strings.clone(str)
		append(&s.owned_strings, owned)
		s.data[k] = owned
		if inp, has_inp := &s.inputs[k]; has_inp {
			clear(&inp.text)
			append(&inp.text, ..transmute([]u8)owned)
			inp.anchor = i32(len(inp.text))
			inp.head = inp.anchor
		}
	} else {
		s.data[k] = val
	}
}

// a2ui_get_string returns the string stored at `key`, or `fallback` if absent.
a2ui_get_string :: proc(s: ^A2UI_Surface, key: string, fallback := "") -> string {
	if val, ok := s.data[key]; ok {
		switch v in val {
		case string: return v
		case bool:   return v ? "true" : "false"
		case i64:    return fallback
		case f64:    return fallback
		}
	}
	return fallback
}

// a2ui_get_bool returns the bool stored at `key`, or `fallback` if absent.
a2ui_get_bool :: proc(s: ^A2UI_Surface, key: string, fallback := false) -> bool {
	if val, ok := s.data[key]; ok {
		if b, is_b := val.(bool); is_b { return b }
	}
	return fallback
}

// a2ui_get_i64 returns the i64 stored at `key`, or `fallback` if absent.
a2ui_get_i64 :: proc(s: ^A2UI_Surface, key: string, fallback: i64 = 0) -> i64 {
	if val, ok := s.data[key]; ok {
		switch v in val {
		case i64:    return v
		case f64:    return i64(v)
		case bool:   return v ? 1 : 0
		case string: return fallback
		}
	}
	return fallback
}

// a2ui_get_f64 returns the f64 stored at `key`, or `fallback` if absent.
a2ui_get_f64 :: proc(s: ^A2UI_Surface, key: string, fallback: f64 = 0) -> f64 {
	if val, ok := s.data[key]; ok {
		switch v in val {
		case f64:    return v
		case i64:    return f64(v)
		case bool:   return v ? 1 : 0
		case string: return fallback
		}
	}
	return fallback
}

// a2ui_apply_data_json merges a JSON object (`dataModelUpdate.contents`) into
// `s.data`. Returns true when valid JSON object was parsed.
a2ui_apply_data_json :: proc(s: ^A2UI_Surface, data_json: []u8) -> bool {
	val, err := json.parse(data_json)
	if err != .None { return false }
	defer json.destroy_value(val)
	obj, ok := val.(json.Object)
	if !ok { return false }
	for k, v in obj {
		switch x in v {
		case json.String:  a2ui_set_data(s, k, string(x))
		case json.Boolean: a2ui_set_data(s, k, bool(x))
		case json.Integer: a2ui_set_data(s, k, i64(x))
		case json.Float:   a2ui_set_data(s, k, f64(x))
		case json.Null, json.Array, json.Object:
		}
	}
	return true
}

@(private = "file")
a2ui_find :: proc(s: ^A2UI_Surface, id: string) -> ^A2UI_Component {
	for &c in s.components {
		if c.id == id { return &c }
	}
	return nil
}

@(private = "file")
a2ui_render_node :: proc(
	ctx: ^ui.Context,
	surface_key: u64,
	s: ^A2UI_Surface,
	comp_id: string,
	opts: ^A2UI_Render_Opts,
	depth: int,
) {
	if depth > 32 { return }
	comp := a2ui_find(s, comp_id)
	if comp == nil { return }

	theme := current_theme_ptr(ctx)
	ckey := ui.key_from(surface_key, comp.id)
	gap := comp.gap > 0 ? ui.dp(ctx, comp.gap) : ui.dp(ctx, theme.spacing.s)

	if comp.disabled {
		ui.push_disabled(ctx, true)
	}
	defer if comp.disabled {
		ui.pop_disabled(ctx)
	}

	switch comp.kind {
	case .Column:
		w := comp.weight > 0 ? ui.sizing_fill(comp.weight) : ui.sizing_fill(1)
		if ui.column_scope(ctx, ui.Options{key = ckey, width = w, gap = gap}) {
			for cid in comp.children {
				a2ui_render_node(ctx, surface_key, s, cid, opts, depth + 1)
			}
		}

	case .Row:
		w := comp.weight > 0 ? ui.sizing_fill(comp.weight) : ui.sizing_fill(1)
		if ui.row_scope(ctx, ui.Options{key = ckey, width = w, gap = gap, cross = .Center}) {
			for cid in comp.children {
				a2ui_render_node(ctx, surface_key, s, cid, opts, depth + 1)
			}
		}

	case .Card:
		csty := card_style_default(ctx)
		if comp.gap > 0 { csty.gap = gap }
		if card_scope(ctx, ckey, csty) {
			for cid in comp.children {
				a2ui_render_node(ctx, surface_key, s, cid, opts, depth + 1)
			}
		}

	case .Divider:
		divider(ctx)

	case .Text:
		txt := comp.text
		if len(comp.bind_key) > 0 {
			if val, ok := s.data[comp.bind_key]; ok {
				num_buf: [64]u8
				switch v in val {
				case string: txt = v
				case bool:   txt = v ? "true" : "false"
				case i64:    txt = fmt.bprintf(num_buf[:], "%d", v)
				case f64:    txt = fmt.bprintf(num_buf[:], "%.2f", v)
				}
			}
		}
		font := theme.fonts.body
		fs := ui.dp(ctx, theme.text.body)
		col := theme.colors.on_surface
		switch comp.text_role {
		case .Body:
		case .Title:
			fs = ui.dp(ctx, theme.text.title)
		case .Small:
			fs = ui.dp(ctx, theme.text.small)
			col = theme.colors.on_surface_dim
		case .Caption:
			fs = ui.dp(ctx, theme.text.caption)
			col = theme.colors.on_surface_dim
		case .Mono:
			if theme.fonts.mono != 0 { font = theme.fonts.mono }
			fs = ui.dp(ctx, theme.text.small)
		}
		ui.label(ctx, txt, ui.Options{text_color = col, font = font, font_size = fs, wrap = .Word})

	case .Badge:
		txt := len(comp.bind_key) > 0 ? a2ui_get_string(s, comp.bind_key, comp.text) : comp.text
		badge(ctx, txt, comp.tone)

	case .Kv_Row:
		val_str := len(comp.bind_key) > 0 ? a2ui_get_string(s, comp.bind_key, comp.secondary) : comp.secondary
		kv_row(ctx, ckey, comp.text, val_str)

	case .Progress:
		frac := f32(a2ui_get_f64(s, comp.bind_key, f64(comp.min_val)))
		progress(ctx, ckey, clamp(frac, 0, 1))

	case .Button:
		bsty := button_style_default(ctx)
		switch comp.tone {
		case .Neutral:
		case .Accent:
			bsty.bg = theme.colors.accent
			bsty.bg_hover = with_alpha(theme.colors.accent, 220)
			bsty.bg_active = with_alpha(theme.colors.accent, 190)
			bsty.text = theme.colors.on_accent
			bsty.border = theme.colors.accent
		case .Ok:
			bsty.bg = with_alpha(theme.colors.ok, 44)
			bsty.bg_hover = with_alpha(theme.colors.ok, 76)
			bsty.bg_active = with_alpha(theme.colors.ok, 100)
			bsty.text = theme.colors.ok
			bsty.border = with_alpha(theme.colors.ok, 128)
		case .Warn:
			bsty.bg = with_alpha(theme.colors.warn, 44)
			bsty.bg_hover = with_alpha(theme.colors.warn, 76)
			bsty.bg_active = with_alpha(theme.colors.warn, 100)
			bsty.text = theme.colors.warn
			bsty.border = with_alpha(theme.colors.warn, 128)
		case .Error:
			bsty.bg = with_alpha(theme.colors.error, 44)
			bsty.bg_hover = with_alpha(theme.colors.error, 76)
			bsty.bg_active = with_alpha(theme.colors.error, 100)
			bsty.text = theme.colors.error
			bsty.border = with_alpha(theme.colors.error, 128)
		case .Info:
			bsty.bg = with_alpha(theme.colors.info, 44)
			bsty.bg_hover = with_alpha(theme.colors.info, 76)
			bsty.bg_active = with_alpha(theme.colors.info, 100)
			bsty.text = theme.colors.info
			bsty.border = with_alpha(theme.colors.info, 128)
		}
		if button(ctx, ckey, comp.text, style = bsty) {
			append(&s.pending_actions, A2UI_Action{
				surface_id   = s.id,
				component_id = comp.id,
				action       = len(comp.action) > 0 ? comp.action : comp.id,
			})
		}

	case .Text_Field:
		bkey := len(comp.bind_key) > 0 ? comp.bind_key : comp.id
		if _, has := s.inputs[bkey]; !has {
			k := strings.clone(bkey)
			append(&s.owned_strings, k)
			init_st: Text_Input_State
			if init_val := a2ui_get_string(s, bkey, ""); len(init_val) > 0 {
				append(&init_st.text, ..transmute([]u8)init_val)
				init_st.anchor = i32(len(init_st.text))
				init_st.head = init_st.anchor
			}
			s.inputs[k] = init_st
		}
		inp := &s.inputs[bkey]
		res := text_input(ctx, ckey, ui.Options{width = ui.sizing_fill(1)}, Text_Input_Opts{placeholder = comp.secondary}, inp)
		if res.changed {
			a2ui_set_data(s, bkey, string(inp.text[:]))
		}
		if res.committed && len(comp.action) > 0 {
			append(&s.pending_actions, A2UI_Action{
				surface_id   = s.id,
				component_id = comp.id,
				action       = comp.action,
			})
		}

	case .Toggle:
		bkey := len(comp.bind_key) > 0 ? comp.bind_key : comp.id
		val := a2ui_get_bool(s, bkey, false)
		if toggle(ctx, ckey, comp.text, &val) {
			a2ui_set_data(s, bkey, val)
			if len(comp.action) > 0 {
				append(&s.pending_actions, A2UI_Action{
					surface_id   = s.id,
					component_id = comp.id,
					action       = comp.action,
				})
			}
		}

	case .Choice_Picker:
		bkey := len(comp.bind_key) > 0 ? comp.bind_key : comp.id
		sel := i32(a2ui_get_i64(s, bkey, 0))
		items_buf: [16]Segmented_Item
		n := min(len(comp.options), len(items_buf))
		for i in 0 ..< n {
			items_buf[i] = Segmented_Item{label = comp.options[i]}
		}
		if segmented_control(ctx, ckey, items_buf[:n], &sel) {
			a2ui_set_data(s, bkey, i64(sel))
			if len(comp.action) > 0 {
				append(&s.pending_actions, A2UI_Action{
					surface_id   = s.id,
					component_id = comp.id,
					action       = comp.action,
				})
			}
		}

	case .Slider:
		bkey := len(comp.bind_key) > 0 ? comp.bind_key : comp.id
		val := f32(a2ui_get_f64(s, bkey, f64(comp.min_val)))
		lo := comp.min_val
		hi := comp.max_val > comp.min_val ? comp.max_val : 100
		if slider(ctx, ckey, &val, Slider_Opts{min = lo, max = hi}) {
			a2ui_set_data(s, bkey, f64(val))
		}

	case .Custom:
		if opts.on_custom != nil {
			opts.on_custom(ctx, s, comp, opts.user)
		}
	}
}

// a2ui_surface renders `s` starting at `s.root_id` and returns any actions
// emitted by user interactions during this frame.
a2ui_surface :: proc(
	ctx: ^ui.Context,
	key: u64,
	s: ^A2UI_Surface,
	opts: A2UI_Render_Opts = {},
) -> []A2UI_Action {
	assert(key != 0, "a2ui_surface requires a key")
	assert(s != nil, "a2ui_surface requires a surface")
	local_opts := opts
	clear(&s.pending_actions)
	a2ui_render_node(ctx, key, s, s.root_id, &local_opts, 0)
	return s.pending_actions[:]
}
