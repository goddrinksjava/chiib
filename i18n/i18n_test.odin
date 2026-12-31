package i18n

import "core:strings"
import "core:testing"
import app "chiib:app"
import plat "chiib:platform"

@(test)
test_icu4x_plurals_numbers_and_dates :: proc(t: ^testing.T) {
	// Plurals: English (one/other) vs Polish (one/few/many) vs Arabic (zero/one/two/few/many/other).
	testing.expect_value(t, plural_category("en", 1), Plural_Category.One)
	testing.expect_value(t, plural_category("en", 2), Plural_Category.Other)
	testing.expect_value(t, plural_category("ar", 0), Plural_Category.Zero)
	testing.expect_value(t, plural_category("ar", 2), Plural_Category.Two)
	testing.expect_value(t, plural_category("pl", 3), Plural_Category.Few)
	testing.expect_value(t, plural_category("pl", 5), Plural_Category.Many)

	// Numbers: en-US vs de-DE grouping & decimal separator.
	en_i := format_int("en-US", 1234567)
	testing.expect_value(t, en_i, "1,234,567")
	de_i := format_int("de-DE", 1234567)
	testing.expect_value(t, de_i, "1.234.567")

	en_d := format_decimal("en-US", 1234.5, 2)
	testing.expect_value(t, en_d, "1,234.50")
	de_d := format_decimal("de-DE", 1234.5, 2)
	testing.expect_value(t, de_d, "1.234,50")

	// Dates (Gregorian via ICU4X).
	lt := plat.Local_Time{year = 2026, month = 12, day = 31, hour = 14, minute = 30, second = 0}
	en_dt := format_local_time("en-US", lt, .Date_Medium)
	testing.expect(t, strings.contains(en_dt, "2026") && strings.contains(en_dt, "31"))
	es_dt := format_local_time("es-ES", lt, .Date_Long)
	testing.expect(t, strings.contains(es_dt, "2026") && strings.contains(es_dt, "diciembre"))

	// RTL detection.
	testing.expect(t, is_rtl("ar-EG"))
	testing.expect(t, is_rtl("he"))
	testing.expect(t, !is_rtl("en-US"))
}

@(test)
test_fluent_catalog_fallback_plurals_and_spans :: proc(tt: ^testing.T) {
	b: Bundle
	bundle_init(&b, "en")
	defer bundle_destroy(&b)

	EN_FTL :: `
# English catalog
-brand = Chiib
greeting = Hello, { $name }! Welcome to { -brand }.
bookmarks-count = { $count ->
    [one] { $count } bookmark
   *[other] { $count } bookmarks
}
agree-terms = By continuing you agree to our <terms>Terms of Service</terms> and <privacy>Privacy Policy</privacy>.
only-english = Fallback text
`
	ES_FTL :: `
-brand = Chiib
greeting = ¡Hola, { $name }! Bienvenido a { -brand }.
bookmarks-count = { $count ->
    [one] { $count } marcador
   *[other] { $count } marcadores
}
agree-terms = Al continuar aceptas nuestra <privacy>Política de Privacidad</privacy> y <terms>Términos</terms>.
`
	testing.expect(tt, bundle_add_ftl(&b, "en", EN_FTL))
	testing.expect(tt, bundle_add_ftl(&b, "es", ES_FTL))

	// Active locale es-MX falls back to es, and missing key falls back to en!
	bundle_set_locale(&b, "es-MX")
	testing.expect_value(tt, t(&b, "greeting", {{name = "name", value = "Ana"}}), "¡Hola, Ana! Bienvenido a Chiib.")
	testing.expect_value(tt, t(&b, "bookmarks-count", {{name = "count", value = i64(1)}}), "1 marcador")
	testing.expect_value(tt, t(&b, "bookmarks-count", {{name = "count", value = i64(1200)}}), "1,200 marcadores")
	testing.expect_value(tt, t(&b, "only-english"), "Fallback text")
	testing.expect_value(tt, t(&b, "missing-key"), "missing-key")

	// Semantic <tag>...</tag> spans work even when translator reordered tags!
	spans := t_spans(&b, "agree-terms", nil, context.allocator)
	defer spans_destroy(&spans)
	testing.expect_value(tt, len(spans), 5)
	if len(spans) == 5 {
		testing.expect_value(tt, spans[0].tag, "")
		testing.expect_value(tt, spans[1].tag, "privacy")
		testing.expect_value(tt, spans[1].text, "Política de Privacidad")
		testing.expect_value(tt, spans[3].tag, "terms")
		testing.expect_value(tt, spans[3].text, "Términos")
	}

	// Unclosed tags degrade safely to plain text.
	bad := parse_spans("Hello <unclosed world", context.allocator)
	defer spans_destroy(&bad)
	testing.expect_value(tt, len(bad), 1)
	testing.expect_value(tt, bad[0].tag, "")
	testing.expect_value(tt, bad[0].text, "Hello <unclosed world")
}

@(test)
test_i18n_app_install :: proc(tt: ^testing.T) {
	a: app.Context
	app.init(&a)
	defer app.shutdown(&a)

	b := install(&a, {
		default_locale = "en",
		initial_locale = "en-US",
		catalogs = {
			{locale = "en", ftl = "hello = Hi { $who }!"},
		},
	})
	testing.expect(tt, b != nil)
	testing.expect_value(tt, bundle(&a), b)
	testing.expect_value(tt, t(b, "hello", {{name = "who", value = "World"}}), "Hi World!")
}
