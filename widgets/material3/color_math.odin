package material3

// Exact Material Color Utilities (v0.3.0) HCT/CAM16/tonal-palette port.
// Pure f64 math, no allocations, no OS calls. Source constants and solver
// algorithm mirror google/material-color-utilities (Apache-2.0) so generated
// schemes match Material Theme Builder / Monet reference vectors bit-for-bit.

import "core:math"
import ui "chiib:ui"

@(private = "package")
Rgb :: [3]f64

@(private = "package")
Hct :: struct {
	hue:    f64,
	chroma: f64,
	tone:   f64,
	argb:   u32,
}

@(private = "package")
Viewing_Conditions :: struct {
	n:        f64,
	aw:       f64,
	nbb:      f64,
	ncb:      f64,
	c:        f64,
	nc:       f64,
	rgb_d:    [3]f64,
	fl:       f64,
	fl_root:  f64,
	z:        f64,
}

@(private = "package")
argb_from_rgb :: proc "contextless" (r, g, b: u8) -> u32 {
	return (u32(255) << 24) | (u32(r) << 16) | (u32(g) << 8) | u32(b)
}

@(private = "package")
packed_from_argb :: proc "contextless" (argb: u32) -> ui.Packed_Color {
	r := u8(argb >> 16)
	g := u8(argb >> 8)
	b := u8(argb)
	return ui.Packed_Color(u32(r) | u32(g) << 8 | u32(b) << 16 | u32(255) << 24)
}

@(private = "package")
argb_from_packed :: proc "contextless" (c: ui.Packed_Color) -> u32 {
	r := u32(u8(c))
	g := u32(u8(c >> 8))
	b := u32(u8(c >> 16))
	return (u32(255) << 24) | (r << 16) | (g << 8) | b
}

@(private = "package")
signum :: proc "contextless" (num: f64) -> f64 {
	if num < 0 { return -1 }
	if num == 0 { return 0 }
	return 1
}

@(private = "package")
lerp_f64 :: proc "contextless" (a, b, t: f64) -> f64 {
	return (1.0 - t) * a + t * b
}

@(private = "package")
sanitize_degrees_double :: proc "contextless" (degrees: f64) -> f64 {
	d := math.mod(degrees, 360.0)
	if d < 0 { d += 360.0 }
	return d
}

@(private = "package")
sanitize_degrees_int :: proc "contextless" (degrees: int) -> int {
	d := degrees % 360
	if d < 0 { d += 360 }
	return d
}

@(private = "package")
rotate_direction :: proc "contextless" (from, to: f64) -> f64 {
	inc := sanitize_degrees_double(to - from)
	return inc <= 180.0 ? 1.0 : -1.0
}

@(private = "package")
lab_f :: proc "contextless" (t: f64) -> f64 {
	e :: 216.0 / 24389.0
	kappa :: 24389.0 / 27.0
	if t > e { return math.pow(t, 1.0 / 3.0) }
	return (kappa * t + 16.0) / 116.0
}

@(private = "package")
lab_invf :: proc "contextless" (ft: f64) -> f64 {
	e :: 216.0 / 24389.0
	kappa :: 24389.0 / 27.0
	ft3 := ft * ft * ft
	if ft3 > e { return ft3 }
	return (116.0 * ft - 16.0) / kappa
}

@(private = "package")
y_from_lstar :: proc "contextless" (lstar: f64) -> f64 {
	return 100.0 * lab_invf((lstar + 16.0) / 116.0)
}

@(private = "package")
lstar_from_y :: proc "contextless" (y: f64) -> f64 {
	return lab_f(y / 100.0) * 116.0 - 16.0
}

@(private = "package")
linearized :: proc "contextless" (rgb_component: u8) -> f64 {
	normalized := f64(rgb_component) / 255.0
	if normalized <= 0.040449936 {
		return normalized / 12.92 * 100.0
	}
	return math.pow((normalized + 0.055) / 1.055, 2.4) * 100.0
}

@(private = "package")
delinearized :: proc "contextless" (rgb_component: f64) -> u8 {
	normalized := rgb_component / 100.0
	d: f64
	if normalized <= 0.0031308 {
		d = normalized * 12.92
	} else {
		d = 1.055 * math.pow(normalized, 1.0 / 2.4) - 0.055
	}
	v := math.round(d * 255.0)
	if v < 0 { v = 0 }
	if v > 255 { v = 255 }
	return u8(v)
}

@(private = "package")
true_delinearized :: proc "contextless" (rgb_component: f64) -> f64 {
	normalized := rgb_component / 100.0
	d: f64
	if normalized <= 0.0031308 {
		d = normalized * 12.92
	} else {
		d = 1.055 * math.pow(normalized, 1.0 / 2.4) - 0.055
	}
	return d * 255.0
}

@(private = "package")
argb_from_linrgb :: proc "contextless" (linrgb: Rgb) -> u32 {
	return argb_from_rgb(delinearized(linrgb[0]), delinearized(linrgb[1]), delinearized(linrgb[2]))
}

@(private = "package")
argb_from_lstar :: proc "contextless" (lstar: f64) -> u32 {
	y := y_from_lstar(lstar)
	c := delinearized(y)
	return argb_from_rgb(c, c, c)
}

@(private = "package")
argb_from_xyz :: proc "contextless" (x, y, z: f64) -> u32 {
	lr := 3.2413774792388685 * x - 1.5376652402851851 * y - 0.49885366846268053 * z
	lg := -0.9691452513005321 * x + 1.8758853451067872 * y + 0.04156585616912061 * z
	lb := 0.05562093689691305 * x - 0.20395524564742123 * y + 1.0571799111220335 * z
	return argb_from_rgb(delinearized(lr), delinearized(lg), delinearized(lb))
}

@(private = "package")
lab_from_argb :: proc "contextless" (argb: u32) -> (l, a, b: f64) {
	lr := linearized(u8(argb >> 16))
	lg := linearized(u8(argb >> 8))
	lb := linearized(u8(argb))
	x := 0.41233895 * lr + 0.35762064 * lg + 0.18051042 * lb
	y := 0.2126 * lr + 0.7152 * lg + 0.0722 * lb
	z := 0.01932141 * lr + 0.11916382 * lg + 0.95034478 * lb
	fx := lab_f(x / 95.047)
	fy := lab_f(y / 100.0)
	fz := lab_f(z / 108.883)
	return 116.0 * fy - 16.0, 500.0 * (fx - fy), 200.0 * (fy - fz)
}

@(private = "package")
lstar_from_argb :: proc "contextless" (argb: u32) -> f64 {
	lr := linearized(u8(argb >> 16))
	lg := linearized(u8(argb >> 8))
	lb := linearized(u8(argb))
	y := 0.2126 * lr + 0.7152 * lg + 0.0722 * lb
	return 116.0 * lab_f(y / 100.0) - 16.0
}

@(private = "package")
viewing_conditions_make :: proc "contextless" (
	white_x := 95.047, white_y := 100.0, white_z := 108.883,
	adapting_luminance := -1.0,
	background_lstar := 50.0,
	surround := 2.0,
	discounting_illuminant := false,
) -> Viewing_Conditions {
	al := adapting_luminance
	if al < 0 { al = (200.0 / math.PI) * y_from_lstar(50.0) / 100.0 }
	r_w := white_x * 0.401288 + white_y * 0.650173 + white_z * -0.051461
	g_w := white_x * -0.250268 + white_y * 1.204414 + white_z * 0.045854
	b_w := white_x * -0.002079 + white_y * 0.048952 + white_z * 0.953127
	f := 0.8 + surround / 10.0
	c: f64
	if f >= 0.9 {
		c = lerp_f64(0.59, 0.69, (f - 0.9) * 10.0)
	} else {
		c = lerp_f64(0.525, 0.59, (f - 0.8) * 10.0)
	}
	d: f64
	if discounting_illuminant {
		d = 1.0
	} else {
		d = f * (1.0 - (1.0 / 3.6) * math.exp((-al - 42.0) / 92.0))
	}
	if d > 1.0 { d = 1.0 }
	if d < 0.0 { d = 0.0 }
	nc := f
	rgb_d := [3]f64{
		d * (100.0 / r_w) + 1.0 - d,
		d * (100.0 / g_w) + 1.0 - d,
		d * (100.0 / b_w) + 1.0 - d,
	}
	k := 1.0 / (5.0 * al + 1.0)
	k4 := k * k * k * k
	k4_f := 1.0 - k4
	fl := k4 * al + 0.1 * k4_f * k4_f * math.cbrt(5.0 * al)
	n := y_from_lstar(background_lstar) / white_y
	z := 1.48 + math.sqrt(n)
	nbb := 0.725 / math.pow(n, 0.2)
	ncb := nbb
	factors := [3]f64{
		math.pow((fl * rgb_d[0] * r_w) / 100.0, 0.42),
		math.pow((fl * rgb_d[1] * g_w) / 100.0, 0.42),
		math.pow((fl * rgb_d[2] * b_w) / 100.0, 0.42),
	}
	rgb_a := [3]f64{
		(400.0 * factors[0]) / (factors[0] + 27.13),
		(400.0 * factors[1]) / (factors[1] + 27.13),
		(400.0 * factors[2]) / (factors[2] + 27.13),
	}
	aw := (2.0 * rgb_a[0] + rgb_a[1] + 0.05 * rgb_a[2]) * nbb
	return Viewing_Conditions{
		n = n, aw = aw, nbb = nbb, ncb = ncb, c = c, nc = nc,
		rgb_d = rgb_d, fl = fl, fl_root = math.pow(fl, 0.25), z = z,
	}
}

