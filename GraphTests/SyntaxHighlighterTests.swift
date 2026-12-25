import AppKit
import XCTest
@testable import Graph

final class SyntaxHighlighterTests: XCTestCase {
    private let hl = TreeSitterHighlighter.shared

    private func tokens(_ lines: [String], _ lang: SyntaxLanguage) throws -> [[(String, SyntaxToken)]] {
        let spans = try XCTUnwrap(hl.highlight(lines: lines, language: lang))
        XCTAssertEqual(spans.count, lines.count)
        return zip(lines, spans).map { line, ss in
            let u = Array(line.utf16)
            return ss.map { (String(decoding: u[$0.start..<$0.end], as: UTF16.self), $0.token) }
        }
    }

    func testDetectsLanguageFromPath() {
        XCTAssertEqual(SyntaxLanguage.detect(path: "a/B.swift"), .swift)
        XCTAssertEqual(SyntaxLanguage.detect(path: "x.TSX"), .tsx)
        XCTAssertEqual(SyntaxLanguage.detect(path: "x.py"), .python)
        XCTAssertNil(SyntaxLanguage.detect(path: "README"))
    }

    func testMinifiedJSONFilePreview() async throws {
        let json = "{\"data\":\"" + String(repeating: "a", count: 5000) + "\",\"count\":42}"
        for path in ["data.json", "data.jsonl", "data.ndjson"] {
            let doc = try await DiffDocument.filePreview(Data(json.utf8), path: path, tabWidth: 4, highlight: true)
            let spans = try XCTUnwrap(doc?.unified.rows.first?.right?.syntax)
            XCTAssertEqual(spans.map(\.token), [.property, .string, .property, .number])
        }
    }

    func testSyntaxCacheEvictsLeastRecentlyUsedNotFIFO() {
        let cache = SyntaxCache(capacity: 2)
        let k1 = SyntaxCache.key(lines: ["let a = 1"], language: .swift)
        let k2 = SyntaxCache.key(lines: ["let b = 2"], language: .swift)
        let k3 = SyntaxCache.key(lines: ["let c = 3"], language: .swift)

        cache.store([[SyntaxSpan(start: 0, length: 3, token: .keyword)]], for: k1)
        cache.store([[SyntaxSpan(start: 0, length: 3, token: .keyword)]], for: k2)
        // Touch k1 so k2 becomes least-recently-used.
        XCTAssertNotNil(cache.entry(for: k1))
        cache.store([[SyntaxSpan(start: 0, length: 3, token: .keyword)]], for: k3)

        XCTAssertEqual(cache.count, 2)
        XCTAssertNotNil(cache.entry(for: k1), "Recently accessed k1 must survive LRU eviction")
        XCTAssertNil(cache.entry(for: k2), "Least recently used k2 must be evicted")
        XCTAssertNotNil(cache.entry(for: k3))
    }

    func testSwiftKeywordsStringsAndComments() throws {
        let t = try tokens(["import Foundation", "func greet() -> String { \"hi\" } // note"], .swift)
        XCTAssertTrue(t[0].contains { $0.0 == "import" && $0.1 == .keyword })
        XCTAssertTrue(t[1].contains { $0.0 == "func" && $0.1 == .keyword })
        XCTAssertTrue(t[1].contains { $0.0.contains("hi") && $0.1 == .string })
        XCTAssertTrue(t[1].contains { $0.0.hasPrefix("// note") && $0.1 == .comment })
    }

    func testMultilineCommentIsSplitPerLine() throws {
        let t = try tokens(["/* one", "two", "three */ let x = 1"], .swift)
        XCTAssertTrue(t[0].contains { $0.1 == .comment })
        XCTAssertTrue(t[1].contains { $0.0 == "two" && $0.1 == .comment })
        XCTAssertTrue(t[2].contains { $0.0.hasPrefix("three") && $0.1 == .comment })
        XCTAssertTrue(t[2].contains { $0.0 == "let" && $0.1 == .keyword })
    }

    func testOffsetsStayAlignedAfterEmoji() throws {
        let t = try tokens(["let s = \"😀 é\"; let n = 42"], .swift)
        XCTAssertTrue(t[0].contains { $0.0.contains("😀") && $0.1 == .string })
        XCTAssertTrue(t[0].contains { $0.0 == "42" && $0.1 == .number })
    }

