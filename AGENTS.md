# AGENTS.md — chiib (Odin library)

Binding rules for agents working in this repository. The full design lives in
`docs/` here; this file is the enforceable distillation. When this file and a
design doc disagree, the design doc wins and this file is fixed in the same
change.

## Process

- **Design-first, approval only for plan changes.** Agents do not make
  architecture decisions. Ask for approval only when a choice changes
  something in the plan; otherwise ensure the implementation is right
  and won't cause later problems, and ask when unsure. Never pick a
  silent default on a blocked decision — surface the question.
- **Decisions go in `docs/decisions.md`** (append-only). One decision,
  written once, when made. Superseded text stays (it is a log).
- **Bit by bit.** Every slice compiles, runs, and passes its tests.
  No big-bang rewrites; no slice leaves the tree broken.
- **Spikes are throwaway.** Labelled (`spikes/odin-*/`), kept out of the
  core packages, deleted or promoted explicitly. A spike report states
  what was proven, what failed, and the exact commands run.
- **The user is the visual validator.** Never screenshot or judge
  renders. Build, launch, and ask.
- **Library defects get fixed when found**, proven by a failing test
  first. One nobody can reproduce is checked and dropped, not fixed.
  A recorded "known limit" is a defect unless the user decided it.
- **Before a commit:** `odin fmt`-equivalent formatting via
  `scripts/check.sh`, scoped `odin test`, scoped `odin check`. No
  `Co-Authored-By` trailer unless the user asks. Commits only on request.
- **Iterate in dev** (`-o:none`); release (`-o:speed`) only to measure
  or run tests. Batch edits, compile once.

## Code style (binding)

Mirror `core:` conventions, checked against the standard library:

- Packages lowercase (`ui`, `widgets`, `platform/wayland`).
- Types `Camel_Case`; procedures `snake_case`; enum variants
  `Camel_Case`; constants `UPPER_SNAKE_CASE`; struct fields `snake_case`.
- Privacy via `@(private = "file")`, never underscore prefixes.
- **No Rust-isms:** no lifetimes, no `Result`-everywhere, no trait
  objects, no builder-pattern structs, no slice-of-`Option`
  inheritance, no `Box`-everything. Odin idioms: comma-ok returns,
  proc fields, `context.allocator` made explicit where it matters,
  bit_sets, `distinct` ids, `defer`.
- Braces always. No string-class styling of any kind.
- Follow existing package patterns; do not introduce a one-off pattern
  where a sibling package already has one.

## Failure classes

- A **programming error** is fatal: assert in dev, typed report +
  degrade in release. Nothing at run time fixes it; continuing hides it.
- An **expected failure of the environment** (device lost, surface gone,
  optional protocol absent, decode failure) is a first-class result the
  caller handles or shows. Recovery contracts live in `docs/`.
- **Resource exhaustion** degrades visibly (dropped frame, typed error,
  counted) — never silent, never a crash costing user work.

## Unsafe / foreign

- Unsafe is **justified, contained, surfaced** — never forbidden, never
  casual. Every `foreign import` and `unsafe` block lives in its owning
  backend/platform module, carries a header comment stating the
  invariant it upholds, and is flagged to the user before adoption.
- Pure logic stays safe and unit-tested. `ui` and `widgets` contain no
  `foreign` at all; `text` confines its FFI to `text/foreign.odin` +
  backend files; backends and `platform/*` own theirs.
- A dependency's internal unsafe is adopted like any other crate:
  namely, knowingly, with the invariant written down.

## Memory layout rules

- Entity core (`ui.Node`) is **32 bytes, `#align(8)`**, asserted in
  tests. Fields enter it only if a pass reads them for (almost) every
  box. Rare data goes to sparse streams; per-pass data goes to per-pass
  streams. Pass-major means memory layout, not struct field order.
- **No app pointers in the node.** Arbitrary data associates by `key`
  in app-owned memory. The library never stores, copies, or resets app
  data. Per-proc `user` pointers live only in `Custom_Extra` /
  `Layout_Entry`, where a proc actually consumes them.
- Ambient state (alpha, disabled, style, selection) is declaration-time
  scope state resolved at make — never independent per-box options.
- Steady-state zero heap allocation is a tested gate (`odin test`
  counters), including peak retained/transient reporting.

## Documentation rules

- **Real doc comments, no filler.** Every exported proc/struct/enum
  variant: one verb-first summary sentence, then only contract facts a
  caller can get wrong — units, ownership, phase rules, timing
  (previous-frame vs current), failure behavior. No restating the
  signature, no history, no conversational filler ("simply", "just"),
  no tutorials in API docs (tutorials live in `docs/` and examples).
- Every `foreign` block: header stating the invariant and why the
  unsafe is contained there.
- Every non-obvious algorithm: a `docs/design/` note or a block comment
  naming the invariant, not an implementation diary.
- **Design docs are authoritative.** When `docs/design/` disagrees with
  an example or comment, the example/comment is the bug — fix it in the
  same slice. `scripts/check.sh` fails on dead design-doc references.
- Examples are documentation and acceptance tests, written fresh
  against the documented API. Workarounds the docs don't mention are
  design defects to record, not demo cleverness.

## Testing rules

- `odin test` headless suites per package; synthetic-input rigs for
  interaction (key-tier matrix, stall injection, nested overlays).
- Text tests use compiled-in faces (`text.for_tests()`), never system fonts.
- Performance gates are per-pass, distribution-reported (median + min +
  spread over ≥5 process runs, ≥200 warmup iterations), on stress
  workloads — never median-only, never single-run, never untimed warmup
  folded into results. Correct measurement outranks convenient measurement.
- Visual conformance is tolerance-based with named exceptions;
  exact goldens only for deterministic ops. Semantic conformance is exact.

## Hard bans

- No Tailwind-style string classes for styling, ever.
- No deferred-by-stealth: deferred work is recorded in an active plan or
  design doc with a named trigger.
- No screenshots or self-judged renders. The user validates visuals.
- No live state in docs (which backend is current, which unit works):
  read it from the DB/conversation. Docs hold contracts and decisions.