@(private = "package")
VIEWING_CONDITIONS_DEFAULT : Viewing_Conditions

@(init)
init_viewing_conditions_default :: proc "contextless" () {
	VIEWING_CONDITIONS_DEFAULT = viewing_conditions_make()
}

@(private = "package")
cam16_hue_chroma_from_argb :: proc "contextless" (argb: u32, vc: Viewing_Conditions) -> (hue, chroma: f64) {
	rl := linearized(u8(argb >> 16))
	gl := linearized(u8(argb >> 8))
	bl := linearized(u8(argb))
	x := 0.41233895 * rl + 0.35762064 * gl + 0.18051042 * bl
	y := 0.2126 * rl + 0.7152 * gl + 0.0722 * bl
	z := 0.01932141 * rl + 0.11916382 * gl + 0.95034478 * bl
	r_c := 0.401288 * x + 0.650173 * y - 0.051461 * z
	g_c := -0.250268 * x + 1.204414 * y + 0.045854 * z
	b_c := -0.002079 * x + 0.048952 * y + 0.953127 * z
	r_d := vc.rgb_d[0] * r_c
	g_d := vc.rgb_d[1] * g_c
	b_d := vc.rgb_d[2] * b_c
	r_af := math.pow((vc.fl * abs(r_d)) / 100.0, 0.42)
	g_af := math.pow((vc.fl * abs(g_d)) / 100.0, 0.42)
	b_af := math.pow((vc.fl * abs(b_d)) / 100.0, 0.42)
	r_a := (signum(r_d) * 400.0 * r_af) / (r_af + 27.13)
	g_a := (signum(g_d) * 400.0 * g_af) / (g_af + 27.13)
	b_a := (signum(b_d) * 400.0 * b_af) / (b_af + 27.13)
	a := (11.0 * r_a + -12.0 * g_a + b_a) / 11.0
	b := (r_a + g_a - 2.0 * b_a) / 9.0
	u := (20.0 * r_a + 20.0 * g_a + 21.0 * b_a) / 20.0
	p2 := (40.0 * r_a + 20.0 * g_a + b_a) / 20.0
	atan2 := math.atan2(b, a)
	atan_deg := (atan2 * 180.0) / math.PI
	hue = atan_deg < 0 ? atan_deg + 360.0 : (atan_deg >= 360.0 ? atan_deg - 360.0 : atan_deg)
	hue_rad := (hue * math.PI) / 180.0
	ac := p2 * vc.nbb
	j := 100.0 * math.pow(ac / vc.aw, vc.c * vc.z)
	_ = u
	hue_prime := hue < 20.14 ? hue + 360.0 : hue
	e_hue := 0.25 * (math.cos((hue_prime * math.PI) / 180.0 + 2.0) + 3.8)
	p1 := (50000.0 / 13.0) * e_hue * vc.nc * vc.ncb
	t := (p1 * math.sqrt(a * a + b * b)) / (u + 0.305)
	alpha := math.pow(t, 0.9) * math.pow(1.64 - math.pow(0.29, vc.n), 0.73)
	chroma = alpha * math.sqrt(j / 100.0)
	_ = hue_rad
	return hue, chroma
}

@(private = "package")
hct_from_argb :: proc "contextless" (argb: u32) -> Hct {
	hue, chroma := cam16_hue_chroma_from_argb(argb, VIEWING_CONDITIONS_DEFAULT)
	return Hct{hue = hue, chroma = chroma, tone = lstar_from_argb(argb), argb = argb}
}

@(private = "package")
hct_from_hct :: proc "contextless" (hue, chroma, tone: f64) -> Hct {
	argb := hct_solver_solve_to_int(hue, chroma, tone)
	return hct_from_argb(argb)
}

@(private = "package")
hct_from_int :: proc "contextless" (argb: u32) -> Hct {
	return hct_from_argb(argb)
}

@(private = "package")
HCT_SCALED_DISCOUNT_FROM_LINRGB :: [3][3]f64{
	{0.001200833568784504, 0.002389694492170889, 0.0002795742885861124},
	{0.0005891086651375999, 0.0029785502573438758, 0.0003270666104008398},
	{0.00010146692491640572, 0.0005364214359186694, 0.0032979401770712076},
}

@(private = "package")
HCT_LINRGB_FROM_SCALED_DISCOUNT :: [3][3]f64{
	{1373.2198709594231, -1100.4251190754821, -7.278681089101213},
	{-271.815969077903, 559.6580465940733, -32.46047482791194},
	{1.9622899599665666, -57.173814538844006, 308.7233197812385},
}

@(private = "package")
HCT_Y_FROM_LINRGB :: [3]f64{0.2126, 0.7152, 0.0722}

