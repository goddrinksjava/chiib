# Test fonts

Arimo (sans-serif) and Cousine (monospace) from Google's Chrome OS Core
Fonts, Regular / Bold / Italic, licensed under the SIL Open Font License 1.1
(`OFL.txt`). Copyright 2010, 2012-2020 Google Inc. / Google LLC.

They are the fonts the test suites shape with (`text.for_tests`), so the
numbers the tests assert do not depend on what the machine has installed
and no test scans the system's fonts.

`LiberationSans-Regular.ttf` is the Liberation Sans face (SIL Open Font
License 1.1, `OFL.txt`). It is the compiled-in fallback face for hosts with no
resolvable system font and the headless face used by text tests.

`DroidSansFallbackFull.ttf` (Droid Sans Fallback, Apache License 2.0,
`APACHE-2.0.txt`; Copyright 2006-2010 Google Corp.) is the CJK fallback face:
no test names it, the glyph lookup finds it for characters the sans face lacks
(the IME tests commit Japanese text).
