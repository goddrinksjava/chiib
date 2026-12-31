package androidhost

// Pure Odin Android Accessibility helpers over `ui.sem` (compiles and
// unit-tests on every host). Virtual view IDs are 0-based indices into
// `ui.sem_entries(ctx)`; `-1` (`A11Y_HOST_VIEW_ID`) represents the root
// `ChiibView`.

import "core:mem"
import ui "chiib:ui"

A11Y_HOST_VIEW_ID :: i32(-1)

// Android AccessibilityNodeInfo action constants mirrored for JNI dispatch.
ANDROID_A11Y_ACTION_FOCUS           :: i32(1)
ANDROID_A11Y_ACTION_CLICK           :: i32(16)
ANDROID_A11Y_ACTION_SCROLL_FORWARD  :: i32(4096)
ANDROID_A11Y_ACTION_SCROLL_BACKWARD :: i32(8192)
ANDROID_A11Y_ACTION_SET_TEXT        :: i32(2097152)

// A11y_Action classifies programmatic accessibility actions supported on
// virtual semantic nodes.
A11y_Action :: enum u8 {
	None,
	Focus,
	Click,
	Scroll_Forward,
	Scroll_Backward,
	Set_Text,
}

// a11y_action_from_android maps an Android AccessibilityNodeInfo ACTION_*
// constant to `A11y_Action`.
a11y_action_from_android :: proc(action: i32) -> A11y_Action {
	switch action {
	case ANDROID_A11Y_ACTION_FOCUS:           return .Focus
	case ANDROID_A11Y_ACTION_CLICK:           return .Click
	case ANDROID_A11Y_ACTION_SCROLL_FORWARD:  return .Scroll_Forward
	case ANDROID_A11Y_ACTION_SCROLL_BACKWARD: return .Scroll_Backward
	case ANDROID_A11Y_ACTION_SET_TEXT:        return .Set_Text
	}
	return .None
}

// a11y_children returns the 0-based semantic indices whose `parent_idx ==
// parent_id` (use `A11Y_HOST_VIEW_ID` for top-level roots).
a11y_children :: proc(ctx: ^ui.Context, parent_id: i32, allocator := context.allocator) -> []i32 {
	entries := ui.sem_entries(ctx)
	if len(entries) == 0 { return nil }
	out := make([dynamic]i32, 0, 8, allocator)
	for e, i in entries {
		if e.parent_idx == parent_id {
			append(&out, i32(i))
		}
	}
	return out[:]
}

// a11y_hit_test returns the deepest (last in preorder) semantic entry index
// whose solved physical rect contains `(x, y)`, or `A11Y_HOST_VIEW_ID` if none.
a11y_hit_test :: proc(ctx: ^ui.Context, x, y: f32) -> i32 {
	entries := ui.sem_entries(ctx)
	if len(entries) == 0 { return A11Y_HOST_VIEW_ID }
	for i := len(entries) - 1; i >= 0; i -= 1 {
		r := entries[i].rect
		if r.w <= 0 || r.h <= 0 { continue }
		if x >= f32(r.x) && x <= f32(r.x + r.w) && y >= f32(r.y) && y <= f32(r.y + r.h) {
			return i32(i)
		}
	}
	return A11Y_HOST_VIEW_ID
}

// a11y_perform_action dispatches an accessibility action against virtual node
// `idx` in `ctx`. Returns true when an action was queued on `ctx`.
a11y_perform_action :: proc(ctx: ^ui.Context, idx: i32, action: A11y_Action, text := "") -> bool {
	if ctx == nil || idx < 0 { return false }
	entries := ui.sem_entries(ctx)
	if int(idx) >= len(entries) { return false }
	e := entries[idx]
	if e.key == 0 { return false }
	if .Disabled in e.states && action != .Focus { return false }

	switch action {
	case .None:
		return false
	case .Focus:
		ui.push_sem_action(ctx, e.key, .Focus)
		return true
	case .Click:
		ui.push_sem_action(ctx, e.key, .Press)
		return true
	case .Scroll_Forward, .Scroll_Backward:
		cx := f32(e.rect.x) + f32(e.rect.w) * 0.5
		cy := f32(e.rect.y) + f32(e.rect.h) * 0.5
		dy: f32 = action == .Scroll_Forward ? 120.0 : -120.0
		ui.push_event(ctx, ui.Event{
			kind         = .Wheel,
			pos          = {ui.Px(cx), ui.Px(cy)},
			delta        = {0, ui.Px(dy)},
			wheel_pixels = true,
		})
		return true
	case .Set_Text:
		if .Read_Only in e.states { return false }
		ui.push_sem_action(ctx, e.key, .Focus)
		ui.push_event(ctx, ui.Event{
			kind = .Text,
			text = text,
		})
		return true
	}
	return false
}
