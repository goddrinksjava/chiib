package widgets

// Theme-aware syntax-highlighting bridge for `Editor` and `Diff_Viewer`.
//
// `chiib` contains no language grammars or tokenizers: callers supply a
// `Line_Tokenizer` that emits `Syntax_Span` slices tagged with semantic
// `Syntax_Role` values, which resolve automatically against the active
// `Theme.syntax` palette.

import buf "chiib:buffer"
import ui "chiib:ui"

// Syntax_Role selects a semantic color from `Theme.syntax`.
Syntax_Role :: enum u8 {
	Plain = 0,
	Keyword,
	String,
	Number,
	Constant,
	Comment,
	Function,
	Type_Name,
	Operator,
	Punctuation,
	Key,
}

// Syntax_Span describes one colored byte slice `[start, end)` within a line.
// When `color == 0`, `role` is resolved against the active theme's `Syntax`
// palette.
Syntax_Span :: struct {
	start: i32,
	end:   i32,
	role:  Syntax_Role,
	color: ui.Packed_Color,
}

// Line_Tokenizer writes non-overlapping ascending spans for `line` into `out`
// and returns the count written.
Line_Tokenizer :: #type proc(line: string, out: []Syntax_Span, user: rawptr) -> int

// syntax_role_color resolves `role` against `theme.syntax` (falling back to
// `theme.colors.on_surface` for `.Plain`).
syntax_role_color :: proc(theme: ^Theme, role: Syntax_Role) -> ui.Packed_Color {
	s := theme.syntax
	switch role {
	case .Plain:       return theme.colors.on_surface
	case .Keyword:     return s.keyword
	case .String:      return s.string
	case .Number:      return s.number
	case .Constant:    return s.constant
	case .Comment:     return s.comment
	case .Function:    return s.function
	case .Type_Name:   return s.type_name
	case .Operator:    return s.operator
	case .Punctuation: return s.punctuation
	case .Key:         return s.key
	}
	return theme.colors.on_surface
}

// editor_sync_syntax runs `tokenizer` over `st.doc` whenever the document
// version changes (or `force` is true, e.g. after switching themes) and
// populates `st.highlights` using the active theme's `Syntax` palette.
editor_sync_syntax :: proc(
	ctx: ^ui.Context,
	st: ^Editor_State,
	tokenizer: Line_Tokenizer,
	user: rawptr = nil,
	force := false,
) {
	if st == nil || tokenizer == nil { return }
	ver := buf.document_version(&st.doc)
	if !force && st.highlights_version == ver && len(st.highlights) > 0 {
		return
	}
	theme := current_theme_ptr(ctx)
	doc_len := i32(buf.document_len(&st.doc))
	if doc_len == 0 {
		editor_set_highlights(st, nil)
		return
	}

	full := buf.document_text(&st.doc)
	defer delete(full)

	ranges: [dynamic]Editor_Highlight
	defer delete(ranges)
	spans: [128]Syntax_Span

	line_start: i32 = 0
	for line_start <= doc_len {
		line_end := line_start
		for line_end < doc_len && full[line_end] != '\n' {
			line_end += 1
		}
		line := full[line_start:line_end]
		if len(line) > 0 {
			n := tokenizer(line, spans[:], user)
			if n > len(spans) { n = len(spans) }
			prev_end := line_start
			for s in spans[:n] {
				lo := line_start + s.start
				hi := line_start + s.end
				if lo < prev_end { lo = prev_end }
				if hi > line_end { hi = line_end }
				if hi <= lo { continue }
				col := s.color != 0 ? s.color : syntax_role_color(theme, s.role)
				append(&ranges, Editor_Highlight{lo = lo, hi = hi, color = col})
				prev_end = hi
			}
		}
		if line_end >= doc_len { break }
		line_start = line_end + 1
	}

	editor_set_highlights(st, ranges[:])
}