    func testPythonTypeScriptJavaScript() throws {
        let py = try tokens(["def f(x):", "    return \"a\"  # c"], .python)
        XCTAssertTrue(py[0].contains { $0.0 == "def" && $0.1 == .keyword })
        XCTAssertTrue(py[1].contains { $0.0.hasPrefix("# c") && $0.1 == .comment })
        let ts = try tokens(["interface A { x: number }", "const y: string = `t`"], .typescript)
        XCTAssertTrue(ts[0].contains { $0.0 == "interface" && $0.1 == .keyword })
        XCTAssertTrue(ts[1].contains { $0.0 == "const" && $0.1 == .keyword })
        let js = try tokens(["export default function f() { return 1 }"], .javascript)
        XCTAssertTrue(js[0].contains { $0.0 == "function" && $0.1 == .keyword })
        let tsx = try tokens(["const a = <div className=\"x\">hi</div>"], .tsx)
        XCTAssertFalse(tsx[0].isEmpty)
    }

    func testLimitsReturnNil() {
        XCTAssertNil(hl.highlight(lines: [], language: .swift))
        XCTAssertNil(hl.highlight(lines: Array(repeating: "", count: SyntaxLimits.maxLines + 1), language: .swift))
        XCTAssertNil(hl.highlight(lines: [String(repeating: "a", count: SyntaxLimits.maxUTF16)], language: .swift))
    }

    func testLongLineDoesNotDisableNeighbouringLines() throws {
        let result = try XCTUnwrap(hl.highlight(lines: ["// " + String(repeating: "a", count: SyntaxLimits.maxLineLength), "let value = 42"], language: .swift))
        XCTAssertTrue(result[0].isEmpty)
        XCTAssertTrue(result[1].contains { $0.token == .keyword })
    }

    func testJSXAndTSXTagsAttributesAndParameters() throws {
        for language in [SyntaxLanguage.javascript, .tsx] {
            let t = try tokens(["function View(props) { return <div className=\"x\">{props.title}</div> }"], language)[0]
            XCTAssertTrue(t.contains { $0.0 == "div" && $0.1 == .tag }, "\(language): \(t)")
            XCTAssertTrue(t.contains { $0.0 == "className" && $0.1 == .attribute }, "\(language): \(t)")
            XCTAssertTrue(t.contains { $0.0 == "props" && $0.1 == .parameter }, "\(language): \(t)")
        }
    }

    func testEveryBundledGrammarLoadsAndColoursRepresentativeCode() throws {
        let fixtures: [SyntaxLanguage: (String, String, SyntaxToken)] = [
            .swift: ("let value = 42", "let", .keyword),
            .python: ("def run(value): return 42", "def", .keyword),
            .javascript: ("const value = 42", "const", .keyword),
            .typescript: ("interface Item { value: number }", "interface", .keyword),
            .tsx: ("const item = <div title=\"hi\" />", "div", .tag),
            .c: ("int main(void) { return 42; }", "return", .keyword),
            .cpp: ("class Item { public: int run() { return 42; } };", "class", .keyword),
            .csharp: ("class Item { public int Run() { return 42; } }", "class", .keyword),
            .go: ("package main\nfunc run() int { return 42 }", "func", .keyword),
            .rust: ("fn run() -> i32 { let value = 42; value }", "fn", .keyword),
            .java: ("class Item { public int run() { return 42; } }", "class", .keyword),
            .kotlin: ("fun run(value: Int): Int { return value }", "fun", .keyword),
            .ruby: ("def run(value)\n  return 42\nend", "def", .keyword),
            .php: ("<?php function run($value) { return 42; }", "function", .keyword),
            .lua: ("local value = 42\nreturn value", "local", .keyword),
            .bash: ("if true; then echo \"hi\"; fi", "if", .keyword),
            .html: ("<div title=\"hi\">hello</div>", "div", .tag),
            .css: (".item { color: red; }", "color", .property),
            .json: ("{\"value\": 42}", "42", .number),
            .yaml: ("value: 42", "42", .number),
            .toml: ("value = 42", "42", .number),
            .xml: ("<item title=\"hi\">hello</item>", "item", .tag),
            .sql: ("SELECT name FROM users WHERE id = 42;", "SELECT", .keyword),
            .markdown: ("# Heading", "Heading", .heading),
            .dockerfile: ("FROM alpine:3.20\nRUN echo hi", "FROM", .keyword),
            .objectiveC: ("@interface Item : NSObject\n@end", "@interface", .keyword),
            .dart: ("class Item { int run() { return 42; } }", "class", .keyword),
            .hcl: ("resource \"test\" \"item\" { value = 42 }", "42", .number),
            .make: ("all:\n\techo \"hi\"", "hi", .string),
            .cmake: ("set(VALUE \"hi\")", "set", .builtin),
            .scala: ("object Item { def run(): Int = 42 }", "def", .keyword),
            .markdownInline: ("Hello [link](https://example.com)", "https://example.com", .link),
        ]
        XCTAssertEqual(Set(fixtures.keys), Set(SyntaxLanguage.allCases))
        // Exercise the app's actual SPM resource bundles, not queries read from the source checkout.
        for language in SyntaxLanguage.allCases {
            let fixture = try XCTUnwrap(fixtures[language])
            let t = try tokens(SyntaxSource.lines(fixture.0), language).flatMap { $0 }
            XCTAssertTrue(t.contains { $0.0.contains(fixture.1) && $0.1 == fixture.2 }, "\(language): \(t)")
        }
    }

