package icons

import "core:reflect"
import "core:strings"

// by_name looks up a compiled-in Lucide `Icon` by kebab-case or snake_case
// name (e.g. `"search"`, `"trash-2"`, `"chevron_right"`, `"Settings"`).
by_name :: proc(name: string) -> (Icon, bool) {
	if len(name) == 0 { return .None, false }
	norm := strings.to_lower(strings.trim_space(name), context.temp_allocator)
	norm, _ = strings.replace_all(norm, "-", "_", context.temp_allocator)
	names := reflect.enum_field_names(Icon)
	for field_name, idx in names {
		if idx == 0 { continue } // skip .None
		if strings.to_lower(field_name, context.temp_allocator) == norm {
			return Icon(idx), true
		}
	}
	return .None, false
}
