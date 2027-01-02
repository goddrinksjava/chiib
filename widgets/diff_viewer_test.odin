package widgets

import "core:testing"
import ui "chiib:ui"

@(test)
test_diff_viewer_compute_and_modes :: proc(t: ^testing.T) {
	old_sql := "CREATE PROCEDURE dbo.sp_test\nAS\nBEGIN\n    SELECT 1;\n    SELECT 2;\nEND"
	new_sql := "CREATE PROCEDURE dbo.sp_test\nAS\nBEGIN\n    SET NOCOUNT ON;\n    SELECT 1;\n    SELECT 3;\nEND"

	st: Diff_Viewer_State
	diff_viewer_state_init(&st, .Side_By_Side)
	defer diff_viewer_state_destroy(&st)

	diff_viewer_set_texts(&st, old_sql, new_sql)
	testing.expect_value(t, st.stats.added, i32(2))
	testing.expect_value(t, st.stats.removed, i32(1))
	testing.expect_value(t, st.stats.hunks, i32(2))
	testing.expect(t, len(st.unified_rows) == 8, "expected 8 unified rows")
	testing.expect(t, len(st.split_rows) == 7, "expected 7 side-by-side rows (1 replacement paired)")

	// Render both Unified and Side_By_Side headlessly with an external span provider.
	ctx := wctx()
	defer ui.destroy_context(&ctx)

	provider :: proc(line: string, out: []Syntax_Span, user: rawptr) -> int {
		_ = user
		if len(line) >= 6 && len(out) > 0 {
			out[0] = Syntax_Span{start = 0, end = 6, role = .Keyword}
			return 1
		}
		return 0
	}

	now: i64 = 0
	for mode in ([2]Diff_Mode{.Side_By_Side, .Unified}) {
		st.mode = mode
		ui.begin_frame(&ctx, {900, 500}, 1, now)
		ui.column(&ctx, ui.Options{width = ui.sizing_fixed(900), height = ui.sizing_fixed(500)})
		_ = diff_viewer(&ctx, u64(0xD1FF01), &st, {
			tokenizer   = provider,
			show_header = true,
		})
		ui.end(&ctx)
		_ = ui.end_frame(&ctx)
		now += 16
	}
}