@(private = "package")
HCT_CRITICAL_PLANES := [255]f64{
	0.015176349177441876, 0.045529047532325624, 0.075881745887209376, 0.10623444424209313,
	0.13658714259697685, 0.16693984095186062, 0.19729253930674434, 0.22764523766162811,
	0.25799793601651189, 0.28835063437139563, 0.31883009044305322, 0.35092593495812302,
	0.38483149330964261, 0.42057480301049466, 0.45818327405283799, 0.49768372502740232,
	0.53910241598063813, 0.58246507840408979, 0.62779694269141073, 0.67512276334986232,
	0.72446684221289215, 0.77585304986678605, 0.82930484547623295, 0.88484529516984978,
	0.94249708912660901, 1.0022825574869039, 1.0642236851973577, 1.1283421258858297,
	1.1946592148522128, 1.2631959812511864, 1.3339731595349034, 1.407011200216447,
	1.4823302800086415, 1.5599503113873272, 1.6398909516233677, 1.7221716113234105,
	1.8068114625156377, 1.8938294463134073, 1.9832442801866852, 2.0750744648685511,
	2.1693382909216234, 2.2660538449872063, 2.3652390157379499, 2.4669114995532007,
	2.5710888059345764, 2.6777882626779785, 2.7870270208169257, 2.898822059350997,
	3.0131901897720907, 3.1301480604002863, 3.2497121605402226, 3.3718988244681087,
	3.4967242352587946, 3.6242044284616388, 3.7543552956333111, 3.8871925877351581,
	4.0227319184021848, 4.1609887670902888, 4.3019784821079412, 4.4457162835380917,
	4.5922172660557461, 4.7414964016462822, 4.893568542229298, 5.0484484221924877,
	5.2061506608397199, 5.3666897647573375, 5.5300801301023865, 5.6963360448162943,
	5.8654716907673539, 6.0375011458250816, 6.2124383858694747, 6.3902972867379244,
	6.5710916261124606, 6.7548350853498045, 6.941541251256611, 7.1312236178121431,
	7.3238955878405427, 7.5195704746346665, 7.7182615035334345, 7.9199818134545037,
	8.1247444583840416, 8.3325624088251651, 8.5434485532067033, 8.7574156992536825,
	8.9744765753210629, 9.1946438316919767, 9.4179300418418386, 9.6443477036695029,
	9.873909240696694, 10.106627003236781, 10.342513269534024, 10.581580246874269,
	10.8238400726681, 11.069304815507364, 11.317986476196008, 11.569896988756009,
	11.825048221409341, 12.083451977536606, 12.345119996613247, 12.610063955123938,
	12.878295467455942, 13.149826086772048, 13.42466730586372, 13.702830557985108,
	13.984327217668513, 14.269168601521828, 14.55736596900856, 14.848930523210871,
	15.143873411576273, 15.44220572664832, 15.743938506781891, 16.049082736843371,
	16.357649348896341, 16.669649222873041, 16.985093187232053, 17.303992019602688,
	17.626356447416249, 17.95219714852476, 18.281524751807332, 18.614349837764564,
	18.95068293910138, 19.290534541298456, 19.633915083172692, 19.98083495742689,
	20.331304511189067, 20.685334046541502, 21.042933821039977, 21.404114048223256,
	21.768884898113221, 22.137256497705877, 22.509238931453279, 22.884842241736916,
	23.264076429332462, 23.646951453866301, 24.033477234264016, 24.423663649190829,
	24.817520537484558, 25.215057698580889, 25.616284892931379, 26.021211842414342,
	26.429848230738664, 26.842203703840827, 27.258287870275353, 27.678110301598522,
	28.10168053274597, 28.529008062403893, 28.960102353374221, 29.394972832933959,
	29.83362889318845, 30.276079891419332, 30.722335150426627, 31.172403958865512,
	31.626295571577849, 32.084019209918367, 32.545584062075918, 33.010999283389665,
	33.480273996660301, 33.953417292456834, 34.430438229418264, 34.911345834551085,
	35.39614910352207, 35.88485700094671, 36.377478460673487, 36.874022386063821,
	37.374497650267891, 37.878913096496589, 38.387277538289261, 38.89959975977785,
	39.415888515946968, 39.936152532890539, 40.460400508064545, 40.988641110536292,
	41.520882981230194, 42.057134733170159, 42.597404951718396, 43.141702194811224,
	43.690034993191297, 44.242411850636969, 44.798841244188324, 45.359331624370171,
	45.923891415412093, 46.492529015465522, 47.065252796817916, 47.64207110610409,
	48.22299226451468, 48.808024568002054, 49.397176287483298, 49.990455669040799,
	50.587870934119984, 51.189430279724725, 51.795141878610139, 52.405013879472882,
	53.019054407139201, 53.637271562750364, 54.259673423945976, 54.886268045044929,
	55.517063457223934, 56.152067668694237, 56.791288664875736, 57.434734408569163,
	58.08241284012621, 58.734331877617365, 59.390499416998068, 60.050923332272511,
	60.715611475655585, 61.384571677733113, 62.057811747619894, 62.7353394731159,
	63.417162620860914, 64.103288936486919, 64.793726144769209, 65.488481949775291,
	66.187564035012244, 66.890980063572584, 67.598737678278084, 68.310844501822217,
	69.027308136910932, 69.748136166401636, 70.473336153441068, 71.202915641601038,
	71.936882155013123, 72.675243198501718, 73.418006257715419, 74.165178799257333,
	74.916768270813606, 75.672782101280717, 76.433227700891464, 77.198112461339306,
	77.96744375590167, 78.741228939561736, 79.519475349129038, 80.302190303358685,
	81.089381103069343, 81.88105503125999, 82.677219353225411, 83.477881316670604,
	84.283048151823721, 85.092727071548083, 85.906925271453019, 86.725649930003428,
	87.548908208628191, 88.376707251827696, 89.209054187280103, 90.045956125946546,
	90.887420162175175, 91.73345337380438, 92.584062822264912, 93.439255552680663,
	94.299038593969016, 95.163418958939687, 96.032403644392744, 96.905999631215906,
	97.784213884480437, 98.667053353536602, 99.554524972107757,
}

@(private = "package")
hct_mat_mul :: proc "contextless" (row: Rgb, m: [3][3]f64) -> Rgb {
	return Rgb{
		row[0]*m[0][0] + row[1]*m[0][1] + row[2]*m[0][2],
		row[0]*m[1][0] + row[1]*m[1][1] + row[2]*m[1][2],
		row[0]*m[2][0] + row[1]*m[2][1] + row[2]*m[2][2],
	}
}

@(private = "package")
hct_sanitize_radians :: proc "contextless" (angle: f64) -> f64 {
	return math.mod(angle + math.PI * 8.0, math.PI * 2.0)
}

@(private = "package")
hct_chromatic_adaptation :: proc "contextless" (component: f64) -> f64 {
	af := math.pow(abs(component), 0.42)
	return signum(component) * 400.0 * af / (af + 27.13)
}

@(private = "package")
hct_hue_of :: proc "contextless" (linrgb: Rgb) -> f64 {
	scaled := hct_mat_mul(linrgb, HCT_SCALED_DISCOUNT_FROM_LINRGB)
	r_a := hct_chromatic_adaptation(scaled[0])
	g_a := hct_chromatic_adaptation(scaled[1])
	b_a := hct_chromatic_adaptation(scaled[2])
	a := (11.0 * r_a + -12.0 * g_a + b_a) / 11.0
	b := (r_a + g_a - 2.0 * b_a) / 9.0
	return math.atan2(b, a)
}

@(private = "package")
hct_are_in_cyclic_order :: proc "contextless" (a, b, c: f64) -> bool {
	delta_ab := hct_sanitize_radians(b - a)
	delta_ac := hct_sanitize_radians(c - a)
	return delta_ab < delta_ac
}

@(private = "package")
hct_nth_vertex :: proc "contextless" (y: f64, n: int) -> Rgb {
	k_r := HCT_Y_FROM_LINRGB[0]
	k_g := HCT_Y_FROM_LINRGB[1]
	k_b := HCT_Y_FROM_LINRGB[2]
	coord_a := (n % 4) <= 1 ? 0.0 : 100.0
	coord_b := (n % 2) == 0 ? 0.0 : 100.0
	if n < 4 {
		g := coord_a
		b := coord_b
		r := (y - g * k_g - b * k_b) / k_r
		if 0.0 <= r && r <= 100.0 { return Rgb{r, g, b} }
		return Rgb{-1, -1, -1}
	} else if n < 8 {
		b := coord_a
		r := coord_b
		g := (y - r * k_r - b * k_b) / k_g
		if 0.0 <= g && g <= 100.0 { return Rgb{r, g, b} }
		return Rgb{-1, -1, -1}
	} else {
		r := coord_a
		g := coord_b
		b := (y - r * k_r - g * k_g) / k_b
		if 0.0 <= b && b <= 100.0 { return Rgb{r, g, b} }
		return Rgb{-1, -1, -1}
	}
}

@(private = "package")
hct_bisect_to_segment :: proc "contextless" (y, target_hue: f64) -> (left, right: Rgb) {
	left = Rgb{-1, -1, -1}
	right = left
	left_hue, right_hue: f64
	initialized := false
	uncut := true
	for n in 0..<12 {
		mid := hct_nth_vertex(y, n)
		if mid[0] < 0 { continue }
		mid_hue := hct_hue_of(mid)
		if !initialized {
			left = mid
			right = mid
			left_hue = mid_hue
			right_hue = mid_hue
			initialized = true
			continue
		}
		if uncut || hct_are_in_cyclic_order(left_hue, mid_hue, right_hue) {
			uncut = false
			if hct_are_in_cyclic_order(left_hue, target_hue, mid_hue) {
				right = mid
				right_hue = mid_hue
			} else {
				left = mid
				left_hue = mid_hue
			}
		}
	}
	return left, right
}

@(private = "package")
hct_midpoint :: proc "contextless" (a, b: Rgb) -> Rgb {
	return Rgb{(a[0] + b[0]) / 2.0, (a[1] + b[1]) / 2.0, (a[2] + b[2]) / 2.0}
}

@(private = "package")
hct_set_coordinate :: proc "contextless" (source: Rgb, coordinate: f64, target: Rgb, axis: int) -> Rgb {
	t := (coordinate - source[axis]) / (target[axis] - source[axis])
	return Rgb{
		source[0] + (target[0] - source[0]) * t,
		source[1] + (target[1] - source[1]) * t,
		source[2] + (target[2] - source[2]) * t,
	}
}

