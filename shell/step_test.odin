#+build linux:default
package shell

import "core:testing"
import ui "chiib:ui"
import vk_backend "chiib:backends/vulkan"
import plat "chiib:platform"

Step_Test_State :: struct {
	builds:  int,
	wake_at: i64,
}

step_test_build :: proc(s: ^Shell, key: Window_Key, ctx: ^ui.Context, state: rawptr) {
	_ = s
	_ = key
	st := cast(^Step_Test_State)state
	if st != nil {
		st.builds += 1
		if st.wake_at > 0 {
			ui.wake(ctx, st.wake_at)
			st.wake_at = 0
		}
	}
	ui.row(ctx, ui.Options{width = ui.sizing_fixed(64), height = ui.sizing_fixed(48)})
	ui.box(ctx, ui.Options{key = 0x57E90001, width = ui.sizing_fixed(32), height = ui.sizing_fixed(32), bg = ui.rgb(80, 120, 200)})
	ui.end(ctx)
}

step_test_cleanup :: proc(s: ^Shell) {
	for e in s.windows {
		if e == nil { continue }
		ui.destroy_context(&e.ctx)
		delete(e.clip_pushed)
		delete(e.primary_pushed)
		delete(e.subsurfaces)
		delete(e.hole_scratch)
		delete(e.sync_ids)
		free(e, s.allocator)
	}
	delete(s.windows)
	s.windows = {}
}

@(test)
test_shell_step_window_state_machine_and_reattach :: proc(t: ^testing.T) {
	s: Shell
	s.allocator = context.allocator
	s.windows.allocator = context.allocator
	if err := vk_backend.device_create(&s.backend, context.allocator, false, false); err != .None {
		testing.expect(t, true, "no Vulkan ICD; skipped")
		return
	}
	defer vk_backend.backend_deinit(&s.backend)
	vk_backend.scene_recreate(&s.backend, 64, 48)

	KEY :: Window_Key(1)
	ok := shell_window_attach_surface(&s, KEY, {}, 64, 48, 1)
	testing.expect(t, ok, "headless attach creates entry")
	entry := find_window_entry(&s, KEY)
	testing.expect(t, entry != nil, "entry registered")
	if entry == nil {
		step_test_cleanup(&s)
		return
	}
	defer step_test_cleanup(&s)
	testing.expect(t, entry.surface_attached && entry.surface_configured, "headless surface attached+configured")

	st := Step_Test_State{}
	// Dirty first frame builds + renders.
	status := shell_step_window(&s, entry, step_test_build, &st, 0)
	testing.expect(t, status == .Rendered, "dirty first step renders")
	testing.expect(t, st.builds == 1 && entry.sched.presented_once && !entry.sched.dirty, "first frame presented")

	// Idle returns Idle and skips build.
	status = shell_step_window(&s, entry, step_test_build, &st, 16)
	testing.expect(t, status == .Idle, "idle step returns Idle")
	testing.expect(t, st.builds == 1, "idle step skips build")

	// Dirty flag triggers one frame and clears.
	entry.sched.dirty = true
	status = shell_step_window(&s, entry, step_test_build, &st, 32)
	testing.expect(t, status == .Rendered && st.builds == 2, "dirty flag renders once")
	status = shell_step_window(&s, entry, step_test_build, &st, 48)
	testing.expect(t, status == .Idle && st.builds == 2, "settles back to Idle")

	// Future wake deadline: not due yet is Idle, due builds.
	st.wake_at = 200
	entry.sched.dirty = true
	status = shell_step_window(&s, entry, step_test_build, &st, 100)
	testing.expect(t, status == .Rendered && st.builds == 3, "frame schedules future wake")
	status = shell_step_window(&s, entry, step_test_build, &st, 150)
	testing.expect(t, status == .Idle && st.builds == 3, "wake not due stays Idle")
	status = shell_step_window(&s, entry, step_test_build, &st, 200)
	testing.expect(t, status == .Rendered && st.builds == 4, "wake due builds")

	// Safe insets are Bucket C: stored + dirty, no wake scheduling.
	ctx_before := &entry.ctx
	entry.ctx.wake_at_ms = -1
	shell_window_set_safe_insets(&s, KEY, plat.Safe_Insets{top = 24, right = 2, bottom = 48, left = 4})
	testing.expect(t, entry.ctx.safe_insets.top == 24 && entry.ctx.safe_insets.bottom == 48, "insets pushed to Context")
	testing.expect(t, entry.sched.dirty, "insets mark window dirty")
	testing.expect(t, entry.ctx.wake_at_ms == -1, "insets do not call ui.wake")
	_ = ctx_before
	status = shell_step_window(&s, entry, step_test_build, &st, 216)
	testing.expect(t, status == .Rendered && st.builds == 5, "insets frame builds")

	// Detach keeps Context/app state; step parks; reattach resumes same Context.
	ui.clipboard_set(&entry.ctx, "keep")
	shell_window_detach_surface(&s, KEY)
	testing.expect(t, !entry.surface_attached && entry.target == vk_backend.INVALID_TARGET, "detach clears surface/target")
	testing.expect(t, entry.ctx.safe_insets.top == 24 && entry.ctx.safe_insets.bottom == 48, "detach preserves Context insets")
	if txt, okc := ui.clipboard_get(&entry.ctx); !okc || txt != "keep" {
		testing.expect(t, false, "detach preserves app/Context state")
	}
	status = shell_step_window(&s, entry, step_test_build, &st, 232)
	testing.expect(t, status == .Idle && st.builds == 5, "detached surface parks step")

	ok = shell_window_attach_surface(&s, KEY, {}, 64, 48, 1)
	testing.expect(t, ok && entry.surface_attached, "reattach succeeds")
	status = shell_step_window(&s, entry, step_test_build, &st, 248)
	testing.expect(t, status == .Rendered && st.builds == 6, "reattached window builds")
	if txt2, okc2 := ui.clipboard_get(&entry.ctx); !okc2 || txt2 != "keep" {
		testing.expect(t, false, "reattach keeps Context state")
	}
	testing.expect(t, entry.ctx.safe_insets.top == 24, "reattach keeps safe insets")
}

@(test)
test_out_of_date_latches_resize_for_next_step :: proc(t: ^testing.T) {
	sched := Frame_Schedule{dirty = false, presented_once = true}
	resized := false
	st := apply_render_frame_result(&sched, &resized, .Out_Of_Date)
	testing.expect(t, st == .Out_Of_Date, "out-of-date result returned")
	testing.expect(t, sched.dirty, "out-of-date marks the schedule dirty")
	testing.expect(t, resized, "out-of-date latches resized for swapchain recreate")
	// A clean headless step does not latch resize.
	sched2 := Frame_Schedule{dirty = false, presented_once = true}
	resized2 := false
	st2 := apply_render_frame_result(&sched2, &resized2, .Ok)
	testing.expect(t, st2 == .Rendered && sched2.presented_once && !resized2, "plain OK does not request recreate")
}
