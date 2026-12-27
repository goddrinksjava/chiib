// Thin C-ABI shim over Luau.Analysis (`Luau::Frontend`) for `chiib:luau/analysis`.
//
// Invariant: All C++ exceptions and Luau::Frontend internals stop at this
// boundary. Odin interacts solely via opaque `Chiib_Luau_Checker*` handles and
// plain C diagnostic structs freed via `chiib_luau_checker_free_diags`.

#include "Luau/BuiltinDefinitions.h"
#include "Luau/Config.h"
#include "Luau/Error.h"
#include "Luau/FileResolver.h"
#include "Luau/Frontend.h"
#include "Luau/ToString.h"

#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <memory>
#include <string>
#include <unordered_map>
#include <vector>

namespace {

struct MemoryFileResolver : Luau::FileResolver {
	std::unordered_map<std::string, std::string> sources;

	std::optional<Luau::SourceCode> readSource(const Luau::ModuleName& name) override {
		auto it = sources.find(name);
		if (it == sources.end()) return std::nullopt;
		return Luau::SourceCode{it->second, Luau::SourceCode::Module};
	}

	std::optional<Luau::ModuleInfo> resolveModule(const Luau::ModuleInfo* context, Luau::AstExpr* expr) override {
		return std::nullopt;
	}

	std::string getHumanReadableModuleName(const Luau::ModuleName& name) const override {
		return name;
	}
};

struct StrictConfigResolver : Luau::ConfigResolver {
	Luau::Config cfg;
	StrictConfigResolver() {
		cfg.mode = Luau::Mode::Strict;
	}
	const Luau::Config& getConfig(const Luau::ModuleName& name) const override {
		return cfg;
	}
};

struct Chiib_Luau_Checker {
	MemoryFileResolver resolver;
	StrictConfigResolver config_resolver;
	std::unique_ptr<Luau::Frontend> frontend;

	Chiib_Luau_Checker() {
		Luau::FrontendOptions opts;
		opts.retainFullTypeGraphs = false;
		opts.runLintChecks = true;
		frontend = std::make_unique<Luau::Frontend>(&resolver, &config_resolver, opts);
		Luau::registerBuiltinGlobals(*frontend, frontend->globals);
		Luau::freeze(frontend->globals.globalTypes);
	}
};

char* dup_str(const std::string& s) {
	char* out = static_cast<char*>(std::malloc(s.size() + 1));
	if (out != nullptr) {
		std::memcpy(out, s.data(), s.size());
		out[s.size()] = '\0';
	}
	return out;
}

} // namespace

extern "C" {

struct Chiib_Luau_Diag {
	int32_t     line;     // 1-indexed
	int32_t     col;      // 1-indexed
	int32_t     end_line; // 1-indexed
	int32_t     end_col;  // 1-indexed
	uint8_t     severity; // 0 = error, 1 = warning
	const char* message;
};

Chiib_Luau_Checker* chiib_luau_checker_create() {
	return new (std::nothrow) Chiib_Luau_Checker();
}

void chiib_luau_checker_destroy(Chiib_Luau_Checker* c) {
	delete c;
}

int chiib_luau_checker_load_defs(Chiib_Luau_Checker* c, const char* pkg_name, const char* src, size_t src_len) {
	if (c == nullptr || src == nullptr) return 0;
	Luau::unfreeze(c->frontend->globals.globalTypes);
	auto res = c->frontend->loadDefinitionFile(
		c->frontend->globals,
		c->frontend->globals.globalScope,
		std::string_view(src, src_len),
		pkg_name != nullptr ? std::string(pkg_name) : std::string("@chiib"),
		false
	);
	Luau::freeze(c->frontend->globals.globalTypes);
	return res.success ? 1 : 0;
}

int chiib_luau_checker_check(
	Chiib_Luau_Checker* c,
	const char* mod_name,
	const char* src,
	size_t src_len,
	Chiib_Luau_Diag** out_diags,
	size_t* out_count
) {
	if (out_diags != nullptr) *out_diags = nullptr;
	if (out_count != nullptr) *out_count = 0;
	if (c == nullptr || mod_name == nullptr || src == nullptr) return 0;

	std::string name(mod_name);
	c->resolver.sources[name] = std::string(src, src_len);
	c->frontend->markDirty(name);

	Luau::CheckResult cr = c->frontend->check(name);

	std::vector<Chiib_Luau_Diag> diags;
	diags.reserve(cr.errors.size() + cr.lintResult.errors.size() + cr.lintResult.warnings.size());

	for (const Luau::TypeError& err : cr.errors) {
		Chiib_Luau_Diag d = {};
		d.line = static_cast<int32_t>(err.location.begin.line + 1);
		d.col = static_cast<int32_t>(err.location.begin.column + 1);
		d.end_line = static_cast<int32_t>(err.location.end.line + 1);
		d.end_col = static_cast<int32_t>(err.location.end.column + 1);
		d.severity = 0;
		d.message = dup_str(Luau::toString(err));
		diags.push_back(d);
	}
	for (const Luau::LintWarning& w : cr.lintResult.errors) {
		Chiib_Luau_Diag d = {};
		d.line = static_cast<int32_t>(w.location.begin.line + 1);
		d.col = static_cast<int32_t>(w.location.begin.column + 1);
		d.end_line = static_cast<int32_t>(w.location.end.line + 1);
		d.end_col = static_cast<int32_t>(w.location.end.column + 1);
		d.severity = 0;
		d.message = dup_str(w.text);
		diags.push_back(d);
	}
	for (const Luau::LintWarning& w : cr.lintResult.warnings) {
		Chiib_Luau_Diag d = {};
		d.line = static_cast<int32_t>(w.location.begin.line + 1);
		d.col = static_cast<int32_t>(w.location.begin.column + 1);
		d.end_line = static_cast<int32_t>(w.location.end.line + 1);
		d.end_col = static_cast<int32_t>(w.location.end.column + 1);
		d.severity = 1;
		d.message = dup_str(w.text);
		diags.push_back(d);
	}

	if (!diags.empty() && out_diags != nullptr && out_count != nullptr) {
		auto* arr = static_cast<Chiib_Luau_Diag*>(std::malloc(diags.size() * sizeof(Chiib_Luau_Diag)));
		if (arr != nullptr) {
			std::memcpy(arr, diags.data(), diags.size() * sizeof(Chiib_Luau_Diag));
			*out_diags = arr;
			*out_count = diags.size();
		}
	}
	return 1;
}

void chiib_luau_checker_free_diags(Chiib_Luau_Diag* diags, size_t count) {
	if (diags == nullptr) return;
	for (size_t i = 0; i < count; ++i) {
		std::free(const_cast<char*>(diags[i].message));
	}
	std::free(diags);
}

} // extern "C"