@(private = "package")
hct_bisect_to_limit :: proc "contextless" (y, target_hue: f64) -> Rgb {
	left, right := hct_bisect_to_segment(y, target_hue)
	left_hue := hct_hue_of(left)
	for axis in 0..<3 {
		if left[axis] != right[axis] {
			l_plane := -1.0
			r_plane := 255.0
			if left[axis] < right[axis] {
				l_plane = math.floor(true_delinearized(left[axis]) - 0.5)
				r_plane = math.ceil(true_delinearized(right[axis]) - 0.5)
			} else {
				l_plane = math.ceil(true_delinearized(left[axis]) - 0.5)
				r_plane = math.floor(true_delinearized(right[axis]) - 0.5)
			}
			for _ in 0..<8 {
				if abs(r_plane - l_plane) <= 1.0 { break }
				m_plane := math.floor((l_plane + r_plane) / 2.0)
				idx := int(m_plane)
				if idx < 0 { idx = 0 }
				if idx >= len(HCT_CRITICAL_PLANES) { idx = len(HCT_CRITICAL_PLANES) - 1 }
				mid_plane_coordinate := HCT_CRITICAL_PLANES[idx]
				mid := hct_set_coordinate(left, mid_plane_coordinate, right, axis)
				mid_hue := hct_hue_of(mid)
				if hct_are_in_cyclic_order(left_hue, target_hue, mid_hue) {
					right = mid
					r_plane = m_plane
				} else {
					left = mid
					left_hue = mid_hue
					l_plane = m_plane
				}
			}
		}
	}
	return hct_midpoint(left, right)
}

@(private = "package")
hct_inverse_chromatic_adaptation :: proc "contextless" (adapted: f64) -> f64 {
	adapted_abs := abs(adapted)
	base := max(0.0, 27.13 * adapted_abs / (400.0 - adapted_abs))
	return signum(adapted) * math.pow(base, 1.0 / 0.42)
}

@(private = "package")
hct_find_result_by_j :: proc "contextless" (hue_radians, chroma, y: f64) -> u32 {
	j := math.sqrt(y) * 11.0
	vc := VIEWING_CONDITIONS_DEFAULT
	t_inner_coeff := 1.0 / math.pow(1.64 - math.pow(0.29, vc.n), 0.73)
	e_hue := 0.25 * (math.cos(hue_radians + 2.0) + 3.8)
	p1 := e_hue * (50000.0 / 13.0) * vc.nc * vc.ncb
	h_sin := math.sin(hue_radians)
	h_cos := math.cos(hue_radians)
	for iteration_round in 0..<5 {
		j_normalized := j / 100.0
		alpha := (chroma == 0.0 || j == 0.0) ? 0.0 : chroma / math.sqrt(j_normalized)
		t := math.pow(alpha * t_inner_coeff, 1.0 / 0.9)
		ac := vc.aw * math.pow(j_normalized, 1.0 / vc.c / vc.z)
		p2 := ac / vc.nbb
		gamma := 23.0 * (p2 + 0.305) * t /
			(23.0 * p1 + 11.0 * t * h_cos + 108.0 * t * h_sin)
		a := gamma * h_cos
		b := gamma * h_sin
		r_a := (460.0 * p2 + 451.0 * a + 288.0 * b) / 1403.0
		g_a := (460.0 * p2 - 891.0 * a - 261.0 * b) / 1403.0
		b_a := (460.0 * p2 - 220.0 * a - 6300.0 * b) / 1403.0
		r_c_scaled := hct_inverse_chromatic_adaptation(r_a)
		g_c_scaled := hct_inverse_chromatic_adaptation(g_a)
		b_c_scaled := hct_inverse_chromatic_adaptation(b_a)
		linrgb := hct_mat_mul(Rgb{r_c_scaled, g_c_scaled, b_c_scaled}, HCT_LINRGB_FROM_SCALED_DISCOUNT)
		if linrgb[0] < 0 || linrgb[1] < 0 || linrgb[2] < 0 { return 0 }
		k_r := HCT_Y_FROM_LINRGB[0]
		k_g := HCT_Y_FROM_LINRGB[1]
		k_b := HCT_Y_FROM_LINRGB[2]
		fnj := k_r * linrgb[0] + k_g * linrgb[1] + k_b * linrgb[2]
		if fnj <= 0 { return 0 }
		if iteration_round == 4 || abs(fnj - y) < 0.002 {
			if linrgb[0] > 100.01 || linrgb[1] > 100.01 || linrgb[2] > 100.01 { return 0 }
			return argb_from_linrgb(linrgb)
		}
		j = j - (fnj - y) * j / (2.0 * fnj)
	}
	return 0
}

@(private = "package")
hct_solver_solve_to_int :: proc "contextless" (hue_degrees, chroma, lstar: f64) -> u32 {
	if chroma < 0.0001 || lstar < 0.0001 || lstar > 99.9999 {
		return argb_from_lstar(lstar)
	}
	hue := sanitize_degrees_double(hue_degrees)
	hue_rad := hue / 180.0 * math.PI
	y := y_from_lstar(lstar)
	exact := hct_find_result_by_j(hue_rad, chroma, y)
	if exact != 0 { return exact }
	linrgb := hct_bisect_to_limit(y, hue_rad)
	return argb_from_linrgb(linrgb)
}

// --- Contrast helpers (MCU Contrast) ---

@(private = "package")
contrast_ratio_of_tones :: proc "contextless" (tone_a, tone_b: f64) -> f64 {
	a := clamp(tone_a, 0.0, 100.0)
	b := clamp(tone_b, 0.0, 100.0)
	return contrast_ratio_of_ys(y_from_lstar(a), y_from_lstar(b))
}

@(private = "package")
contrast_ratio_of_ys :: proc "contextless" (y1, y2: f64) -> f64 {
	lighter := y1 > y2 ? y1 : y2
	darker := lighter == y2 ? y1 : y2
	return (lighter + 5.0) / (darker + 5.0)
}

@(private = "package")
contrast_lighter :: proc "contextless" (tone, ratio: f64) -> f64 {
	if tone < 0.0 || tone > 100.0 { return -1.0 }
	dark_y := y_from_lstar(tone)
	light_y := ratio * (dark_y + 5.0) - 5.0
	real_contrast := contrast_ratio_of_ys(light_y, dark_y)
	delta := abs(real_contrast - ratio)
	if real_contrast < ratio && delta > 0.04 { return -1.0 }
	return_value := lstar_from_y(light_y) + 0.4
	if return_value < 0.0 || return_value > 100.0 { return -1.0 }
	return return_value
}

@(private = "package")
contrast_darker :: proc "contextless" (tone, ratio: f64) -> f64 {
	if tone < 0.0 || tone > 100.0 { return -1.0 }
	light_y := y_from_lstar(tone)
	dark_y := ((light_y + 5.0) / ratio) - 5.0
	real_contrast := contrast_ratio_of_ys(light_y, dark_y)
	delta := abs(real_contrast - ratio)
	if real_contrast < ratio && delta > 0.04 { return -1.0 }
	return_value := lstar_from_y(dark_y) - 0.4
	if return_value < 0.0 || return_value > 100.0 { return -1.0 }
	return return_value
}

@(private = "package")
contrast_lighter_unsafe :: proc "contextless" (tone, ratio: f64) -> f64 {
	v := contrast_lighter(tone, ratio)
	return v < 0.0 ? 100.0 : v
}

@(private = "package")
contrast_darker_unsafe :: proc "contextless" (tone, ratio: f64) -> f64 {
	v := contrast_darker(tone, ratio)
	return v < 0.0 ? 0.0 : v
}

@(private = "package")
Contrast_Curve :: struct {
	low, normal, medium, high: f64,
}

@(private = "package")
contrast_curve_get :: proc "contextless" (c: Contrast_Curve, level: f64) -> f64 {
	if level <= -1.0 { return c.low }
	if level < 0.0 { return lerp_f64(c.low, c.normal, level + 1.0) }
	if level < 0.5 { return lerp_f64(c.normal, c.medium, level / 0.5) }
	if level < 1.0 { return lerp_f64(c.medium, c.high, (level - 0.5) / 0.5) }
	return c.high
}

@(private = "package")
disliked_hct :: proc "contextless" (h: Hct) -> bool {
	hue_pass := math.round(h.hue) >= 90.0 && math.round(h.hue) <= 111.0
	chroma_pass := math.round(h.chroma) > 16.0
	tone_pass := math.round(h.tone) < 65.0
	return hue_pass && chroma_pass && tone_pass
}

@(private = "package")
fix_if_disliked_hct :: proc "contextless" (h: Hct) -> Hct {
	if disliked_hct(h) {
		return hct_from_hct(h.hue, h.chroma, 70.0)
	}
	return h
}

// --- Temperature cache (MCU TemperatureCache) for Content/Fidelity ---

@(private = "package")
temperature_raw :: proc "contextless" (argb: u32) -> f64 {
	_, a, b := lab_from_argb(argb)
	hue := sanitize_degrees_double(math.atan2(b, a) * 180.0 / math.PI)
	chroma := math.sqrt(a * a + b * b)
	return -0.5 + 0.02 * math.pow(chroma, 1.07) * math.cos(sanitize_degrees_double(hue - 50.0) * math.PI / 180.0)
}