    func testFilenamesExtensionsAndShebangs() {
        let cases: [(String, SyntaxLanguage)] = [
            ("src/main.rs", .rust), ("src/main.C", .cpp), ("src/main.cs", .csharp),
            (".github/workflows/ci.yml", .yaml), ("Dockerfile", .dockerfile), ("Dockerfile.dev", .dockerfile),
            ("Containerfile", .dockerfile), ("CMakeLists.txt", .cmake), ("Cargo.lock", .toml),
            ("Makefile", .make), ("Gemfile", .ruby), (".zshrc", .bash), ("icon.SVG", .xml),
        ]
        for (path, language) in cases { XCTAssertEqual(SyntaxLanguage.detect(path: path), language, path) }
        XCTAssertEqual(SyntaxLanguage.detect(path: "script", firstLine: "#!/usr/bin/env -S python3 -u"), .python)
        XCTAssertEqual(SyntaxLanguage.detect(path: "script", firstLine: "#!/bin/bash"), .bash)
        XCTAssertNil(SyntaxLanguage.detect(path: "script", firstLine: "echo python"))
        XCTAssertNil(SyntaxLanguage.detect(path: "README"))
        XCTAssertNil(SyntaxLanguage.detect(path: "script", firstLine: "#!/usr/bin/env unknown"))
        XCTAssertEqual(SyntaxLanguage.named("c++"), .cpp)
        XCTAssertEqual(SyntaxLanguage.named("jsx"), .javascript)
    }

    func testEmbeddedHTMLAndMarkdown() throws {
        let html = try tokens(["<div>😀</div><script>const value = 42;</script><style>.item { color: red; }</style>"], .html)[0]
        XCTAssertTrue(html.contains { $0.0 == "const" && $0.1 == .keyword }, "\(html)")
        XCTAssertTrue(html.contains { $0.0 == "42" && $0.1 == .number }, "\(html)")
        XCTAssertTrue(html.contains { $0.0 == "color" && $0.1 == .property }, "\(html)")
        let md = try tokens(["# Heading", "", "```typescript", "const value: number = 42", "```", "", "[link](https://example.com)"], .markdown)
        XCTAssertTrue(md[3].contains { $0.0 == "const" && $0.1 == .keyword }, "\(md)")
        XCTAssertTrue(md[3].contains { $0.0 == "42" && $0.1 == .number }, "\(md)")
        XCTAssertTrue(md[6].contains { $0.0.contains("https://example.com") && $0.1 == .link }, "\(md)")
    }

    func testSharedThemeAndSpecificScopeFallbacks() throws {
        XCTAssertEqual(SyntaxToken.from(captureName: "variable.member.custom"), .property)
        XCTAssertEqual(SyntaxToken.from(captureName: "variable.parameter"), .parameter)
        XCTAssertEqual(SyntaxToken.from(captureName: "variable.builtin"), .builtin)
        XCTAssertEqual(SyntaxToken.from(captureName: "keyword.future"), .keyword)
        XCTAssertEqual(SyntaxToken.from(captureName: "string.escape"), .escape)
        XCTAssertNil(SyntaxToken.from(captureName: "injection.content"))
        XCTAssertNil(SyntaxToken.from(captureName: "local.definition"))
        for token in SyntaxToken.allCases {
            let color = try XCTUnwrap(Palette.syntaxNSColor(token), "\(token)")
            for name in [NSAppearance.Name.aqua, .darkAqua] {
                let appearance = try XCTUnwrap(NSAppearance(named: name))
                var concrete: NSColor?
                appearance.performAsCurrentDrawingAppearance { concrete = color.usingColorSpace(.sRGB) }
                let resolved = try XCTUnwrap(concrete)
                XCTAssertGreaterThan(resolved.alphaComponent, 0)
                XCTAssertLessThanOrEqual(resolved.alphaComponent, 1)
            }
        }
    }

