package audio

import "core:testing"
import "core:sync"
import "core:thread"
import "core:time"

@(test)
test_sink_config_and_clock :: proc(t: ^testing.T) {
	c := sink_config_default()
	testing.expect(t, c.sample_rate == 48000 && c.channels == 2 && c.format == .F32 && c.buffer_frames == 48000)
	sc := Sink_Clock{played_frames = 48000, latency_ns = 10_000_000, sample_rate = 48000, valid = true}
	testing.expect(t, sink_position_ns(sc) == 990_000_000, "played 1s minus 10ms latency")
	sc.latency_ns = 2_000_000_000
	testing.expect(t, sink_position_ns(sc) == 0, "clamped to >= 0")
	sc.valid = false
	testing.expect(t, sink_position_ns(sc) == 0, "invalid clock -> 0")
}

@(test)
test_ring_wraparound_and_partial_write :: proc(t: ^testing.T) {
	ring: Sample_Ring
	defer sample_ring_free(&ring)
	testing.expect(t, sample_ring_init(&ring, 4, 2, context.allocator))
	testing.expect(t, ring.cap_frames == 4)
	// interleaved stereo helper: frames with L/R = frame, frame+0.5
	make_frames :: proc(base: int, count: int) -> []f32 {
		out := make([]f32, count * 2)
		for f in 0..<count {
			out[f*2] = f32(base + f)
			out[f*2+1] = f32(base + f) + 0.5
		}
		return out
	}
	a := make_frames(0, 4)
	defer delete(a)
	n, err := sample_ring_write(&ring, a)
	testing.expect(t, err == .None && n == 4, "write full capacity")
	testing.expect(t, sample_ring_available_write_frames(&ring) == 0)
	// partial write when only 2 frames free
	out := make([]f32, 4 * 2)
	defer delete(out)
	read := sample_ring_read_or_silence(&ring, out[:2*2])
	testing.expect(t, read == 2)
	testing.expect(t, out[0] == 0 && out[1] == 0.5 && out[2] == 1 && out[3] == 1.5, "FIFO first two frames")
	b := make_frames(10, 3)
	defer delete(b)
	n, err = sample_ring_write(&ring, b)
	testing.expect(t, err == .None && n == 2, "partial write returns free frames")
	testing.expect(t, sample_ring_available_write_frames(&ring) == 0)
	// drain across wrapped slots: frames [2,3,10,11]
	read2 := sample_ring_read_or_silence(&ring, out)
	testing.expect(t, read2 == 4)
	testing.expect(t, out[0] == 2 && out[2] == 3 && out[4] == 10 && out[6] == 11, "wraparound order preserved")
	testing.expect(t, sample_ring_underrun_frames(&ring) == 0)
}

@(test)
test_ring_silence_fill_and_underrun_count :: proc(t: ^testing.T) {
	ring: Sample_Ring
	defer sample_ring_free(&ring)
	testing.expect(t, sample_ring_init(&ring, 4, 2, context.allocator))
	samples := []f32{1, -1, 2, -2}
	n, err := sample_ring_write(&ring, samples)
	testing.expect(t, err == .None && n == 2)
	out := make([]f32, 8)
	defer delete(out)
	for i in 0..<len(out) { out[i] = 99 }
	got := sample_ring_read_or_silence(&ring, out)
	testing.expect(t, got == 2, "only two real frames")
	testing.expect(t, out[0] == 1 && out[1] == -1 && out[2] == 2 && out[3] == -2)
	testing.expect(t, out[4] == 0 && out[5] == 0 && out[6] == 0 && out[7] == 0, "remainder zeroed")
	testing.expect(t, sample_ring_underrun_frames(&ring) == 2, "missing frames counted")
	// empty read counts the whole buffer
	got2 := sample_ring_read_or_silence(&ring, out[:4])
	testing.expect(t, got2 == 0 && out[0] == 0 && out[3] == 0)
	testing.expect(t, sample_ring_underrun_frames(&ring) == 4)
}

@(test)
test_ring_flush_discards_without_second_writer :: proc(t: ^testing.T) {
	ring: Sample_Ring
	defer sample_ring_free(&ring)
	testing.expect(t, sample_ring_init(&ring, 4, 1, context.allocator))
	old := []f32{1, 2, 3, 4}
	n, _ := sample_ring_write(&ring, old)
	testing.expect(t, n == 4)
	sample_ring_flush(&ring)
	// consumer advances read_idx to discard_until before reading
	out := make([]f32, 4)
	defer delete(out)
	got := sample_ring_read_or_silence(&ring, out[:]) // advances and yields silence
	testing.expect(t, got == 0, "discarded old frames not delivered")
	testing.expect(t, out[0] == 0 && out[3] == 0, "silence fill after discard")
	// producer can now write fresh frames into the ring
	fresh := []f32{7, 8, 9, 10}
	n2, _ := sample_ring_write(&ring, fresh)
	testing.expect(t, n2 == 4, "space reclaimed after consumer discard")
	got2 := sample_ring_read_or_silence(&ring, out)
	testing.expect(t, got2 == 4 && out[0] == 7 && out[3] == 10, "new frames delivered")
}

Stress_Ctx :: struct {
	ring:      ^Sample_Ring,
	total:     int,
	done:      u32,
	produced:  int,
}

producer_proc :: proc(ctx: ^Stress_Ctx) {
	chunk := make([]f32, 16 * 2)
	defer delete(chunk)
	for ctx.produced < ctx.total {
		frames := min(16, ctx.total - ctx.produced)
		for f in 0..<frames {
			chunk[f*2] = f32(ctx.produced + f)
			chunk[f*2+1] = f32(ctx.produced + f)
		}
		n, _ := sample_ring_write(ctx.ring, chunk[:frames*2])
		ctx.produced += n
		if n == 0 { time.sleep(time.Millisecond) }
	}
	sync.atomic_store(&ctx.done, u32(1))
}

@(test)
test_ring_concurrent_producer_consumer :: proc(t: ^testing.T) {
	ring: Sample_Ring
	defer sample_ring_free(&ring)
	testing.expect(t, sample_ring_init(&ring, 64, 2, context.allocator))
	total := 20000
	ctx := Stress_Ctx{ring = &ring, total = total}
	th := thread.create_and_start_with_poly_data(&ctx, producer_proc)
	defer {
		thread.join(th)
		thread.destroy(th)
	}
	out := make([]f32, 32 * 2)
	defer delete(out)
	received := 0
	steps := 0
	for received < total {
		got := sample_ring_read_or_silence(&ring, out)
		for f in 0..<got {
			expect_val := f32(received + f)
			if out[f*2] != expect_val || out[f*2+1] != expect_val {
				testing.expectf(t, false, "frame %d mismatch got %v/%v", received + f, out[f*2], out[f*2+1])
				received = total
				break
			}
		}
		received += got
		steps += 1
		if got == 0 {
			if sync.atomic_load(&ctx.done) != 0 && sample_ring_available_read_frames(&ring) == 0 && received < total {
				// producer done but frames lost would be a failure
				testing.expectf(t, false, "producer finished early at %d/%d", received, total)
				break
			}
			time.sleep(time.Microsecond * 50)
		}
	}
	testing.expect(t, received == total, "all frames received in order")
	testing.expect(t, steps > 0)
}
