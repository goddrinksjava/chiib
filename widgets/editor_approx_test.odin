package widgets

import "core:testing"
import t "chiib:text"
import ui "chiib:ui"

ui_text_abs :: proc(v: f32) -> f32 { return v < 0 ? -v : v }

ed_approx_ctx :: proc() -> ui.Context {
	return ui.Context{measure_proc = mock_measure, measure_font_size = 16, scale = 1, motion_scale = 1}
}

// --- editor approximate wrap fast path ---

