package ui

import "core:testing"

@(test)
test_drop_target_at_and_signal_drop_hover :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	K_ROOT :: u64(0xD90A0001)
	K_BIG :: u64(0xD90A0002)
	K_SMALL :: u64(0xD90A0003)

	_, ok := drop_target_at(&ctx, 5, 5)
	testing.expect(t, !ok, "no drop target before a build")

	build :: proc(ctx: ^Context, now: i64) -> (big_sig, small_sig: Signal) {
		begin_frame(ctx, {300, 200}, 1, now)
		overlay(ctx, Options{key = K_ROOT, width = sizing_fixed(300), height = sizing_fixed(200)})
		box(ctx, Options{key = K_BIG, width = sizing_fixed(100), height = sizing_fixed(100), drop_target = true})
		box(ctx, Options{key = K_SMALL, width = sizing_fixed(20), height = sizing_fixed(20), drop_target = true})
		big_sig = signal(ctx, K_BIG)
		small_sig = signal(ctx, K_SMALL)
		end(ctx)
		_ = end_frame(ctx)
		return
	}

	first_big, first_small := build(&ctx, 0)
	_ = first_big
	_ = first_small
	key, found := drop_target_at(&ctx, 5, 5)
	testing.expect(t, found && key == K_SMALL, "smaller drop target wins at the shared point")
	key, found = drop_target_at(&ctx, 50, 50)
	testing.expect(t, found && key == K_BIG, "big target found away from the small one")
	_, found = drop_target_at(&ctx, 150, 150)
	testing.expect(t, !found, "non-target area has no drop target")

	ctx.drop_hover = K_BIG
	big_sig, small_sig := build(&ctx, 16)
	testing.expect(t, big_sig.drop_hover, "drop_hover reports the accepted target")
	testing.expect(t, !small_sig.drop_hover, "non-matching key does not report drop_hover")
	ctx.drop_hover = 0
	big_sig, _ = build(&ctx, 32)
	testing.expect(t, !big_sig.drop_hover, "cleared drop_hover stops reporting")
}

@(test)
test_drag_source_starts_once_and_cancels_click :: proc(t: ^testing.T) {
	ctx := test_ctx()
	defer destroy_context(&ctx)
	K_SRC :: u64(0xD90B0001)
	TOKEN :: u64(77)

	frame :: proc(ctx: ^Context, now: i64) -> Signal {
		begin_frame(ctx, {300, 100}, 1, now)
		row(ctx, Options{width = sizing_fixed(300), height = sizing_fixed(100)})
		box(ctx, Options{key = K_SRC, width = sizing_fixed(100), height = sizing_fixed(50), clickable = true})
		sig := signal(ctx, K_SRC)
		drag_source(ctx, K_SRC, sig, TOKEN)
		end(ctx)
		_ = end_frame(ctx)
		return sig
	}

	_ = frame(&ctx, 0)
	push_event(&ctx, Event{kind = .Press, pos = Vec2{10, 10}, button = .Left})
	sig := frame(&ctx, 16)
	_, taken := take_drag_start(&ctx)
	testing.expect(t, !taken, "press is not a drag")
	push_event(&ctx, Event{kind = .Move, pos = Vec2{12, 11}})
	_ = frame(&ctx, 32)
	_, taken = take_drag_start(&ctx)
	testing.expect(t, !taken, "movement inside slop is not a drag")
	push_event(&ctx, Event{kind = .Move, pos = Vec2{70, 13}})
	sig = frame(&ctx, 48)
	testing.expect(t, sig.dragging, "past slop reports dragging")
	token, ok := take_drag_start(&ctx)
	testing.expect(t, ok && token == TOKEN, "drag_source records the token once past slop")
	_, ok = take_drag_start(&ctx)
	testing.expect(t, !ok, "take_drag_start is one-shot")
	testing.expect(t, ctx.drag_consumed_key == K_SRC, "drag source consumed the gesture from areas")

	sig = frame(&ctx, 64)
	testing.expect(t, !sig.dragging, "cleared grab ends the drag source signal")
	_, ok = take_drag_start(&ctx)
	testing.expect(t, !ok, "no second start on continued pointer motion")
	push_event(&ctx, Event{kind = .Release, pos = Vec2{70, 13}, button = .Left})
	sig = frame(&ctx, 80)
	testing.expect(t, !sig.left_clicked && !sig.released, "drag source cancels the release click")
}

@(test)
test_uri_list_paths_and_path_to_uri :: proc(t: ^testing.T) {
	list := "# a comment\r\nfile:///tmp/a.txt\r\nfile://localhost/tmp/b.txt\r\nhttp://x/y\r\nfile://other/tmp/c.txt\r\n"
	paths := uri_list_paths(list)
	defer uri_list_paths_destroy(paths)
	testing.expect(t, len(paths) == 2, "only local file URIs survive")
	if len(paths) == 2 {
		testing.expect(t, paths[0] == "/tmp/a.txt", "empty-host file URI decoded")
		testing.expect(t, paths[1] == "/tmp/b.txt", "localhost file URI decoded")
	}

	escaped := uri_list_paths("file:///tmp/a%20b%C3%B1.txt\nfile:///tmp/100%\nfile:///tmp/%zz")
	defer uri_list_paths_destroy(escaped)
	testing.expect(t, len(escaped) == 3, "bad escapes stay as paths")
	if len(escaped) == 3 {
		testing.expect(t, escaped[0] == "/tmp/a bñ.txt", "percent escapes decode to bytes")
		testing.expect(t, escaped[1] == "/tmp/100%", "trailing percent stays literal")
		testing.expect(t, escaped[2] == "/tmp/%zz", "invalid escape stays literal")
	}

	empty := uri_list_paths("")
	defer uri_list_paths_destroy(empty)
	testing.expect(t, len(empty) == 0, "empty payload has no paths")

	original := "/tmp/a b/ñ#1.sql"
	uri := path_to_uri(original)
	testing.expect(t, uri == "file:///tmp/a%20b/%C3%B1%231.sql", "path_to_uri escapes non-unreserved bytes")
	round := uri_list_paths(uri)
	defer uri_list_paths_destroy(round)
	testing.expect(t, len(round) == 1 && round[0] == original, "path_to_uri round-trips through uri_list_paths")
	if len(uri) > 0 { delete(transmute([]u8)uri, context.allocator) }

	win := windows_path_to_uri("C:\\Users\\a b\\ñ#1.txt")
	testing.expect(t, win == "file:///C:/Users/a%20b/%C3%B1%231.txt", "windows drive path URI")
	if len(win) > 0 { delete(transmute([]u8)win, context.allocator) }
	unc := windows_path_to_uri("\\\\srv\\share\\x.txt")
	testing.expect(t, unc == "file:////srv/share/x.txt", "windows network path URI")
	if len(unc) > 0 { delete(transmute([]u8)unc, context.allocator) }
}
