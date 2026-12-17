# Diff syntax highlighting

Graph uses its existing Tree-sitter 0.25 runtime and native CoreText renderer. All
parsers and queries ship with the app; opening a diff never downloads grammars or
runs JavaScript. Colouring happens after the first diff preview and is cached by
original source content and language, independently of the theme and tab width.

## Language coverage

The public registry contains 31 languages/formats:

- Swift, Python, JavaScript/JSX, TypeScript, TSX
- C, C++, C#, Objective-C, Go, Rust, Java, Kotlin, Scala, Dart
- Ruby, PHP, Lua, Bash/shell
- HTML, CSS, JSON/JSONC/JSONL/NDJSON, YAML, TOML, XML/SVG, SQL, Markdown
- Dockerfile, Make, CMake, HCL/Terraform

`SyntaxLanguage` contains suffixes, exact filenames, shebang interpreters, and
embedded-language aliases. Filenames such as `CMakeLists.txt`, `Dockerfile.dev`,
`Makefile`, `Gemfile`, and `.zshrc` work without a conventional source extension.
Each side of a diff is detected separately, including when a rename changes the
extension or an extensionless script changes its shebang. Shell dialects use the
Bash grammar; Objective-C++ and SQL dialects are parsed on a best-effort basis.

HTML script/style contents and Markdown code fences, inline markup, and HTML
blocks are highlighted with their own grammars. Make recipes and Dockerfile shell
commands use the Bash grammar. Unknown fence labels retain
their Markdown styling. Vue, Svelte, Astro, SCSS and language-server semantic
tokens are outside this grammar set.

## Query and theme pipeline

`SyntaxGrammar` records native parser factories and ordered query dependencies.
JavaScript loads base, parameter, and JSX queries; TypeScript adds its own query,
and TSX also loads JSX. C++ and Objective-C include the C query. All declared
resources are required, so packaging errors log a diagnostic and leave the file
plain instead of quietly applying an incomplete theme.

`SyntaxToken` resolves capture names from the most specific scope to its parent.
For example, `variable.member.custom` resolves to property, and `keyword.future`
resolves to keyword. Local/injection control captures do not become theme roles.
Inner captures override enclosing strings, and more specific scopes override
generic scopes for the same range. Standard query predicates are handled by
SwiftTreeSitter; the pinned CMake Lua patterns and Objective-C ancestor predicate
are evaluated explicitly instead of being silently ignored.

`Palette+Syntax` provides a light/dark colour for every visible role, including
parameters, builtins, escapes, headings and links. Neutral roles use the system
label colour. The renderer resolves colours when creating visible text layouts;
appearance changes invalidate layouts without reparsing source.

Parsers receive original tabs. `SyntaxSource.displaySpans` remaps UTF-16 ranges to
the diff's expanded display text, including tabs inside strings and text after
emoji. Line limits, a shared time budget, capture limits, cancellation checks and
bounded injection depth keep background work limited. A line over 4,000 UTF-16
units (65,536 for JSON) stays plain while neighbouring lines can still receive colours. Files over
20,000 lines or two million UTF-16 units stay plain.

## Updating grammar sources

The original Swift/TypeScript dependencies remain unchanged. JavaScript/Python
keep their existing local packages. The 26 added grammar packages use small local
SwiftPM manifests with explicit scanners and no additional runtime dependencies.
Generated C parsers are sizeable; only source/header files, queries and notices
needed by the app are retained.

Pins live in `scripts/syntax/grammars.json`. Each `Vendor/*/UPSTREAM.json` records
the repository, exact tag/commit, archive SHA-256, and any adaptations. To reproduce
the checked-in sources and license catalogues:

```sh
python3 scripts/syntax/vendor_grammars.py
xcodegen generate
```

For an intentional pin update, edit the pin and run the script with
`--record-checksums`, then review the generated source/query and license changes.
SQL's upstream archive omits `parser.c`; the update script generates it with the
pinned Tree-sitter CLI 0.25.10 and records its checksum. This update operation uses
Node/npm; normal app builds do not. HCL's upstream archive omits highlight queries,
so Graph supplies `scripts/syntax/queries/hcl.scm`. Kotlin and Markdown query licenses
are preserved alongside their parser licenses. Scala's scanner is compiled through
a wrapper that disables verbose upstream scanner logging in Debug builds.

`SyntaxHighlighterTests` runs a representative token assertion for every bundled
grammar using resources from the built app, plus JSX/TSX, nested languages,
Unicode/tabs, scope precedence, limits and theme coverage. Integration tests check
each side's language, cached Makefile spans and both document layouts. License
tests compare pins, vendored notices and the in-app catalogue.