@(private = "package")
Temperature_Cache :: struct {
	input:      Hct,
	hue_hcts:   [361]Hct,
	hue_temps:  [361]f64,
	input_temp: f64,
	coldest_i:  int, // -1 means input, else hue index
	warmest_i:  int, // -1 means input, else hue index
	built:      bool,
}

@(private = "package")
temp_cache_build :: proc "contextless" (tc: ^Temperature_Cache) {
	if tc.built { return }
	tc.input_temp = temperature_raw(tc.input.argb)
	for hue in 0..=360 {
		h := hct_from_hct(f64(hue), tc.input.chroma, tc.input.tone)
		tc.hue_hcts[hue] = h
		tc.hue_temps[hue] = temperature_raw(h.argb)
	}
	// Mimic stable ascending sort of [hue0..hue360, input]:
	// coldest = first minimum, warmest = last maximum.
	coldest_v := tc.hue_temps[0]
	coldest_i := 0
	for i in 1..=360 {
		if tc.hue_temps[i] < coldest_v {
			coldest_v = tc.hue_temps[i]
			coldest_i = i
		}
	}
	if tc.input_temp < coldest_v {
		coldest_v = tc.input_temp
		coldest_i = -1
	}
	tc.coldest_i = coldest_i

	warmest_v := tc.hue_temps[0]
	warmest_i := 0
	for i in 1..=360 {
		if tc.hue_temps[i] >= warmest_v {
			warmest_v = tc.hue_temps[i]
			warmest_i = i
		}
	}
	if tc.input_temp >= warmest_v {
		warmest_v = tc.input_temp
		warmest_i = -1
	}
	tc.warmest_i = warmest_i
	tc.built = true
}

@(private = "package")
temp_cache_temp :: proc "contextless" (tc: ^Temperature_Cache, hue_idx: int) -> f64 {
	return tc.hue_temps[hue_idx]
}

@(private = "package")
temp_cache_relative_temp :: proc "contextless" (tc: ^Temperature_Cache, hue_idx: int) -> f64 {
	temp_cache_build(tc)
	cold := tc.coldest_i == -1 ? tc.input_temp : tc.hue_temps[tc.coldest_i]
	warm := tc.warmest_i == -1 ? tc.input_temp : tc.hue_temps[tc.warmest_i]
	rng := warm - cold
	if rng == 0.0 { return 0.5 }
	t := hue_idx == -1 ? tc.input_temp : tc.hue_temps[hue_idx]
	return (t - cold) / rng
}

@(private = "package")
temp_cache_complement :: proc "contextless" (tc: ^Temperature_Cache) -> Hct {
	temp_cache_build(tc)
	coldest_hue := tc.coldest_i == -1 ? tc.input.hue : tc.hue_hcts[tc.coldest_i].hue
	coldest_temp := tc.coldest_i == -1 ? tc.input_temp : tc.hue_temps[tc.coldest_i]
	warmest_hue := tc.warmest_i == -1 ? tc.input.hue : tc.hue_hcts[tc.warmest_i].hue
	warmest_temp := tc.warmest_i == -1 ? tc.input_temp : tc.hue_temps[tc.warmest_i]
	rng := warmest_temp - coldest_temp
	start_hue_is_cold := temp_is_between(tc.input.hue, coldest_hue, warmest_hue)
	start_hue := start_hue_is_cold ? warmest_hue : coldest_hue
	end_hue := start_hue_is_cold ? coldest_hue : warmest_hue
	smallest_error := 1000.0
	idx := int(math.round(tc.input.hue))
	if idx < 0 { idx = 0 }
	if idx > 360 { idx = 360 }
	answer := tc.hue_hcts[idx]
	comp_rel := 1.0 - temp_cache_relative_temp(tc, -1)
	if rng == 0.0 { return answer }
	for hue_addend := 0.0; hue_addend <= 360.0; hue_addend += 1.0 {
		hue := sanitize_degrees_double(start_hue + hue_addend)
		if !temp_is_between(hue, start_hue, end_hue) { continue }
		pi := int(math.round(hue))
		if pi < 0 { pi = 0 }
		if pi > 360 { pi = 360 }
		possible := tc.hue_hcts[pi]
		ptemp := tc.hue_temps[pi]
		rel := (ptemp - coldest_temp) / rng
		err := abs(comp_rel - rel)
		if err < smallest_error {
			smallest_error = err
			answer = possible
		}
	}
	return answer
}

@(private = "package")
temp_is_between :: proc "contextless" (angle, a, b: f64) -> bool {
	if a < b { return a <= angle && angle <= b }
	return a <= angle || angle <= b
}

@(private = "package")
temp_cache_analogous :: proc "contextless" (tc: ^Temperature_Cache, count, divisions: int, out: []Hct) -> int {
	temp_cache_build(tc)
	if count <= 0 || divisions <= 0 { return 0 }
	start_hue := int(math.round(tc.input.hue))
	if start_hue < 0 { start_hue = 0 }
	if start_hue > 360 { start_hue = 360 }
	start_hct := tc.hue_hcts[start_hue]
	last_temp := temp_cache_relative_temp(tc, start_hue)
	all_colors: [400]Hct
	all_len := 1
	all_colors[0] = start_hct
	absolute_total := 0.0
	for i in 0..<360 {
		hue := sanitize_degrees_int(start_hue + i)
		temp := temp_cache_relative_temp(tc, hue)
		delta := abs(temp - last_temp)
		last_temp = temp
		absolute_total += delta
	}
	hue_addend := 1
	temp_step := absolute_total / f64(divisions)
	total_temp_delta := 0.0
	last_temp = temp_cache_relative_temp(tc, start_hue)
	for all_len < divisions && all_len < len(all_colors) {
		hue := sanitize_degrees_int(start_hue + hue_addend)
		temp := temp_cache_relative_temp(tc, hue)
		delta := abs(temp - last_temp)
		total_temp_delta += delta
		desired := f64(all_len) * temp_step
		index_satisfied := total_temp_delta >= desired
		index_addend := 1
		for index_satisfied && all_len < divisions {
			all_colors[all_len] = tc.hue_hcts[hue]
			all_len += 1
			desired2 := f64(all_len + index_addend) * temp_step
			index_satisfied = total_temp_delta >= desired2
			index_addend += 1
		}
		last_temp = temp
		hue_addend += 1
		if hue_addend > 360 {
			for all_len < divisions && all_len < len(all_colors) {
				all_colors[all_len] = tc.hue_hcts[hue]
				all_len += 1
			}
			break
		}
	}
	answers: [400]Hct
	answers_len := 0
	answers[answers_len] = tc.input
	answers_len += 1
	increase_count := (count - 1) / 2
	for i in 1 ..= increase_count {
		index := -i
		for index < 0 { index += all_len }
		if index >= all_len { index %= all_len }
		// prepend: shift right
		for j := answers_len; j > 0; j -= 1 {
			answers[j] = answers[j - 1]
		}
		answers[0] = all_colors[index]
		answers_len += 1
	}
	decrease_count := count - increase_count - 1
	for i in 1 ..= decrease_count {
		index := i
		for index < 0 { index += all_len }
		if index >= all_len { index %= all_len }
		answers[answers_len] = all_colors[index]
		answers_len += 1
	}
	n := min(answers_len, len(out))
	for i in 0..<n { out[i] = answers[i] }
	return n
}

// --- Tonal palette ---

@(private = "package")
Tone_Cache_Entry :: struct {
	tone: f64,
	argb: u32,
}

@(private = "package")
Tonal_Palette :: struct {
	hue:       f64,
	chroma:    f64,
	cache:     [64]Tone_Cache_Entry,
	cache_len: int,
}

@(private = "package")
tonal_palette :: proc "contextless" (hue, chroma: f64) -> Tonal_Palette {
	return Tonal_Palette{hue = hue, chroma = chroma}
}

@(private = "package")
tonal_palette_tone :: proc "contextless" (p: ^Tonal_Palette, tone: f64) -> u32 {
	for i in 0..<p.cache_len {
		if p.cache[i].tone == tone { return p.cache[i].argb }
	}
	argb := hct_solver_solve_to_int(p.hue, p.chroma, tone)
	if p.cache_len < len(p.cache) {
		p.cache[p.cache_len] = Tone_Cache_Entry{tone = tone, argb = argb}
		p.cache_len += 1
	}
	return argb
}

// --- Dynamic scheme roles ---

