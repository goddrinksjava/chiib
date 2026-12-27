package chiib_icons_cli

// Thin CLI frontend for `chiib:icons/compiler`: reads SVG files, runs strict
// validation/lowering via `icon_compiler.compile_svg`, and writes the generated
// zero-allocation Odin source file.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"
import ic "chiib:icons/compiler"

@(private = "file")
usage :: proc() {
	fmt.eprintln("chiib-icons — compile SVG icons into zero-alloc chiib ui.dl_* Odin code")
	fmt.eprintln("")
	fmt.eprintln("Usage:")
	fmt.eprintln("  chiib-icons --in <dir> --out <file.odin> [options]")
	fmt.eprintln("")
	fmt.eprintln("Options:")
	fmt.eprintln("  --in <dir>          Directory containing .svg files (required)")
	fmt.eprintln("  --out <file>        Output .odin file path (required)")
	fmt.eprintln("  --pkg <name>        Odin package name (default: icons)")
	fmt.eprintln("  --enum <name>       Generated enum type name (default: Icon)")
	fmt.eprintln("  --pick <a,b,c>      Comma-separated icon names (without .svg)")
	fmt.eprintln("  --pick-file <path>  File with one icon name per line (# comments allowed)")
	fmt.eprintln("  --flatness <f32>    Curve flattening tolerance in viewBox units (default: 0.12)")
	fmt.eprintln("  --source <note>     Header comment noting icon pack / license")
}

main :: proc() {
	in_dir := ""
	out_file := ""
	pkg_name := "icons"
	enum_name := "Icon"
	source_note := ""
	flatness: f32 = 0.12
	picks := make([dynamic]string)
	defer delete(picks)

	args := os.args[1:]
	for i := 0; i < len(args); i += 1 {
		a := args[i]
		switch a {
		case "-h", "--help":
			usage()
			os.exit(0)
		case "--in":
			if i + 1 >= len(args) { fmt.eprintln("chiib-icons: missing value for --in"); os.exit(2) }
			i += 1; in_dir = args[i]
		case "--out":
			if i + 1 >= len(args) { fmt.eprintln("chiib-icons: missing value for --out"); os.exit(2) }
			i += 1; out_file = args[i]
		case "--pkg":
			if i + 1 >= len(args) { fmt.eprintln("chiib-icons: missing value for --pkg"); os.exit(2) }
			i += 1; pkg_name = args[i]
		case "--enum":
			if i + 1 >= len(args) { fmt.eprintln("chiib-icons: missing value for --enum"); os.exit(2) }
			i += 1; enum_name = args[i]
		case "--source":
			if i + 1 >= len(args) { fmt.eprintln("chiib-icons: missing value for --source"); os.exit(2) }
			i += 1; source_note = args[i]
		case "--flatness":
			if i + 1 >= len(args) { fmt.eprintln("chiib-icons: missing value for --flatness"); os.exit(2) }
			i += 1
			if v, ok := strconv.parse_f32(args[i]); ok && v > 0 { flatness = v }
		case "--pick":
			if i + 1 >= len(args) { fmt.eprintln("chiib-icons: missing value for --pick"); os.exit(2) }
			i += 1
			for part in strings.split(args[i], ",", context.temp_allocator) {
				t := strings.trim_space(part)
				if len(t) > 0 { append(&picks, t) }
			}
		case "--pick-file":
			if i + 1 >= len(args) { fmt.eprintln("chiib-icons: missing value for --pick-file"); os.exit(2) }
			i += 1
			data, rerr := os.read_entire_file(args[i], context.temp_allocator)
			if rerr != nil {
				fmt.eprintf("chiib-icons: failed to read --pick-file %q: %v\n", args[i], rerr)
				os.exit(1)
			}
			for line in strings.split_lines(string(data), context.temp_allocator) {
				t := strings.trim_space(line)
				if len(t) == 0 || t[0] == '#' { continue }
				append(&picks, t)
			}
		case:
			fmt.eprintf("chiib-icons: unknown argument %q\n", a)
			usage()
			os.exit(2)
		}
	}

	if len(in_dir) == 0 || len(out_file) == 0 {
		usage()
		os.exit(2)
	}

	names := make([dynamic]string)
	defer delete(names)
	if len(picks) > 0 {
		for p in picks {
			append(&names, strings.trim_suffix(p, ".svg"))
		}
	} else {
		infos, derr := os.read_all_directory_by_path(in_dir, context.temp_allocator)
		if derr != nil {
			fmt.eprintf("chiib-icons: failed to read dir %q: %v\n", in_dir, derr)
			os.exit(1)
		}
		for fi in infos {
			if fi.type != .Regular { continue }
			if strings.has_suffix(fi.name, ".svg") {
				append(&names, strings.trim_suffix(fi.name, ".svg"))
			}
		}
	}
	slice.sort(names[:])

	compiled := make([dynamic]ic.Compiled_Icon, 0, len(names))
	defer {
		for &c in compiled { ic.compiled_icon_destroy(&c) }
		delete(compiled)
	}

	total_ops := 0
	total_pts := 0
	failed := false
	for nm in names {
		full, _ := filepath.join({in_dir, fmt.tprintf("%s.svg", nm)}, context.temp_allocator)
		raw, rerr := os.read_entire_file(full, context.temp_allocator)
		if rerr != nil {
			fmt.eprintf("chiib-icons: %s: read error: %v\n", full, rerr)
			failed = true
			continue
		}
		icon, cerr := ic.compile_svg(nm, string(raw), flatness)
		if cerr.kind != .None {
			fmt.eprintf("chiib-icons: %s: [%v] %s\n", full, cerr.kind, cerr.detail)
			ic.compile_error_destroy(&cerr)
			failed = true
			continue
		}
		total_ops += len(icon.ops)
		total_pts += len(icon.pts)
		append(&compiled, icon)
	}
	if failed {
		os.exit(1)
	}

	src, gerr := ic.generate_odin(compiled[:], ic.Codegen_Opts{
		pkg_name    = pkg_name,
		enum_name   = enum_name,
		source_note = source_note,
	})
	if gerr.kind != .None {
		fmt.eprintf("chiib-icons: codegen error [%v]: %s\n", gerr.kind, gerr.detail)
		ic.compile_error_destroy(&gerr)
		os.exit(1)
	}
	defer delete(src)

	if werr := os.write_entire_file(out_file, transmute([]u8)src); werr != nil {
		fmt.eprintf("chiib-icons: failed to write %q: %v\n", out_file, werr)
		os.exit(1)
	}
	fmt.printf("chiib-icons: generated %s (%d icons, %d ops, %d pts)\n", out_file, len(compiled), total_ops, total_pts)
}
