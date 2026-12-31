package dev

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

// CHIIB_VERSION is the embedded toolchain version (override at build time with
// `-define:CHIIB_VERSION=0.12.0`).
CHIIB_VERSION :: #config(CHIIB_VERSION, "0.12.0")

// DEFAULT_SCHEMA_URL is written into newly scaffolded `chiib.json` manifests
// so editors (VS Code, Zed, etc.) get schema validation and autocomplete.
DEFAULT_SCHEMA_URL :: "https://raw.githubusercontent.com/goddrinksjava/chiib/master/schemas/chiib.schema.json"

// Android_Config holds Android packaging & deployment settings inside
// `chiib.json`. Android permissions, activities, and intent filters live
// directly in the project's editable `AndroidManifest.xml` (referenced by
// `manifest`), not generated from JSON.
Android_Config :: struct {
	pkg:          string   `json:"package,omitempty"`,
	manifest:     string   `json:"manifest,omitempty"`,
	res:          string   `json:"res,omitempty"`,
	version_code: int      `json:"version_code,omitempty"`,
	version_name: string   `json:"version_name,omitempty"`,
	min_sdk:      int      `json:"min_sdk,omitempty"`,
	target_sdk:   int      `json:"target_sdk,omitempty"`,
	abis:         []string `json:"abis,omitempty"`,
}

// Project_Lang is the detected app model of a chiib project.
Project_Lang :: enum {
	Unknown,
	Odin,
	Luau,
}

// Manifest represents a project's `chiib.json` at the workspace/app root.
Manifest :: struct {
	schema:        string         `json:"$schema,omitempty"`,
	chiib_version: string         `json:"chiib_version,omitempty"`,
	name:          string         `json:"name,omitempty"`,
	lang:          string         `json:"lang,omitempty"`,
	entry:         string         `json:"entry,omitempty"`,
	hot:           Maybe(bool)    `json:"hot,omitempty"`,
	backend:       string         `json:"backend,omitempty"`,
	luau_entry:    string         `json:"luau_entry,omitempty"`,
	android:       Android_Config `json:"android,omitempty"`,
}

// manifest_destroy frees all heap strings and slices owned by `m`.
manifest_destroy :: proc(m: ^Manifest, allocator := context.allocator) {
	if m == nil { return }
	delete(m.schema, allocator)
	delete(m.chiib_version, allocator)
	delete(m.name, allocator)
	delete(m.lang, allocator)
	delete(m.entry, allocator)
	delete(m.backend, allocator)
	delete(m.luau_entry, allocator)
	delete(m.android.pkg, allocator)
	delete(m.android.manifest, allocator)
	delete(m.android.res, allocator)
	delete(m.android.version_name, allocator)
	for s in m.android.abis { delete(s, allocator) }
	delete(m.android.abis, allocator)
	m^ = {}
}

// find_manifest walks upward from `start_dir` (or cwd when empty) looking for
// `chiib.json`. Returns `(manifest_path, project_dir, ok)`.
find_manifest :: proc(
	start_dir: string = "",
	allocator := context.allocator,
) -> (manifest_path: string, project_dir: string, ok: bool) {
	cur := start_dir
	if len(cur) == 0 {
		wd, err := os.get_working_directory(context.temp_allocator)
		if err != nil { return "", "", false }
		cur = wd
	} else if !filepath.is_abs(cur) {
		if abs, err := os.get_absolute_path(cur, context.temp_allocator); err == nil {
			cur = abs
		}
	}
	for _ in 0 ..< 16 {
		cand := fmt.tprintf("%s/chiib.json", cur)
		if os.exists(cand) {
			return strings.clone(cand, allocator), strings.clone(cur, allocator), true
		}
		parent := filepath.dir(cur)
		if parent == cur || len(parent) == 0 { break }
		cur = parent
	}
	return "", "", false
}

// manifest_project_lang returns the manifest's app model. Explicit `lang`
// wins; `luau_entry` is the legacy fallback for Luau projects.
manifest_project_lang :: proc(m: ^Manifest) -> Project_Lang {
	if m == nil { return .Unknown }
	if strings.equal_fold(m.lang, "luau") { return .Luau }
	if strings.equal_fold(m.lang, "odin") { return .Odin }
	if len(m.luau_entry) > 0 { return .Luau }
	return .Unknown
}

// detect_app_project_lang resolves a project's app model from its manifest
// (walking upward from `app_dir`), falling back to source inspection for
// projects without an explicit `lang` field.
detect_app_project_lang :: proc(app_dir: string, allocator := context.allocator) -> Project_Lang {
	_ = allocator
	if mp, _, ok := find_manifest(app_dir, context.temp_allocator); ok {
		if m, mok := load_manifest(mp, context.temp_allocator); mok {
			l := manifest_project_lang(&m)
			if l != .Unknown { return l }
		}
	}
	if detect_app_uses_hot(app_dir) { return .Odin }
	if detect_app_uses_luau(app_dir) { return .Luau }
	return .Unknown
}

// load_manifest parses a `chiib.json` file at `path`.
load_manifest :: proc(path: string, allocator := context.allocator) -> (Manifest, bool) {
	data, rerr := os.read_entire_file_from_path(path, context.temp_allocator)
	if rerr != nil { return {}, false }
	m: Manifest
	if uerr := json.unmarshal(data, &m, allocator = allocator); uerr != nil {
		return {}, false
	}
	return m, true
}