@(private = "package")
Role :: enum u8 {
	Primary,
	On_Primary,
	Primary_Container,
	On_Primary_Container,
	Secondary,
	On_Secondary,
	Secondary_Container,
	On_Secondary_Container,
	Tertiary,
	On_Tertiary,
	Tertiary_Container,
	On_Tertiary_Container,
	Error,
	On_Error,
	Error_Container,
	On_Error_Container,
	Background,
	On_Background,
	Surface,
	On_Surface,
	Surface_Variant,
	On_Surface_Variant,
	Outline,
	Outline_Variant,
	Shadow,
	Scrim,
	Inverse_Surface,
	Inverse_On_Surface,
	Inverse_Primary,
	Surface_Tint,
	Primary_Fixed,
	On_Primary_Fixed,
	Primary_Fixed_Dim,
	On_Primary_Fixed_Variant,
	Secondary_Fixed,
	On_Secondary_Fixed,
	Secondary_Fixed_Dim,
	On_Secondary_Fixed_Variant,
	Tertiary_Fixed,
	On_Tertiary_Fixed,
	Tertiary_Fixed_Dim,
	On_Tertiary_Fixed_Variant,
	Surface_Dim,
	Surface_Bright,
	Surface_Container_Lowest,
	Surface_Container_Low,
	Surface_Container,
	Surface_Container_High,
	Surface_Container_Highest,
}

@(private = "package")
Scheme_State :: struct {
	pal_p, pal_s, pal_t, pal_n, pal_nv, pal_e: Tonal_Palette,
	variant:          Scheme_Variant,
	is_dark:          bool,
	contrast_level:   f64,
	source:           Hct,
}

@(private = "package")
is_fidelity_scheme :: proc "contextless" (s: ^Scheme_State) -> bool {
	return s.variant == .Fidelity || s.variant == .Content
}

@(private = "package")
is_monochrome_scheme :: proc "contextless" (s: ^Scheme_State) -> bool {
	return s.variant == .Monochrome
}

@(private = "package")
get_rotated_hue :: proc "contextless" (source_hue: f64, hues: []f64, rotations: []f64) -> f64 {
	if len(rotations) == 1 {
		return sanitize_degrees_double(source_hue + rotations[0])
	}
	for i in 0..<len(hues) - 1 {
		if hues[i] < source_hue && source_hue < hues[i + 1] {
			return sanitize_degrees_double(source_hue + rotations[i])
		}
	}
	return source_hue
}

@(private = "package")
find_desired_chroma_by_tone :: proc "contextless" (hue, chroma, tone: f64, by_decreasing_tone: bool) -> f64 {
	answer := tone
	closest := hct_from_hct(hue, chroma, tone)
	if closest.chroma < chroma {
		chroma_peak := closest.chroma
		for closest.chroma < chroma {
			answer += by_decreasing_tone ? -1.0 : 1.0
			potential := hct_from_hct(hue, chroma, answer)
			if chroma_peak > potential.chroma { break }
			if abs(potential.chroma - chroma) < 0.4 { break }
			potential_delta := abs(potential.chroma - chroma)
			current_delta := abs(closest.chroma - chroma)
			if potential_delta < current_delta {
				closest = potential
			}
			chroma_peak = max(chroma_peak, potential.chroma)
		}
	}
	return answer
}

@(private = "package")
role_palette :: proc "contextless" (s: ^Scheme_State, role: Role) -> ^Tonal_Palette {
	#partial switch role {
	case .Primary, .On_Primary, .Primary_Container, .On_Primary_Container,
	     .Inverse_Primary, .Surface_Tint,
	     .Primary_Fixed, .On_Primary_Fixed, .Primary_Fixed_Dim, .On_Primary_Fixed_Variant:
		return &s.pal_p
	case .Secondary, .On_Secondary, .Secondary_Container, .On_Secondary_Container,
	     .Secondary_Fixed, .On_Secondary_Fixed, .Secondary_Fixed_Dim, .On_Secondary_Fixed_Variant:
		return &s.pal_s
	case .Tertiary, .On_Tertiary, .Tertiary_Container, .On_Tertiary_Container,
	     .Tertiary_Fixed, .On_Tertiary_Fixed, .Tertiary_Fixed_Dim, .On_Tertiary_Fixed_Variant:
		return &s.pal_t
	case .Error, .On_Error, .Error_Container, .On_Error_Container:
		return &s.pal_e
	case .Surface_Variant, .On_Surface_Variant, .Outline, .Outline_Variant:
		return &s.pal_nv
	case .Background, .On_Background, .Surface, .On_Surface, .Inverse_Surface,
	     .Inverse_On_Surface, .Shadow, .Scrim, .Surface_Dim, .Surface_Bright,
	     .Surface_Container_Lowest, .Surface_Container_Low, .Surface_Container,
	     .Surface_Container_High, .Surface_Container_Highest:
		return &s.pal_n
	}
	return &s.pal_n
}

@(private = "package")
role_raw_tone :: proc "contextless" (s: ^Scheme_State, role: Role) -> f64 {
	mono := is_monochrome_scheme(s)
	fid := is_fidelity_scheme(s)
	switch role {
	case .Primary:
		if mono { return s.is_dark ? 100 : 0 }
		return s.is_dark ? 80 : 40
	case .On_Primary:
		if mono { return s.is_dark ? 10 : 90 }
		return s.is_dark ? 20 : 100
	case .Primary_Container:
		if fid { return s.source.tone }
		if mono { return s.is_dark ? 85 : 25 }
		return s.is_dark ? 30 : 90
	case .On_Primary_Container:
		if fid { return foreground_tone(role_raw_tone(s, .Primary_Container), 4.5) }
		if mono { return s.is_dark ? 0 : 100 }
		return s.is_dark ? 90 : 30
	case .Inverse_Primary:
		return s.is_dark ? 40 : 80
	case .Secondary:
		return s.is_dark ? 80 : 40
	case .On_Secondary:
		if mono { return s.is_dark ? 10 : 100 }
		return s.is_dark ? 20 : 100
	case .Secondary_Container:
		initial := s.is_dark ? 30.0 : 90.0
		if mono { return s.is_dark ? 30 : 85 }
		if !fid { return initial }
		return find_desired_chroma_by_tone(s.pal_s.hue, s.pal_s.chroma, initial, !s.is_dark)
	case .On_Secondary_Container:
		if mono { return s.is_dark ? 90 : 10 }
		if !fid { return s.is_dark ? 90 : 30 }
		return foreground_tone(role_raw_tone(s, .Secondary_Container), 4.5)
	case .Tertiary:
		if mono { return s.is_dark ? 90 : 25 }
		return s.is_dark ? 80 : 40
	case .On_Tertiary:
		if mono { return s.is_dark ? 10 : 90 }
		return s.is_dark ? 20 : 100
	case .Tertiary_Container:
		if mono { return s.is_dark ? 60 : 49 }
		if !fid { return s.is_dark ? 30 : 90 }
		proposed_argb := tonal_palette_tone(&s.pal_t, s.source.tone)
		proposed := hct_from_int(proposed_argb)
		return fix_if_disliked_hct(proposed).tone
	case .On_Tertiary_Container:
		if mono { return s.is_dark ? 0 : 100 }
		if !fid { return s.is_dark ? 90 : 30 }
		return foreground_tone(role_raw_tone(s, .Tertiary_Container), 4.5)
	case .Error:
		return s.is_dark ? 80 : 40
	case .On_Error:
		return s.is_dark ? 20 : 100
	case .Error_Container:
		return s.is_dark ? 30 : 90
	case .On_Error_Container:
		if mono { return s.is_dark ? 90 : 10 }
		return s.is_dark ? 90 : 30
	case .Background, .Surface:
		return s.is_dark ? 6 : 98
	case .On_Background:
		return s.is_dark ? 90 : 10
	case .Surface_Dim:
		if s.is_dark { return 6 }
		return contrast_curve_get(Contrast_Curve{87, 87, 80, 75}, s.contrast_level)
	case .Surface_Bright:
		if s.is_dark { return contrast_curve_get(Contrast_Curve{24, 24, 29, 34}, s.contrast_level) }
		return 98
	case .Surface_Container_Lowest:
		if s.is_dark { return contrast_curve_get(Contrast_Curve{4, 4, 2, 0}, s.contrast_level) }
		return 100
	case .Surface_Container_Low:
		if s.is_dark {
			return contrast_curve_get(Contrast_Curve{10, 10, 11, 12}, s.contrast_level)
		}
		return contrast_curve_get(Contrast_Curve{96, 96, 96, 95}, s.contrast_level)
	case .Surface_Container:
		if s.is_dark {
			return contrast_curve_get(Contrast_Curve{12, 12, 16, 20}, s.contrast_level)
		}
		return contrast_curve_get(Contrast_Curve{94, 94, 92, 90}, s.contrast_level)
	case .Surface_Container_High:
		if s.is_dark {
			return contrast_curve_get(Contrast_Curve{17, 17, 21, 25}, s.contrast_level)
		}
		return contrast_curve_get(Contrast_Curve{92, 92, 88, 85}, s.contrast_level)
	case .Surface_Container_Highest:
		if s.is_dark {
			return contrast_curve_get(Contrast_Curve{22, 22, 26, 30}, s.contrast_level)
		}
		return contrast_curve_get(Contrast_Curve{90, 90, 84, 80}, s.contrast_level)
	case .On_Surface:
		return s.is_dark ? 90 : 10
	case .Surface_Variant:
		return s.is_dark ? 30 : 90
	case .On_Surface_Variant:
		return s.is_dark ? 80 : 30
	case .Inverse_Surface:
		return s.is_dark ? 90 : 20
	case .Inverse_On_Surface:
		return s.is_dark ? 20 : 95
	case .Outline:
		return s.is_dark ? 60 : 50
	case .Outline_Variant:
		return s.is_dark ? 30 : 80
	case .Shadow, .Scrim:
		return 0
	case .Surface_Tint:
		return s.is_dark ? 80 : 40
	case .Primary_Fixed:
		return mono ? 40 : 90
	case .Primary_Fixed_Dim:
		return mono ? 30 : 80
	case .On_Primary_Fixed:
		return mono ? 100 : 10
	case .On_Primary_Fixed_Variant:
		return mono ? 90 : 30
	case .Secondary_Fixed:
		return mono ? 80 : 90
	case .Secondary_Fixed_Dim:
		return mono ? 70 : 80
	case .On_Secondary_Fixed:
		return 10
	case .On_Secondary_Fixed_Variant:
		return mono ? 25 : 30
	case .Tertiary_Fixed:
		return mono ? 40 : 90
	case .Tertiary_Fixed_Dim:
		return mono ? 30 : 80
	case .On_Tertiary_Fixed:
		return mono ? 100 : 10
	case .On_Tertiary_Fixed_Variant:
		return mono ? 90 : 30
	}
	return 0
}

