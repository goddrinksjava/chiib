package i18n

// Fluent (`.ftl`) message catalog parser, evaluator, BCP-47 fallback resolver,
// and semantic `<tag>...</tag>` rich-text span parser.

import "core:fmt"
import "core:mem"
import "core:strconv"
import "core:strings"
import plat "chiib:platform"

// Arg_Value is a typed placeholder value passed to `t` / `t_spans`.
Arg_Value :: union {
	string,
	i64,
	f64,
}

// Arg binds a named Fluent variable (`$name`) to an `Arg_Value`.
Arg :: struct {
	name:  string,
	value: Arg_Value,
}

// Span is one contiguous piece of text returned by `t_spans` / `parse_spans`.
// `tag` is `""` for plain text or the semantic tag name (e.g. `"terms"`,
// `"em"`, `"accent"`) for styled/interactive segments.
Span :: struct {
	text: string,
	tag:  string,
}

@(private = "file")
Catalog :: struct {
	messages: map[string]string,
	terms:    map[string]string,
}

// Bundle owns loaded Fluent (`.ftl`) catalogs per locale, the active locale
// (defaulting to `platform.system_locale()`), and the fallback locale.
Bundle :: struct {
	allocator:      mem.Allocator,
	active_locale:  string,
	default_locale: string,
	catalogs:       map[string]^Catalog,
}

// bundle_init initializes `b` with `default_locale` and sets `active_locale`
// from `platform.system_locale()`. Release with `bundle_destroy`.
bundle_init :: proc(b: ^Bundle, default_locale := "en", allocator := context.allocator) {
	if b == nil { return }
	b^ = {}
	b.allocator = allocator
	b.default_locale = plat.normalize_locale(default_locale, allocator)
	b.active_locale = plat.system_locale(allocator)
	b.catalogs = make(map[string]^Catalog, 4, allocator)
}

// bundle_destroy frees all loaded catalogs and locale strings in `b`.
bundle_destroy :: proc(b: ^Bundle) {
	if b == nil { return }
	al := b.allocator.procedure != nil ? b.allocator : context.allocator
	for loc, cat in b.catalogs {
		if cat != nil {
			for k, v in cat.messages { delete(k, al); delete(v, al) }
			delete(cat.messages)
			for k, v in cat.terms { delete(k, al); delete(v, al) }
			delete(cat.terms)
			free(cat, al)
		}
		delete(loc, al)
	}
	delete(b.catalogs)
	delete(b.active_locale, al)
	delete(b.default_locale, al)
	b^ = {}
}

// bundle_set_locale overrides the active BCP-47 locale (e.g. `"es-MX"`).
bundle_set_locale :: proc(b: ^Bundle, locale: string) {
	if b == nil { return }
	al := b.allocator.procedure != nil ? b.allocator : context.allocator
	delete(b.active_locale, al)
	b.active_locale = plat.normalize_locale(locale, al)
}

// bundle_locale returns the active BCP-47 locale tag.
bundle_locale :: proc(b: ^Bundle) -> string {
	if b == nil || len(b.active_locale) == 0 { return "en" }
	return b.active_locale
}

// bundle_is_rtl reports whether `b`'s active locale is right-to-left.
bundle_is_rtl :: proc(b: ^Bundle) -> bool {
	return is_rtl(bundle_locale(b))
}

@(private = "file")
get_or_create_catalog :: proc(b: ^Bundle, locale: string) -> ^Catalog {
	al := b.allocator
	norm := plat.normalize_locale(locale, context.temp_allocator)
	if cat, ok := b.catalogs[norm]; ok { return cat }
	cat := new(Catalog, al)
	cat.messages = make(map[string]string, 16, al)
	cat.terms = make(map[string]string, 4, al)
	b.catalogs[strings.clone(norm, al)] = cat
	return cat
}

