package android_video

// Pure AMediaCodec ByteBuffer YUV layout classifier. Maps planar
// YUV420 (COLOR_FormatYUV420Planar = 19) and semi-planar NV12
// (COLOR_FormatYUV420SemiPlanar = 21) output buffers onto a borrowed
// images.YUV_Frame accepted by convert_yuv_to_linear[_into].

import "core:mem"
import img "chiib:images"


// output_buffer_slice returns the valid byte range [offset, offset+size)
// inside an AMediaCodec output buffer of `out_size` bytes. Applies
// AMediaCodecBufferInfo.offset/size with bounds checks (API 34+ offset
// semantics) and returns ok=false for nil buffers or out-of-range spans.
output_buffer_slice :: proc(base: [^]u8, out_size, offset, size: int) -> ([]u8, bool) {
	if base == nil || offset < 0 || size <= 0 || offset > out_size || size > out_size - offset {
		return nil, false
	}
	return base[offset:offset + size], true
}

// classify_yuv420_bytebuffer maps an AMediaCodec ByteBuffer video output
// (COLOR_FormatYUV420Planar or COLOR_FormatYUV420SemiPlanar/NV12) onto a
// borrowed images.YUV_Frame. `width`/`height` are the displayed frame
// dimensions; `crop_left`/`crop_top` are the luma origin inside the coded
// buffer (chroma origin snaps down to even coordinates). Returns ok=false
// for unsupported color formats, invalid strides/slice heights, or a
// buffer too short for the described planes.
classify_yuv420_bytebuffer :: proc(
	base: [^]u8,
	length: int,
	width, height: i32,
	stride, slice_height: i32,
	crop_left, crop_top: i32,
	color_format: i32,
	color: Color_Meta,
) -> (frame: img.YUV_Frame, ok: bool) {
	if base == nil || length <= 0 || width <= 0 || height <= 0 { return frame, false }
	if stride < width || slice_height < height { return frame, false }
	left := crop_left < 0 ? 0 : crop_left
	top := crop_top < 0 ? 0 : crop_top
	if left + width > stride || top + height > slice_height { return frame, false }
	cw := (width + 1) / 2
	ch := (height + 1) / 2
	chroma_left := (left & ~i32(1)) / 2
	chroma_top := (top & ~i32(1)) / 2
	y_off := int(top) * int(stride) + int(left)
	y_span := int(height - 1) * int(stride) + int(width)
	if y_off + y_span > length { return frame, false }
	frame.w = width
	frame.h = height
	frame.planes[0] = mem.ptr_offset(base, y_off)
	frame.linesize[0] = stride
	frame.plane_bytes[0] = length - y_off
	frame.primaries = color.primaries
	frame.yuv_matrix = color.yuv_matrix
	frame.trc = color.trc
	frame.color_range = color.color_range
	switch color_format {
	case COLOR_FORMAT_YUV420_PLANAR:
		if stride % 2 != 0 { return frame, false }
		chroma_stride := stride / 2
		chroma_slice_h := (slice_height + 1) / 2
		y_plane_size := int(stride) * int(slice_height)
		chroma_plane_size := int(chroma_stride) * int(chroma_slice_h)
		u_off := y_plane_size + int(chroma_top) * int(chroma_stride) + int(chroma_left)
		v_off := y_plane_size + chroma_plane_size + int(chroma_top) * int(chroma_stride) + int(chroma_left)
		uv_span := int(ch - 1) * int(chroma_stride) + int(cw)
		if u_off + uv_span > length || v_off + uv_span > length { return frame, false }
		frame.format = .Yuv420p
		frame.planes[1] = mem.ptr_offset(base, u_off)
		frame.linesize[1] = chroma_stride
		frame.plane_bytes[1] = length - u_off
		frame.planes[2] = mem.ptr_offset(base, v_off)
		frame.linesize[2] = chroma_stride
		frame.plane_bytes[2] = length - v_off
		return frame, true
	case COLOR_FORMAT_YUV420_SEMIPLANAR:
		uv_off := int(stride) * int(slice_height) + int(chroma_top) * int(stride) + int(chroma_left) * 2
		uv_span := int(ch - 1) * int(stride) + int(cw) * 2
		if uv_off + uv_span > length { return frame, false }
		frame.format = .Nv12
		frame.planes[1] = mem.ptr_offset(base, uv_off)
		frame.linesize[1] = stride
		frame.plane_bytes[1] = length - uv_off
		return frame, true
	}
	return frame, false
}
