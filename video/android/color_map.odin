package android_video

// Pure colorimetry mapping from Android MediaFormat color-standard,
// color-transfer and color-range integer values to chiib:images color
// fields. SDR BT.709/Limited defaults are used when keys are absent;
// height <= 576 maps an unspecified standard to the BT.601 matrix.

import img "chiib:images"

Color_Meta :: struct {
	primaries:   img.Primaries,
	yuv_matrix:  img.Yuv_Matrix,
	trc:         img.Trc,
	color_range: img.Color_Range,
}

COLOR_STANDARD_UNSPECIFIED :: i32(0)
COLOR_STANDARD_BT709 :: i32(1)
COLOR_STANDARD_BT601_PAL :: i32(2)
COLOR_STANDARD_BT601_NTSC :: i32(4)
COLOR_STANDARD_BT2020 :: i32(6)

COLOR_TRANSFER_UNSPECIFIED :: i32(0)
COLOR_TRANSFER_LINEAR :: i32(1)
COLOR_TRANSFER_SDR_VIDEO :: i32(3)
COLOR_TRANSFER_ST2084 :: i32(6)
COLOR_TRANSFER_HLG :: i32(7)

COLOR_RANGE_UNSPECIFIED :: i32(0)
COLOR_RANGE_FULL :: i32(1)
COLOR_RANGE_LIMITED :: i32(2)

// default_color_meta returns SDR BT.709 Limited defaults for the given
// frame height (BT.601 matrix for SD heights <= 576).
default_color_meta :: proc(height: i32) -> Color_Meta {
	return Color_Meta{
		primaries = .Bt709,
		yuv_matrix = height > 0 && height <= 576 ? .Bt601 : .Bt709,
		trc = .Bt1886,
		color_range = .Limited,
	}
}

// map_color_meta maps Android MediaFormat color-standard/transfer/range
// values onto chiib:images colorimetry. Unknown values fall back to the
// SDR BT.709/Limited default (SD heights select the BT.601 matrix).
map_color_meta :: proc(standard, transfer, range: i32, height: i32) -> Color_Meta {
	out := default_color_meta(height)
	switch standard {
	case COLOR_STANDARD_BT709:
		out.primaries = .Bt709
		out.yuv_matrix = .Bt709
	case COLOR_STANDARD_BT601_PAL:
		out.primaries = .Bt601_Pal
		out.yuv_matrix = .Bt601
	case COLOR_STANDARD_BT601_NTSC:
		out.primaries = .Bt601_Ntsc
		out.yuv_matrix = .Bt601
	case COLOR_STANDARD_BT2020:
		out.primaries = .Bt2020
		out.yuv_matrix = .Bt2020_Ncl
	}
	switch transfer {
	case COLOR_TRANSFER_LINEAR:
		out.trc = .Linear
	case COLOR_TRANSFER_SDR_VIDEO:
		out.trc = .Bt1886
	case COLOR_TRANSFER_ST2084:
		out.trc = .Pq
	case COLOR_TRANSFER_HLG:
		out.trc = .Hlg
	}
	switch range {
	case COLOR_RANGE_FULL:
		out.color_range = .Full
	case COLOR_RANGE_LIMITED, COLOR_RANGE_UNSPECIFIED:
		out.color_range = .Limited
	}
	return out
}


// android_data_space maps chiib:images colorimetry to Android's packed
// ADataSpace integer (standard << 16 | transfer << 22 | range << 27) for
// ASurfaceTransaction_setBufferDataSpace when AImage_getDataSpace is 0.
android_data_space :: proc(m: Color_Meta) -> i32 {
	std: u32 = 1 // BT709
	switch m.primaries {
	case .Bt709: std = 1
	case .Bt601_Pal: std = 2
	case .Bt601_Ntsc: std = 4
	case .Bt2020: std = 6
	case .P3: std = 10 // DCI_P3
	}
	xf: u32 = 3 // SMPTE_170M SDR video
	switch m.trc {
	case .Linear: xf = 1
	case .Srgb: xf = 2
	case .Bt1886: xf = 3
	case .Pq: xf = 7
	case .Hlg: xf = 8
	}
	rng: u32 = m.color_range == .Full ? 1 : 2
	return i32((std << 16) | (xf << 22) | (rng << 27))
}
