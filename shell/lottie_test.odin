#+build linux:default
package shell

import "core:testing"
import ui "chiib:ui"
import img "chiib:images"

@(private = "file")
LOTTIE_SHELL_TEST_JSON :: `{"v":"5.7.4","fr":10,"ip":0,"op":10,"w":20,"h":20,"nm":"move","ddd":0,"assets":[],"layers":[{"ddd":0,"ind":1,"ty":4,"nm":"sq","sr":1,"ks":{"o":{"a":0,"k":100},"r":{"a":0,"k":0},"p":{"a":1,"k":[{"t":0,"s":[4,10,0],"e":[16,10,0]},{"t":10,"s":[16,10,0]}]},"a":{"a":0,"k":[0,0,0]},"s":{"a":0,"k":[100,100,100]}},"ao":0,"shapes":[{"ty":"rc","d":1,"s":{"a":0,"k":[6,6]},"p":{"a":0,"k":[0,0]},"r":{"a":0,"k":0},"nm":"rect"},{"ty":"fl","c":{"a":0,"k":[1,0,0,1]},"o":{"a":0,"k":100},"r":1,"nm":"fill"}],"ip":0,"op":10,"st":0}]}`

@(test)
test_shell_lottie_streaming_advance_and_pause :: proc(t: ^testing.T) {
	sh := Shell{
		active_backend = .Software,
		allocator = context.allocator,
	}
	defer sw_textures_deinit(&sh)

	ctx: ui.Context
	ui.init(&ctx, context.allocator)
	defer ui.destroy_context(&ctx)

	anim, aerr := img.lottie_parse(transmute([]byte)string(LOTTIE_SHELL_TEST_JSON))
	testing.expect(t, aerr == .None, "lottie parses")
	if aerr != .None { return }
	defer img.lottie_destroy(&anim)

	player := lottie_player_init(&anim, playing = true, loop = true)
	defer lottie_player_destroy(&player, &sh)

	// Frame 1 (now = 100ms, dt = 0): allocates streaming texture, uploads frame 0, schedules wake.
	ui.begin_frame(&ctx, {200, 200}, 1.0, 100)
	idx, err := shell_lottie(&ctx, &sh, &player, 20, 20)
	ui.end_frame(&ctx)
	testing.expect(t, err == .None && idx >= 0, "first frame draws")
	testing.expect(t, player.tex.gen != 0 && player.w_px == 20 && player.h_px == 20, "streaming tex created")
	testing.expect(t, ui.wake_due(&ctx, 100), "playing animation requests next frame")
	epoch1 := sh.sw_texs[player.tex.idx].content_epoch

	// Frame 2 (now = 140ms, dt = 40ms): advances elapsed_s and re-uploads.
	ui.begin_frame(&ctx, {200, 200}, 1.0, 140)
	_, err2 := shell_lottie(&ctx, &sh, &player, 20, 20)
	ui.end_frame(&ctx)
	testing.expect(t, err2 == .None)
	testing.expect(t, player.elapsed_s > 0.035 && player.elapsed_s < 0.045, "elapsed advances by dt")
	epoch2 := sh.sw_texs[player.tex.idx].content_epoch
	testing.expect(t, epoch2 > epoch1, "streaming texture updated on frame advance")

	// Frame 3 (paused): does not advance, does not re-upload, does not schedule wake.
	player.playing = false
	ui.begin_frame(&ctx, {200, 200}, 1.0, 300)
	_, err3 := shell_lottie(&ctx, &sh, &player, 20, 20)
	ui.end_frame(&ctx)
	testing.expect(t, err3 == .None)
	testing.expect(t, !ui.wake_due(&ctx, 300), "paused animation does not request wake")
	testing.expect(t, sh.sw_texs[player.tex.idx].content_epoch == epoch2, "paused animation skips upload")

	// Frame 4 (DPR change to 2.0): recreates streaming texture at 40x40.
	ui.begin_frame(&ctx, {200, 200}, 2.0, 400)
	_, err4 := shell_lottie(&ctx, &sh, &player, 20, 20)
	ui.end_frame(&ctx)
	testing.expect(t, err4 == .None)
	testing.expect(t, player.w_px == 40 && player.h_px == 40, "DPR resize reallocates streaming tex")
}
