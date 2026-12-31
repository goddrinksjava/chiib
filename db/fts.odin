package db

import "core:strings"
import "core:unicode"

// fts_escape converts arbitrary user search text into a safe FTS5 MATCH
// expression. Tokens are split on whitespace and FTS5 punctuation/operators,
// quoted to prevent syntax errors (including reserved words like AND/OR/NOT),
// and optionally suffixed with `*` when `prefix` is true for search-as-you-type.
// Returns `""` when `input` contains no searchable tokens.
fts_escape :: proc(input: string, prefix := true, allocator := context.temp_allocator) -> string {
	if len(input) == 0 { return "" }
	b := strings.builder_make(allocator)
	in_tok := false
	tok_count := 0
	for r in input {
		is_tok := unicode.is_letter(r) || unicode.is_digit(r) || r == '_'
		if is_tok {
			if !in_tok {
				if tok_count > 0 {
					strings.write_byte(&b, ' ')
				}
				strings.write_byte(&b, '"')
				in_tok = true
				tok_count += 1
			}
			strings.write_rune(&b, r)
		} else if in_tok {
			strings.write_byte(&b, '"')
			if prefix {
				strings.write_byte(&b, '*')
			}
			in_tok = false
		}
	}
	if in_tok {
		strings.write_byte(&b, '"')
		if prefix {
			strings.write_byte(&b, '*')
		}
	}
	return strings.to_string(b)
}