@(private = "package")
foreground_tone :: proc "contextless" (bg_tone, ratio: f64) -> f64 {
	lighter_tone := contrast_lighter_unsafe(bg_tone, ratio)
	darker_tone := contrast_darker_unsafe(bg_tone, ratio)
	lighter_ratio := contrast_ratio_of_tones(lighter_tone, bg_tone)
	darker_ratio := contrast_ratio_of_tones(darker_tone, bg_tone)
	prefer_lighter := math.round(bg_tone) < 60.0
	if prefer_lighter {
		negligible := abs(lighter_ratio - darker_ratio) < 0.1 && lighter_ratio < ratio && darker_ratio < ratio
		return (lighter_ratio >= ratio || lighter_ratio >= darker_ratio || negligible) ? lighter_tone : darker_tone
	}
	return (darker_ratio >= ratio || darker_ratio >= lighter_ratio) ? darker_tone : lighter_tone
}

@(private = "package")
role_is_background :: proc "contextless" (role: Role) -> bool {
	#partial switch role {
	case .Background, .Surface, .Surface_Dim, .Surface_Bright,
	     .Surface_Container_Lowest, .Surface_Container_Low, .Surface_Container,
	     .Surface_Container_High, .Surface_Container_Highest,
	     .Surface_Variant, .Surface_Tint, .Primary, .Primary_Container,
	     .Secondary, .Secondary_Container, .Tertiary, .Tertiary_Container,
	     .Error, .Error_Container, .Primary_Fixed, .Primary_Fixed_Dim,
	     .Secondary_Fixed, .Secondary_Fixed_Dim, .Tertiary_Fixed, .Tertiary_Fixed_Dim:
		return true
	}
	return false
}

@(private = "package")
role_highest_surface :: proc "contextless" (s: ^Scheme_State) -> Role {
	return s.is_dark ? .Surface_Bright : .Surface_Dim
}

@(private = "package")
role_background :: proc "contextless" (s: ^Scheme_State, role: Role) -> (Role, bool) {
	#partial switch role {
	case .On_Background: return .Background, true
	case .On_Surface: return role_highest_surface(s), true
	case .On_Surface_Variant: return role_highest_surface(s), true
	case .Inverse_On_Surface: return .Inverse_Surface, true
	case .Outline: return role_highest_surface(s), true
	case .Outline_Variant: return role_highest_surface(s), true
	case .Primary: return role_highest_surface(s), true
	case .On_Primary: return .Primary, true
	case .Primary_Container: return role_highest_surface(s), true
	case .On_Primary_Container: return .Primary_Container, true
	case .Inverse_Primary: return .Inverse_Surface, true
	case .Secondary: return role_highest_surface(s), true
	case .On_Secondary: return .Secondary, true
	case .Secondary_Container: return role_highest_surface(s), true
	case .On_Secondary_Container: return .Secondary_Container, true
	case .Tertiary: return role_highest_surface(s), true
	case .On_Tertiary: return .Tertiary, true
	case .Tertiary_Container: return role_highest_surface(s), true
	case .On_Tertiary_Container: return .Tertiary_Container, true
	case .Error: return role_highest_surface(s), true
	case .On_Error: return .Error, true
	case .Error_Container: return role_highest_surface(s), true
	case .On_Error_Container: return .Error_Container, true
	case .Primary_Fixed: return role_highest_surface(s), true
	case .Primary_Fixed_Dim: return role_highest_surface(s), true
	case .Secondary_Fixed: return role_highest_surface(s), true
	case .Secondary_Fixed_Dim: return role_highest_surface(s), true
	case .Tertiary_Fixed: return role_highest_surface(s), true
	case .Tertiary_Fixed_Dim: return role_highest_surface(s), true
	case .On_Primary_Fixed: return .Primary_Fixed_Dim, true
	case .On_Primary_Fixed_Variant: return .Primary_Fixed_Dim, true
	case .On_Secondary_Fixed: return .Secondary_Fixed_Dim, true
	case .On_Secondary_Fixed_Variant: return .Secondary_Fixed_Dim, true
	case .On_Tertiary_Fixed: return .Tertiary_Fixed_Dim, true
	case .On_Tertiary_Fixed_Variant: return .Tertiary_Fixed_Dim, true
	}
	return role, false
}

@(private = "package")
role_second_background :: proc "contextless" (role: Role) -> (Role, bool) {
	#partial switch role {
	case .On_Primary_Fixed, .On_Primary_Fixed_Variant: return .Primary_Fixed, true
	case .On_Secondary_Fixed, .On_Secondary_Fixed_Variant: return .Secondary_Fixed, true
	case .On_Tertiary_Fixed, .On_Tertiary_Fixed_Variant: return .Tertiary_Fixed, true
	}
	return role, false
}

