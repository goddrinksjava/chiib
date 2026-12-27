// chiib:text — shaping, glyph atlas, and text measurement.
//
// Linux/Android backend: HarfBuzz + FreeType via contained foreign imports
// (system shared libraries on desktop, bundled static archives on Android)
// plus Fontconfig on desktop and NDK ASystemFontIterator on Android for
// system face discovery. Windows backend (slice 10): DirectWrite behind the
// same api. The shared contract is operations + guarantees
// (advances, fallback totality, shared line breaking), never portable
// glyph IDs — glyph indices are face-relative by definition.
package text