    func testSourceTabsAndDisplayOffsetsStayAligned() throws {
        let lines = SyntaxSource.lines("\tlet message = \"😀\t\"; let value = 42\r\n")
        let raw = try XCTUnwrap(hl.highlight(lines: lines, language: .swift))
        let display = try XCTUnwrap(SyntaxSource.displaySpans(raw, lines: lines, tabWidth: 4))
        let text = DiffDocument.splitLines(lines.joined(separator: "\n"), tabWidth: 4)[0] as NSString
        XCTAssertTrue(display[0].contains { text.substring(with: NSRange(location: $0.start, length: $0.length)) == "42" && $0.token == .number })
        let make = try tokens(["all:", "\techo \"hi\""], .make)
        XCTAssertTrue(make[1].contains { $0.0.contains("hi") && $0.1 == .string })
    }

    func testSpecificCapturesOverrideEnclosingStringsAndGenericCaptures() throws {
        let json = try tokens([#"{"message": "hello\n"}"#], .json)[0]
        XCTAssertTrue(json.contains { $0.0.contains("message") && $0.1 == .property }, "\(json)")
        XCTAssertTrue(json.contains { $0.0 == #"\n"# && $0.1 == .escape }, "\(json)")
        let cmake = try tokens(["set(ITEM ordinary)", "set(ITEM CONSTANT)"], .cmake)
        XCTAssertFalse(cmake[0].contains { $0.0 == "ordinary" && $0.1 == .constant }, "\(cmake)")
        XCTAssertTrue(cmake[1].contains { $0.0 == "CONSTANT" && $0.1 == .constant }, "\(cmake)")
    }

    func testCancelledWorkDoesNotReturnOrCachePartialColours() async {
        let gate = DispatchSemaphore(value: 0)
        let task = Task.detached {
            gate.wait()
            return TreeSitterHighlighter.shared.highlight(lines: ["const value = 42"], language: .javascript)
        }
        task.cancel()
        gate.signal()
        let result = await task.value
        XCTAssertNil(result)
        XCTAssertNotNil(hl.highlight(lines: ["const value = 42"], language: .javascript))
    }

    func testThemeContrastOnAddedAndDeletedLines() throws {
        func luminance(_ rgb: [CGFloat]) -> CGFloat {
            let linear = rgb.map { $0 <= 0.04045 ? $0 / 12.92 : pow(($0 + 0.055) / 1.055, 2.4) }
            return zip(linear, [CGFloat(0.2126), 0.7152, 0.0722]).reduce(0) { $0 + $1.0 * $1.1 }
        }
        for (name, base) in [(NSAppearance.Name.aqua, CGFloat(0.93)), (.darkAqua, CGFloat(0.12))] {
            let appearance = try XCTUnwrap(NSAppearance(named: name))
            for token in SyntaxToken.allCases {
                var resolved: NSColor?
                appearance.performAsCurrentDrawingAppearance { resolved = Palette.syntaxNSColor(token)?.usingColorSpace(.sRGB) }
                let foreground = try XCTUnwrap(resolved)
                let rgb = [foreground.redComponent, foreground.greenComponent, foreground.blueComponent]
                for tint in [[CGFloat(0.20), 0.70, 0.35], [CGFloat(0.90), 0.30, 0.30]] {
                    let background = tint.map { $0 * 0.16 + base * 0.84 }
                    let backgroundLuminance = luminance(background)
                    let foregroundLuminance = luminance(zip(rgb, background).map { $0 * foreground.alphaComponent + $1 * (1 - foreground.alphaComponent) })
                    let contrast = (max(foregroundLuminance, backgroundLuminance) + 0.05) / (min(foregroundLuminance, backgroundLuminance) + 0.05)
                    XCTAssertGreaterThanOrEqual(contrast, 4.5, "\(name) \(token): \(contrast)")
                }
            }
        }
    }

    func testLargeFileTiming() throws {
        let block = ["import Foundation", "", "struct Item: Hashable {", "    let id: Int", "    var name: String = \"x\"",
                     "    func run(_ n: Int) -> Int { n * 2 } // c", "}", ""]
        let lines = (0..<625).flatMap { _ in block }   // 5,000 lines
        _ = hl.highlight(lines: ["let a = 1"], language: .swift)   // warm-up: loads grammar + query
        let t0 = Date()
        let r = try XCTUnwrap(hl.highlight(lines: lines, language: .swift))
        let ms = Date().timeIntervalSince(t0) * 1000
        print("SPIKE swift 5000 lines: \(Int(ms)) ms, spans=\(r.reduce(0) { $0 + $1.count })")
        XCTAssertLessThan(ms, 1500)
    }
}

final class SyntaxDiffIntegrationTests: XCTestCase {
    func testLoaderDetectsEachSideAndCarriesColoursThroughBothLayouts() async throws {
        let repo = try await TempRepo(initialFiles: ["old.py": "def run(): return 42\n"])
        try repo.write("new.json", "{\"value\": 43}\n")
        let result = await DiffLoader.load(repo: repo.repo,
                                         a: DiffSide(revision: .commit("HEAD"), path: "old.py"),
                                         b: DiffSide(revision: .workingTree, path: "new.json"),
                                         ignoreWhitespace: false, highlight: true)
        guard case .document(let doc, _, _) = result else { return XCTFail("Expected a text diff") }
        for layout in [doc.sideBySide, doc.unified] {
            let left = layout.rows.compactMap(\.left).flatMap { $0.syntax ?? [] }
            let right = layout.rows.compactMap(\.right).flatMap { $0.syntax ?? [] }
            XCTAssertTrue(left.contains { $0.token == .keyword })
            XCTAssertTrue(right.contains { $0.token == .property })
            XCTAssertTrue(right.contains { $0.token == .number })
        }
    }

    func testLoaderUsesRawTabsAndRemapsCachedSpans() async throws {
        let repo = try await TempRepo(initialFiles: ["Makefile": "all:\n\techo \"before\"\n"])
        try repo.write("Makefile", "all:\n\techo \"after😀\"\n")
        for _ in 0..<2 {
            let result = await DiffLoader.load(repo: repo.repo,
                                             a: DiffSide(revision: .commit("HEAD"), path: "Makefile"),
                                             b: DiffSide(revision: .workingTree, path: "Makefile"),
                                             ignoreWhitespace: false, highlight: true)
            guard case .document(let doc, _, _) = result else { return XCTFail("Expected a text diff") }
            let cell = try XCTUnwrap(doc.sideBySide.rows.compactMap(\.right).first { $0.text.contains("after") })
            XCTAssertFalse(cell.text.contains("\t"))
            let text = cell.text as NSString
            XCTAssertTrue(cell.syntax?.contains { span in
                span.token == .string && text.substring(with: NSRange(location: span.start, length: span.length)).contains("after😀")
            } == true)
        }
    }

    func testDocumentCarriesSyntaxPerCell() {
        let old = ["let a = 1", "let b = 2"], new = ["let a = 1", "let b = 3"]
        let hl = TreeSitterHighlighter.shared
        let os = hl.highlight(lines: old, language: .swift), ns = hl.highlight(lines: new, language: .swift)
        let ops = LineDiff.diffLines(old, new, ignoreWhitespace: false)
        let doc = DiffDocument.build(old: old, new: new, ops: ops, oldSyntax: os, newSyntax: ns)
        let rows = doc.sideBySide.rows
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].left?.syntax, os?[0])           // unchanged row
        XCTAssertEqual(rows[1].left?.syntax, os?[1])           // modified: old side
        XCTAssertEqual(rows[1].right?.syntax, ns?[1])          // modified: new side
        XCTAssertTrue(rows[1].right?.syntax?.contains { $0.token == .keyword } == true)
    }

    func testNoSyntaxByDefault() {
        let ops = LineDiff.diffLines(["a"], ["b"], ignoreWhitespace: false)
        let doc = DiffDocument.build(old: ["a"], new: ["b"], ops: ops)
        XCTAssertNil(doc.sideBySide.rows[0].left?.syntax)
    }
}
