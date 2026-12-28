package dev

// Recursive Luau scripts tree collection and project script-bundle generation.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strings"
import remote "chiib:inspect/remote"

@(private = "file")
walk_luau_dir :: proc(
	abs_dir, rel_prefix: string,
	out: ^[dynamic]remote.Script_File_Dto,
	allocator: mem.Allocator,
) -> (ok: bool, err_msg: string) {
	f, oerr := os.open(abs_dir)
	if oerr != nil { return false, fmt.aprintf("cannot open %s: %v", abs_dir, oerr, allocator = allocator) }
	defer os.close(f)
	entries, rerr := os.read_dir(f, -1, context.temp_allocator)
	if rerr != nil { return false, fmt.aprintf("cannot read %s: %v", abs_dir, rerr, allocator = allocator) }
	// Sort entries by name for deterministic bundles.
	slice.sort_by(entries, proc(a, b: os.File_Info) -> bool { return a.name < b.name })
	for e in entries {
		if e.name == "." || e.name == ".." { continue }
		rel := len(rel_prefix) > 0 ? fmt.tprintf("%s/%s", rel_prefix, e.name) : e.name
		if e.type == .Directory {
			sub_ok, sub_err := walk_luau_dir(e.fullpath, rel, out, allocator)
			if !sub_ok { return false, sub_err }
			continue
		}
		if e.type != .Regular || !strings.has_suffix(e.name, ".luau") { continue }
		data, derr := os.read_entire_file_from_path(e.fullpath, allocator)
		if derr != nil {
			return false, fmt.aprintf("cannot read %s: %v", e.fullpath, derr, allocator = allocator)
		}
		append(out, remote.Script_File_Dto{
			name   = strings.clone(rel, allocator),
			source = string(data),
		})
	}
	return true, ""
}

// collect_luau_scripts recursively collects all `.luau` files under root_dir,
// returning relative POSIX paths and owned sources. Free with
// free_luau_scripts.
collect_luau_scripts :: proc(
	root_dir: string,
	allocator := context.allocator,
) -> (files: []remote.Script_File_Dto, err_msg: string) {
	out := make([dynamic]remote.Script_File_Dto, 0, 8, allocator)
	ok, err := walk_luau_dir(root_dir, "", &out, allocator)
	if !ok {
		free_luau_scripts(out[:], allocator)
		return nil, err
	}
	return out[:], ""
}

// free_luau_scripts frees names/sources and the file slice.
free_luau_scripts :: proc(files: []remote.Script_File_Dto, allocator := context.allocator) {
	for f in files {
		delete(f.name, allocator)
		delete(f.source, allocator)
	}
	delete(files, allocator)
}


@(private = "file")
hash_bytes :: proc(fp: ^u64, data: []u8) {
	for b in data {
		fp^ ~= u64(b)
		fp^ *= 1099511628211
	}
}

@(private = "file")
hash_str :: proc(fp: ^u64, s: string) {
	for i in 0 ..< len(s) { hash_bytes(fp, transmute([]u8)s[i:i+1]) }
}

@(private = "file")
walk_fingerprint :: proc(abs_dir, rel_prefix: string, fp: ^u64) -> bool {
	f, oerr := os.open(abs_dir)
	if oerr != nil { return false }
	defer os.close(f)
	entries, rerr := os.read_dir(f, -1, context.temp_allocator)
	if rerr != nil { return false }
	slice.sort_by(entries, proc(a, b: os.File_Info) -> bool { return a.name < b.name })
	for e in entries {
		if e.name == "." || e.name == ".." { continue }
		rel := len(rel_prefix) > 0 ? fmt.tprintf("%s/%s", rel_prefix, e.name) : e.name
		if e.type == .Directory {
			if !walk_fingerprint(e.fullpath, rel, fp) { return false }
			continue
		}
		if e.type != .Regular || !strings.has_suffix(e.name, ".luau") { continue }
		hash_str(fp, rel)
		hash_bytes(fp, transmute([]u8)fmt.tprintf("|%d|%d", e.size, e.modification_time._nsec))
	}
	return true
}

// luau_scripts_fingerprint returns a deterministic hash of all `.luau` names,
// sizes, and mtimes under root_dir for change-watch loops.
luau_scripts_fingerprint :: proc(root_dir: string) -> (fingerprint: u64, ok: bool) {
	fp: u64 = 1469598103934665603
	if !os.exists(root_dir) { return fp, false }
	if !walk_fingerprint(root_dir, "", &fp) { return fp, false }
	return fp, true
}

@(private = "file")
write_escaped_odin_string :: proc(b: ^strings.Builder, s: string) {
	strings.write_byte(b, '"')
	for i in 0 ..< len(s) {
		switch s[i] {
		case '\\': strings.write_string(b, "\\\\")
		case '"':  strings.write_string(b, "\\\"")
		case '\n': strings.write_string(b, "\\n")
		case '\r': strings.write_string(b, "\\r")
		case '\t': strings.write_string(b, "\\t")
		case:      strings.write_byte(b, s[i])
		}
	}
	strings.write_byte(b, '"')
}

// write_scripts_bundle regenerates `<project_dir>/src/scripts_bundle.odin`
// from the recursive `<project_dir>/scripts/` tree. The generated file embeds
// every .luau source via #load and defines `SCRIPTS : []luau.Script_File`.
write_scripts_bundle :: proc(project_dir: string, allocator := context.allocator) -> (ok: bool, err_msg: string) {
	scripts_dir := fmt.tprintf("%s/scripts", project_dir)
	src_dir := fmt.tprintf("%s/src", project_dir)
	if !os.exists(scripts_dir) {
		return true, ""
	}
	files, cerr := collect_luau_scripts(scripts_dir, allocator)
	if len(cerr) > 0 { return false, cerr }
	defer free_luau_scripts(files, allocator)
	if !os.exists(src_dir) {
		if merr := os.make_directory_all(src_dir); merr != nil {
			return false, fmt.aprintf("cannot create %s: %v", src_dir, merr, allocator = allocator)
		}
	}
	b := strings.builder_make(context.temp_allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "// Code generated by chiib; DO NOT EDIT.\n")
	strings.write_string(&b, "package main\n\n")
	strings.write_string(&b, "import luau \"chiib:luau\"\n\n")
	strings.write_string(&b, "SCRIPTS :: []luau.Script_File{\n")
	for f in files {
		path := fmt.tprintf("../scripts/%s", f.name)
		strings.write_string(&b, "\t{name = ")
		write_escaped_odin_string(&b, f.name)
		strings.write_string(&b, ", source = string(#load(")
		write_escaped_odin_string(&b, path)
		strings.write_string(&b, "))},\n")
	}
	strings.write_string(&b, "}\n")
	out_path := fmt.tprintf("%s/scripts_bundle.odin", src_dir)
	content := strings.to_string(b)
	if werr := os.write_entire_file(out_path, transmute([]u8)content); werr != nil {
		return false, fmt.aprintf("cannot write %s: %v", out_path, werr, allocator = allocator)
	}
	return true, ""
}

// ensure_project_scripts_bundle regenerates the embedded script bundle when
// `app_dir` belongs to a project with a scripts/ directory.
ensure_project_scripts_bundle :: proc(app_dir: string) -> (ok: bool, err_msg: string) {
	mp, pdir, found := find_manifest(app_dir, context.temp_allocator)
	_ = mp
	if !found { return true, "" }
	if !os.exists(fmt.tprintf("%s/scripts", pdir)) { return true, "" }
	return write_scripts_bundle(pdir, context.temp_allocator)
}
