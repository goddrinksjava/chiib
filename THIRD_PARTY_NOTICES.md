# Third-Party Notices

chiib uses or links against the following open-source projects:

- **Lucide Icons** (ISC License) — Curated vector icons compiled into `chiib:icons` via `tools/chiib-icons`.
- **Luau** (MIT License) — Embedded scripting runtime (`chiib:luau`) and optional static type-checker (`chiib:luau/analysis`), built from pinned upstream source via `scripts/build-luau-shim.sh`.
- **ThorVG** (MIT License) — Optional static SVG / Lottie rasterizer shim (`images/vector_shim/`), built via `scripts/build-vector-shim.sh`.
- **FreeType** (FTL / GPLv2) & **HarfBuzz** (MIT License) — Font rasterization and text shaping (`chiib:text`), dynamically linked on Linux desktop and statically bundled on Android.
- **libpng** (libpng License) — PNG decoding on Android (`scripts/build-android-deps.sh`).
