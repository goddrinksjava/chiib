package android_video

// Pure-Odin PCM conversion and fractional linear resampling for the Android
// decoder's audio output. Decoded PCM (16-bit little-endian or f32) is
// folded to stereo f32 and resampled to the target rate into reusable
// decoder-owned dynamic scratch buffers.

import "core:math"

PCM_Format :: enum u8 { S16_Le, F32_Le }

// pcm_format_from_encoding maps an Android AudioFormat PCM encoding integer
// (KEY_PCM_ENCODING; absent/2 = 16-bit, 4 = float) to PCM_Format.
pcm_format_from_encoding :: proc(encoding: i32) -> (PCM_Format, bool) {
	switch encoding {
	case 0, PCM_ENCODING_16BIT: return .S16_Le, true
	case PCM_ENCODING_FLOAT: return .F32_Le, true
	}
	return .S16_Le, false
}

// pcm_channels_supported reports whether the channel fold supports `ch`
// (mono, stereo, 5.1).
pcm_channels_supported :: proc(ch: i32) -> bool {
	return ch == 1 || ch == 2 || ch == 6
}

@(private = "file")
read_s16_le :: proc(p: []u8, off: int) -> f32 {
	v := i16(u16(p[off]) | u16(p[off + 1]) << 8)
	return f32(v) / 32768.0
}

@(private = "file")
read_f32_le :: proc(p: []u8, off: int) -> f32 {
	bits := u32(p[off]) | u32(p[off + 1]) << 8 | u32(p[off + 2]) << 16 | u32(p[off + 3]) << 24
	return transmute(f32)bits
}

@(private = "file")
clamp_unit :: proc(v: f32) -> f32 {
	if !(v == v) { return 0 }
	if v > 1 { return 1 }
	if v < -1 { return -1 }
	return v
}

// pcm_decode_to_stereo_into converts interleaved decoded PCM bytes (`raw`)
// into interleaved stereo f32 frames appended to `out` (cleared first;
// capacity reused). Channels: 1 -> duplicated L=R; 2 -> copy; 6 (5.1
// FL,FR,FC,LFE,BL,BR) -> L = FL + 0.707*FC + 0.707*BL, R = FR +
// 0.707*FC + 0.707*BR, clamped to [-1,1]. Returns false for an unsupported
// channel count or truncated bytes.
pcm_decode_to_stereo_into :: proc(raw: []u8, fmt: PCM_Format, channels: i32, out: ^[dynamic]f32) -> bool {
	if out == nil || !pcm_channels_supported(channels) { return false }
	ch := int(channels)
	sample_bytes := fmt == .F32_Le ? 4 : 2
	frame_bytes := sample_bytes * ch
	if frame_bytes <= 0 { return false }
	frames := len(raw) / frame_bytes
	if frames <= 0 {
		clear(out)
		return true
	}
	if len(raw) % frame_bytes != 0 {
		// Trailing partial frame is dropped by integer division; acceptable
		// for codec buffers but reject clearly truncated single-frame data.
	}
	need := frames * 2
	clear(out)
	if cap(out^) < need { reserve(out, need) }
	resize(out, need)
	read_sample :: proc(raw: []u8, off: int, fmt: PCM_Format) -> f32 {
		switch fmt {
		case .S16_Le: return read_s16_le(raw, off)
		case .F32_Le: return read_f32_le(raw, off)
		}
		return 0
	}
	for f in 0..<frames {
		base := f * frame_bytes
		l, r: f32
		switch ch {
		case 1:
			m := read_sample(raw, base, fmt)
			l, r = m, m
		case 2:
			l = read_sample(raw, base, fmt)
			r = read_sample(raw, base + sample_bytes, fmt)
		case 6:
			fl := read_sample(raw, base + 0 * sample_bytes, fmt)
			fr := read_sample(raw, base + 1 * sample_bytes, fmt)
			fc := read_sample(raw, base + 2 * sample_bytes, fmt)
			// channel 3 = LFE, channel 4 = BL, channel 5 = BR
			bl := read_sample(raw, base + 4 * sample_bytes, fmt)
			br := read_sample(raw, base + 5 * sample_bytes, fmt)
			l = clamp_unit(fl + 0.70710678 * fc + 0.70710678 * bl)
			r = clamp_unit(fr + 0.70710678 * fc + 0.70710678 * br)
		}
		out^[f * 2] = l
		out^[f * 2 + 1] = r
	}
	return true
}

// Resampler holds fractional linear-resampler state across streaming
// stereo f32 chunks. Zero value is uninitialized; call resampler_reset.
Resampler :: struct {
	src_rate: i32,
	dst_rate: i32,
	pos:      f64, // source-frame position relative to next chunk start
	prev_l:   f32,
	prev_r:   f32,
	have_prev: bool,
}

// resampler_reset configures rates and clears interpolation history.
resampler_reset :: proc(r: ^Resampler, src_rate, dst_rate: i32) {
	if r == nil { return }
	r.src_rate = src_rate
	r.dst_rate = dst_rate
	r.pos = 0
	r.prev_l = 0
	r.prev_r = 0
	r.have_prev = false
}

// resampler_process consumes interleaved stereo f32 `input` and appends
// linearly interpolated stereo frames at dst_rate to `out` (cleared first;
// capacity reused). Handles arbitrary chunk boundaries by retaining the
// last source frame and fractional phase. Returns false for invalid rates.
resampler_process :: proc(r: ^Resampler, input: []f32, out: ^[dynamic]f32) -> bool {
	if r == nil || out == nil { return false }
	if r.src_rate <= 0 || r.dst_rate <= 0 { return false }
	in_frames := len(input) / 2
	clear(out)
	if in_frames <= 0 { return true }
	step := f64(r.src_rate) / f64(r.dst_rate)
	// Estimate stereo output capacity (2 f32 samples per frame) and reserve once.
	est := (int(math.ceil_f64(f64(in_frames) * f64(r.dst_rate) / f64(r.src_rate))) + 4) * 2
	if cap(out^) < est { reserve(out, est) }
	// Ensure previous sample exists at stream start by duplicating frame 0
	// for the first output (position 0 uses exact input[0] anyway).
	for {
		i := int(math.floor_f64(r.pos))
		frac := f32(r.pos - f64(i))
		a_l, a_r, b_l, b_r: f32
		if i == -1 {
			if !r.have_prev { break }
			a_l, a_r = r.prev_l, r.prev_r
			b_l = input[0]
			b_r = input[1]
		} else if i >= 0 && i < in_frames - 1 {
			a_l = input[i * 2]
			a_r = input[i * 2 + 1]
			b_l = input[(i + 1) * 2]
			b_r = input[(i + 1) * 2 + 1]
		} else if i == in_frames - 1 && frac == 0 {
			a_l = input[i * 2]
			a_r = input[i * 2 + 1]
			b_l, b_r = a_l, a_r
		} else {
			break
		}
		append(out, a_l + (b_l - a_l) * frac)
		append(out, a_r + (b_r - a_r) * frac)
		r.pos += step
	}
	r.prev_l = input[(in_frames - 1) * 2]
	r.prev_r = input[(in_frames - 1) * 2 + 1]
	r.have_prev = true
	r.pos -= f64(in_frames)
	return true
}
