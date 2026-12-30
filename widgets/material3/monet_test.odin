package material3

import "core:testing"
import ui "chiib:ui"

@(test)
test_monet_scheme_mapping :: proc(t: ^testing.T) {
	colors: [49]ui.Packed_Color
	for i in 0 ..< 49 {
		colors[i] = ui.Packed_Color(0xFF000000 | u32(i))
	}
	s := monet_scheme(colors)
	testing.expect_value(t, s.primary, ui.Packed_Color(0xFF000000))
	testing.expect_value(t, s.surface_container_highest, ui.Packed_Color(0xFF000000 | u32(48)))
}