@(private = "package")
role_contrast_curve :: proc "contextless" (role: Role) -> (Contrast_Curve, bool) {
	#partial switch role {
	case .On_Background: return Contrast_Curve{3, 3, 4.5, 7}, true
	case .On_Surface: return Contrast_Curve{4.5, 7, 11, 21}, true
	case .On_Surface_Variant: return Contrast_Curve{3, 4.5, 7, 11}, true
	case .Inverse_On_Surface: return Contrast_Curve{4.5, 7, 11, 21}, true
	case .Outline: return Contrast_Curve{1.5, 3, 4.5, 7}, true
	case .Outline_Variant: return Contrast_Curve{1, 1, 3, 4.5}, true
	case .Primary: return Contrast_Curve{3, 4.5, 7, 7}, true
	case .On_Primary: return Contrast_Curve{4.5, 7, 11, 21}, true
	case .Primary_Container: return Contrast_Curve{1, 1, 3, 4.5}, true
	case .On_Primary_Container: return Contrast_Curve{3, 4.5, 7, 11}, true
	case .Inverse_Primary: return Contrast_Curve{3, 4.5, 7, 7}, true
	case .Secondary: return Contrast_Curve{3, 4.5, 7, 7}, true
	case .On_Secondary: return Contrast_Curve{4.5, 7, 11, 21}, true
	case .Secondary_Container: return Contrast_Curve{1, 1, 3, 4.5}, true
	case .On_Secondary_Container: return Contrast_Curve{3, 4.5, 7, 11}, true
	case .Tertiary: return Contrast_Curve{3, 4.5, 7, 7}, true
	case .On_Tertiary: return Contrast_Curve{4.5, 7, 11, 21}, true
	case .Tertiary_Container: return Contrast_Curve{1, 1, 3, 4.5}, true
	case .On_Tertiary_Container: return Contrast_Curve{3, 4.5, 7, 11}, true
	case .Error: return Contrast_Curve{3, 4.5, 7, 7}, true
	case .On_Error: return Contrast_Curve{4.5, 7, 11, 21}, true
	case .Error_Container: return Contrast_Curve{1, 1, 3, 4.5}, true
	case .On_Error_Container: return Contrast_Curve{3, 4.5, 7, 11}, true
	case .Primary_Fixed: return Contrast_Curve{1, 1, 3, 4.5}, true
	case .Primary_Fixed_Dim: return Contrast_Curve{1, 1, 3, 4.5}, true
	case .On_Primary_Fixed: return Contrast_Curve{4.5, 7, 11, 21}, true
	case .On_Primary_Fixed_Variant: return Contrast_Curve{3, 4.5, 7, 11}, true
	case .Secondary_Fixed: return Contrast_Curve{1, 1, 3, 4.5}, true
	case .Secondary_Fixed_Dim: return Contrast_Curve{1, 1, 3, 4.5}, true
	case .On_Secondary_Fixed: return Contrast_Curve{4.5, 7, 11, 21}, true
	case .On_Secondary_Fixed_Variant: return Contrast_Curve{3, 4.5, 7, 11}, true
	case .Tertiary_Fixed: return Contrast_Curve{1, 1, 3, 4.5}, true
	case .Tertiary_Fixed_Dim: return Contrast_Curve{1, 1, 3, 4.5}, true
	case .On_Tertiary_Fixed: return Contrast_Curve{4.5, 7, 11, 21}, true
	case .On_Tertiary_Fixed_Variant: return Contrast_Curve{3, 4.5, 7, 11}, true
	}
	return {}, false
}

@(private = "package")
Tone_Delta_Pair :: struct {
	role_a:       Role,
	role_b:       Role,
	delta:        f64,
	polarity:     enum u8 { Nearer, Lighter, Darker },
	stay_together: bool,
}

@(private = "package")
role_tone_delta_pair :: proc "contextless" (role: Role) -> (Tone_Delta_Pair, bool) {
	#partial switch role {
	case .Primary, .Primary_Container:
		return Tone_Delta_Pair{.Primary_Container, .Primary, 10, .Nearer, false}, true
	case .Secondary, .Secondary_Container:
		return Tone_Delta_Pair{.Secondary_Container, .Secondary, 10, .Nearer, false}, true
	case .Tertiary, .Tertiary_Container:
		return Tone_Delta_Pair{.Tertiary_Container, .Tertiary, 10, .Nearer, false}, true
	case .Error, .Error_Container:
		return Tone_Delta_Pair{.Error_Container, .Error, 10, .Nearer, false}, true
	case .Primary_Fixed, .Primary_Fixed_Dim:
		return Tone_Delta_Pair{.Primary_Fixed, .Primary_Fixed_Dim, 10, .Lighter, true}, true
	case .Secondary_Fixed, .Secondary_Fixed_Dim:
		return Tone_Delta_Pair{.Secondary_Fixed, .Secondary_Fixed_Dim, 10, .Lighter, true}, true
	case .Tertiary_Fixed, .Tertiary_Fixed_Dim:
		return Tone_Delta_Pair{.Tertiary_Fixed, .Tertiary_Fixed_Dim, 10, .Lighter, true}, true
	}
	return {}, false
}

@(private = "package")
dynamic_tone_resolve :: proc "contextless" (s: ^Scheme_State, role: Role) -> f64 {
	decreasing_contrast := s.contrast_level < 0
	if pair, has_pair := role_tone_delta_pair(role); has_pair {
		role_a := pair.role_a
		role_b := pair.role_b
		delta := pair.delta
		a_is_nearer := pair.polarity == .Nearer ||
			(pair.polarity == .Lighter && !s.is_dark) ||
			(pair.polarity == .Darker && s.is_dark)
		nearer := a_is_nearer ? role_a : role_b
		farther := a_is_nearer ? role_b : role_a
		am_nearer := role == nearer
		expansion_dir := s.is_dark ? 1.0 : -1.0
		n_curve, _ := role_contrast_curve(nearer)
		f_curve, _ := role_contrast_curve(farther)
		n_contrast := contrast_curve_get(n_curve, s.contrast_level)
		f_contrast := contrast_curve_get(f_curve, s.contrast_level)
		bg_role, _ := role_background(s, role)
		bg_tone := dynamic_tone_resolve(s, bg_role)
		n_initial := role_raw_tone(s, nearer)
		n_tone := n_initial
		if contrast_ratio_of_tones(bg_tone, n_initial) < n_contrast {
			n_tone = foreground_tone(bg_tone, n_contrast)
		}
		f_initial := role_raw_tone(s, farther)
		f_tone := f_initial
		if contrast_ratio_of_tones(bg_tone, f_initial) < f_contrast {
			f_tone = foreground_tone(bg_tone, f_contrast)
		}
		if decreasing_contrast {
			n_tone = foreground_tone(bg_tone, n_contrast)
			f_tone = foreground_tone(bg_tone, f_contrast)
		}
		if (f_tone - n_tone) * expansion_dir >= delta {
			// satisfied
		} else {
			f_tone = clamp(n_tone + delta * expansion_dir, 0.0, 100.0)
			if (f_tone - n_tone) * expansion_dir >= delta {
				// satisfied
			} else {
				n_tone = clamp(f_tone - delta * expansion_dir, 0.0, 100.0)
			}
		}
		if 50 <= n_tone && n_tone < 60 {
			if expansion_dir > 0 {
				n_tone = 60
				f_tone = max(f_tone, n_tone + delta * expansion_dir)
			} else {
				n_tone = 49
				f_tone = min(f_tone, n_tone + delta * expansion_dir)
			}
		} else if 50 <= f_tone && f_tone < 60 {
			if pair.stay_together {
				if expansion_dir > 0 {
					n_tone = 60
					f_tone = max(f_tone, n_tone + delta * expansion_dir)
				} else {
					n_tone = 49
					f_tone = min(f_tone, n_tone + delta * expansion_dir)
				}
			} else {
				if expansion_dir > 0 {
					f_tone = 60
				} else {
					f_tone = 49
				}
			}
		}
		return am_nearer ? n_tone : f_tone
	}

	answer := role_raw_tone(s, role)
	bg_role, has_bg := role_background(s, role)
	if !has_bg { return answer }
	bg_tone := dynamic_tone_resolve(s, bg_role)
	curve, _ := role_contrast_curve(role)
	desired := contrast_curve_get(curve, s.contrast_level)
	if contrast_ratio_of_tones(bg_tone, answer) >= desired {
		// good
	} else {
		answer = foreground_tone(bg_tone, desired)
	}
	if decreasing_contrast {
		answer = foreground_tone(bg_tone, desired)
	}
	if role_is_background(role) && 50 <= answer && answer < 60 {
		if contrast_ratio_of_tones(49, bg_tone) >= desired {
			answer = 49
		} else {
			answer = 60
		}
	}
	if second_role, has_second := role_second_background(role); has_second {
		bg1 := dynamic_tone_resolve(s, bg_role)
		bg2 := dynamic_tone_resolve(s, second_role)
		upper := max(bg1, bg2)
		lower := min(bg1, bg2)
		if contrast_ratio_of_tones(upper, answer) >= desired &&
		   contrast_ratio_of_tones(lower, answer) >= desired {
			return answer
		}
		light_option := contrast_lighter(upper, desired)
		dark_option := contrast_darker(lower, desired)
		prefers_light := math.round(bg1) < 60.0 || math.round(bg2) < 60.0
		if prefers_light {
			return light_option < 0 ? 100 : light_option
		}
		has_light := light_option != -1
		has_dark := dark_option != -1
		if has_light && !has_dark { return light_option }
		if !has_light && !has_dark { return dark_option < 0 ? 0 : dark_option }
		return dark_option < 0 ? 0 : dark_option
	}
	return answer
}

@(private = "package")
role_color :: proc "contextless" (s: ^Scheme_State, role: Role) -> ui.Packed_Color {
	tone := dynamic_tone_resolve(s, role)
	pal := role_palette(s, role)
	return packed_from_argb(tonal_palette_tone(pal, tone))
}