@(private = "file")
is_ftl_ident_char :: proc(c: u8) -> bool {
	return (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
	       (c >= '0' && c <= '9') || c == '-' || c == '_'
}

// bundle_add_ftl parses Fluent (`.ftl`) `source` and merges its messages and
// terms (`-id = ...`) into `b` under `locale`.
bundle_add_ftl :: proc(b: ^Bundle, locale: string, source: string) -> bool {
	if b == nil { return false }
	al := b.allocator
	cat := get_or_create_catalog(b, locale)

	lines := strings.split_lines(source, context.temp_allocator)
	i := 0
	for i < len(lines) {
		raw := lines[i]
		trimmed := strings.trim_left_space(raw)
		if len(trimmed) == 0 || trimmed[0] == '#' {
			i += 1
			continue
		}
		// Must start at column 0 with identifier or `-term`.
		if raw[0] == ' ' || raw[0] == '\t' {
			i += 1
			continue
		}
		eq := strings.index_byte(raw, '=')
		if eq <= 0 {
			i += 1
			continue
		}
		key := strings.trim_space(raw[:eq])
		if len(key) == 0 {
			i += 1
			continue
		}
		is_term := key[0] == '-'
		val_b := strings.builder_make(context.temp_allocator)
		first_val := strings.trim_left_space(raw[eq + 1:])
		brace_depth := 0
		for k in 0 ..< len(first_val) {
			if first_val[k] == '{' { brace_depth += 1 }
			else if first_val[k] == '}' && brace_depth > 0 { brace_depth -= 1 }
		}
		if len(first_val) > 0 {
			strings.write_string(&val_b, first_val)
		}
		i += 1
		// Collect indented continuation lines (and any lines while inside open `{ ... }`).
		for i < len(lines) {
			next := lines[i]
			if len(next) == 0 {
				if brace_depth > 0 || (i + 1 < len(lines) && len(lines[i + 1]) > 0 && (lines[i + 1][0] == ' ' || lines[i + 1][0] == '\t')) {
					strings.write_byte(&val_b, '\n')
					i += 1
					continue
				}
				break
			}
			if brace_depth == 0 && next[0] != ' ' && next[0] != '\t' { break }
			if strings.builder_len(val_b) > 0 {
				strings.write_byte(&val_b, '\n')
			}
			trimmed_next := strings.trim_left_space(next)
			for k in 0 ..< len(trimmed_next) {
				if trimmed_next[k] == '{' { brace_depth += 1 }
				else if trimmed_next[k] == '}' && brace_depth > 0 { brace_depth -= 1 }
			}
			strings.write_string(&val_b, trimmed_next)
			i += 1
		}

		val_str := strings.trim_right_space(strings.to_string(val_b))
		target := is_term ? &cat.terms : &cat.messages
		if existing, ok := target[key]; ok {
			delete(existing, al)
			target[key] = strings.clone(val_str, al)
		} else {
			target[strings.clone(key, al)] = strings.clone(val_str, al)
		}
	}
	return true
}

@(private = "file")
lookup_entry :: proc(b: ^Bundle, key: string, is_term: bool) -> (val: string, resolved_locale: string, ok: bool) {
	if b == nil { return "", "", false }
	// 1. Exact active locale (e.g. "es-MX")
	loc := bundle_locale(b)
	if cat, has := b.catalogs[loc]; has {
		m := is_term ? cat.terms : cat.messages
		if v, found := m[key]; found { return v, loc, true }
	}
	// 2. Base language fallback (e.g. "es-MX" -> "es")
	if dash := strings.index_byte(loc, '-'); dash > 0 {
		base := loc[:dash]
		if cat, has := b.catalogs[base]; has {
			m := is_term ? cat.terms : cat.messages
			if v, found := m[key]; found { return v, base, true }
		}
	}
	// 3. Bundle default locale (e.g. "en")
	if cat, has := b.catalogs[b.default_locale]; has {
		m := is_term ? cat.terms : cat.messages
		if v, found := m[key]; found { return v, b.default_locale, true }
	}
	return "", "", false
}

@(private = "file")
find_arg :: proc(args: []Arg, name: string) -> (Arg_Value, bool) {
	for a in args {
		if a.name == name { return a.value, true }
	}
	return nil, false
}

@(private = "file")
eval_selector :: proc(b: ^Bundle, locale: string, expr: string, args: []Arg, depth: int, out: ^strings.Builder) {
	arrow := strings.index(expr, "->")
	if arrow < 0 { return }
	sel_raw := strings.trim_space(expr[:arrow])
	body := expr[arrow + 2:]

	// Resolve selector value (string match and optional numeric plural category).
	sel_str := ""
	has_num := false
	sel_num: i64 = 0
	if len(sel_raw) > 1 && sel_raw[0] == '$' {
		if av, ok := find_arg(args, sel_raw[1:]); ok {
			switch v in av {
			case string: sel_str = v
			case i64:    sel_num = v; has_num = true; sel_str = fmt.tprintf("%d", v)
			case f64:    sel_num = i64(v); has_num = true; sel_str = fmt.tprintf("%v", v)
			}
		}
	}
	plural_key := has_num ? plural_category_name(plural_category(locale, sel_num)) : ""

	// Parse `[key] value` and `*[default] value` variants.
	best_exact := ""
	has_exact := false
	best_plural := ""
	has_plural := false
	best_default := ""
	has_default := false

	lines := strings.split_lines(body, context.temp_allocator)
	for raw_l in lines {
		l := strings.trim_space(raw_l)
		if len(l) == 0 { continue }
		is_def := false
		if l[0] == '*' {
			is_def = true
			l = strings.trim_left_space(l[1:])
		}
		if len(l) == 0 || l[0] != '[' { continue }
		rb := strings.index_byte(l, ']')
		if rb < 0 { continue }
		vkey := strings.trim_space(l[1:rb])
		vval := strings.trim_space(l[rb + 1:])
		if is_def {
			best_default = vval
			has_default = true
		}
		if len(sel_str) > 0 && vkey == sel_str {
			best_exact = vval
			has_exact = true
		}
		if len(plural_key) > 0 && vkey == plural_key {
			best_plural = vval
			has_plural = true
		}
	}

	chosen := ""
	if has_exact {
		chosen = best_exact
	} else if has_plural {
		chosen = best_plural
	} else if has_default {
		chosen = best_default
	}
	if len(chosen) > 0 {
		eval_pattern(b, locale, chosen, args, depth + 1, out)
	}
}

@(private = "file")
find_matching_brace :: proc(s: string, open_idx: int) -> int {
	depth := 0
	for i := open_idx; i < len(s); i += 1 {
		if s[i] == '{' {
			depth += 1
		} else if s[i] == '}' {
			depth -= 1
			if depth == 0 { return i }
		}
	}
	return -1
}

@(private = "file")
eval_pattern :: proc(b: ^Bundle, locale: string, pattern: string, args: []Arg, depth: int, out: ^strings.Builder) {
	if depth > 8 { return }
	i := 0
	for i < len(pattern) {
		if pattern[i] == '{' {
			close_idx := find_matching_brace(pattern, i)
			if close_idx > i {
				inner := strings.trim_space(pattern[i + 1 : close_idx])
				if strings.contains(inner, "->") {
					eval_selector(b, locale, inner, args, depth, out)
				} else if len(inner) > 1 && inner[0] == '$' {
					if av, ok := find_arg(args, inner[1:]); ok {
						switch v in av {
						case string: strings.write_string(out, v)
						case i64:    strings.write_string(out, format_int(locale, v, context.temp_allocator))
						case f64:    strings.write_string(out, format_decimal(locale, v, -1, context.temp_allocator))
						}
					} else {
						strings.write_string(out, pattern[i : close_idx + 1])
					}
				} else if len(inner) > 1 && inner[0] == '-' {
					if tv, tloc, tok := lookup_entry(b, inner, true); tok {
						eval_pattern(b, tloc, tv, args, depth + 1, out)
					}
				} else if len(inner) >= 2 && inner[0] == '"' && inner[len(inner) - 1] == '"' {
					strings.write_string(out, inner[1 : len(inner) - 1])
				}
				i = close_idx + 1
				continue
			}
		}
		strings.write_byte(out, pattern[i])
		i += 1
	}
}

// t translates `key` using `b`'s active locale (with BCP-47 fallback to
// `default_locale`), substituting `args` and evaluating Fluent selectors/terms.
// Returns `key` if not found in any catalog.
t :: proc(b: ^Bundle, key: string, args: []Arg = nil, allocator := context.temp_allocator) -> string {
	val, _, ok := lookup_entry(b, key, false)
	if !ok {
		return strings.clone(key, allocator)
	}
	out := strings.builder_make(allocator)
	eval_pattern(b, bundle_locale(b), val, args, 0, &out)
	return strings.to_string(out)
}

// parse_spans splits `text` containing semantic `<tag>...</tag>` markers into
// a flat `[]Span` slice (`tag == ""` for plain text). Unclosed or unknown
// angle brackets degrade safely to plain text.
parse_spans :: proc(text: string, allocator := context.temp_allocator) -> []Span {
	if len(text) == 0 { return nil }
	out := make([dynamic]Span, 0, 4, allocator)
	i := 0
	plain_start := 0

	flush_plain :: proc(out: ^[dynamic]Span, text: string, start, end: int, al: mem.Allocator) {
		if end > start {
			append(out, Span{text = strings.clone(text[start:end], al)})
		}
	}

	for i < len(text) {
		if text[i] == '<' {
			gt := strings.index_byte(text[i:], '>')
			if gt > 1 {
				tag := text[i + 1 : i + gt]
				valid_tag := true
				for k in 0 ..< len(tag) {
					if !is_ftl_ident_char(tag[k]) { valid_tag = false; break }
				}
				if valid_tag {
					close_tok := fmt.tprintf("</%s>", tag)
					after_open := i + gt + 1
					if close_rel := strings.index(text[after_open:], close_tok); close_rel >= 0 {
						flush_plain(&out, text, plain_start, i, allocator)
						inner := text[after_open : after_open + close_rel]
						append(&out, Span{
							text = strings.clone(inner, allocator),
							tag  = strings.clone(tag, allocator),
						})
						i = after_open + close_rel + len(close_tok)
						plain_start = i
						continue
					}
				}
			}
		}
		i += 1
	}
	flush_plain(&out, text, plain_start, len(text), allocator)
	return out[:]
}

// spans_destroy frees all strings and the slice returned by `parse_spans` / `t_spans`.
spans_destroy :: proc(spans: ^[]Span, allocator := context.allocator) {
	if spans == nil { return }
	for s in spans^ {
		delete(s.text, allocator)
		delete(s.tag, allocator)
	}
	delete(spans^, allocator)
	spans^ = nil
}

// t_spans translates `key` with `args` and parses semantic `<tag>...</tag>`
// markers into a flat `[]Span` slice for rich-text UI rendering.
t_spans :: proc(b: ^Bundle, key: string, args: []Arg = nil, allocator := context.temp_allocator) -> []Span {
	rendered := t(b, key, args, context.temp_allocator)
	return parse_spans(rendered, allocator)
}
