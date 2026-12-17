import Foundation
import OSLog
import SwiftTreeSitter

/// Native parsers are created per job. Immutable, compiled queries are shared between jobs.
final class TreeSitterHighlighter: SyntaxHighlighter, @unchecked Sendable {
    static let shared = TreeSitterHighlighter()
    private static let logger = Logger(subsystem: "com.trongduong.graph", category: "Syntax")

    private struct Grammar {
        let language: Language
        let highlights: Query
        let injections: Query?
    }
    private struct Capture {
        let pattern: Int
        let order: Int
        let range: NSRange
        let token: SyntaxToken
        let specificity: Int
    }

    private let lock = NSLock()
    private var grammars: [SyntaxLanguage: Grammar] = [:]
    private var failed: Set<SyntaxLanguage> = []

    func highlight(lines: [String], language: SyntaxLanguage) -> [[SyntaxSpan]]? {
        guard !lines.isEmpty, lines.count <= SyntaxLimits.maxLines else { return nil }
        let total = lines.reduce(0) { $0 + $1.utf16.count + 1 }
        guard total <= SyntaxLimits.maxUTF16 else { return nil }
        let deadline = ProcessInfo.processInfo.systemUptime + SyntaxLimits.parseTimeout
        // Some grammars (notably Make) terminate statements at a newline. The synthetic final
        // newline has no display span and lets the last line receive the same colours as other lines.
        let text = lines.joined(separator: "\n") + "\n"
        guard let paint = paint(text, language: language, depth: 0, deadline: deadline) else { return nil }

        // Minified JSON commonly puts the entire document on one line.
        let lineLimit = language == .json ? SyntaxLimits.maxJSONLineLength : SyntaxLimits.maxLineLength
        var result: [[SyntaxSpan]] = []
        result.reserveCapacity(lines.count)
        var offset = 0
        for line in lines {
            guard !Self.shouldStop(deadline) else { return nil }
            let length = line.utf16.count
            defer { offset += length + 1 }
            // A minified/generated line can stay plain without removing colours from the other lines.
            guard length <= lineLimit else { result.append([]); continue }
            var spans: [SyntaxSpan] = []
            var i = 0
            while i < length {
                let value = paint[offset + i]
                var end = i + 1
                while end < length, paint[offset + end] == value { end += 1 }
                if let token = SyntaxToken(rawValue: value) {
                    spans.append(SyntaxSpan(start: i, length: end - i, token: token))
                }
                i = end
            }
            result.append(spans)
        }
        return result
    }

    private static func shouldStop(_ deadline: TimeInterval) -> Bool {
        Task.isCancelled || ProcessInfo.processInfo.systemUptime >= deadline
    }

    private func paint(_ text: String, language: SyntaxLanguage, depth: Int, deadline: TimeInterval) -> [UInt8]? {
        guard !Self.shouldStop(deadline), let grammar = grammar(for: language) else { return nil }
        let parser = Parser()
        parser.timeout = max(0.001, deadline - ProcessInfo.processInfo.systemUptime)
        do { try parser.setLanguage(grammar.language) } catch { return nil }
        guard let tree = parser.parse(text), !Self.shouldStop(deadline) else { return nil }

        var captures: [Capture] = []
        let context = SwiftTreeSitter.Predicate.Context(string: text)
        for match in grammar.highlights.execute(in: tree).resolve(with: context) {
            guard !Self.shouldStop(deadline), captures.count < SyntaxLimits.maxCaptures else { return nil }
            guard Self.allowsAdditionalPredicates(match, query: grammar.highlights, context: context) else { continue }
            for capture in match.captures {
                guard let token = SyntaxToken.from(captureName: capture.nameComponents.joined(separator: ".")) else { continue }
                captures.append(Capture(pattern: match.patternIndex, order: captures.count, range: capture.range, token: token,
                                        specificity: capture.nameComponents.count))
            }
        }
        // Inner captures (escapes, interpolations, attributes) override their enclosing capture.
        // For the same range, language-specific queries override the base queries loaded first.
        captures.sort {
            if $0.range.length != $1.range.length { return $0.range.length > $1.range.length }
            if $0.specificity != $1.specificity { return $0.specificity < $1.specificity }
            return $0.pattern != $1.pattern ? $0.pattern < $1.pattern : $0.order < $1.order
        }
        var paint = [UInt8](repeating: 0xFF, count: text.utf16.count)
        for capture in captures {
            guard !Self.shouldStop(deadline) else { return nil }
            let lo = max(0, capture.range.location), hi = min(paint.count, NSMaxRange(capture.range))
            if lo < hi { for i in lo..<hi { paint[i] = capture.token.rawValue } }
        }

        if depth < SyntaxLimits.maxInjectionDepth, let injections = grammar.injections {
            let string = text as NSString
            var count = 0
            for match in injections.execute(in: tree).resolve(with: context) {
                guard !Self.shouldStop(deadline), count < SyntaxLimits.maxInjections else { return nil }
                guard let injection = match.injection(with: context.textProvider),
                      let nestedLanguage = SyntaxLanguage.named(injection.name) else { continue }
                let range = injection.range
                guard range.length > 0, range.location >= 0, NSMaxRange(range) <= paint.count else { continue }
                count += 1
                if let nested = self.paint(string.substring(with: range), language: nestedLanguage, depth: depth + 1, deadline: deadline) {
                    // Reset unstyled embedded text too: a code fence's string colour must not leak into code.
                    for i in nested.indices {
                        if nestedLanguage == .markdownInline, nested[i] == 0xFF { continue }
                        paint[range.location + i] = nested[i] == 0xFF ? SyntaxToken.plain.rawValue : nested[i]
                    }
                }
            }
        }
        return Self.shouldStop(deadline) ? nil : paint
    }

    /// SwiftTreeSitter evaluates standard predicates. These two extensions occur in bundled
    /// CMake/Objective-C queries; ignoring them would colour every matching identifier as a constant/property.
    private static func allowsAdditionalPredicates(_ match: QueryMatch, query: Query, context: SwiftTreeSitter.Predicate.Context) -> Bool {
        for predicate in query.predicates(for: match.patternIndex) {
            guard case .generic(let name, let strings, let captureNames) = predicate else { continue }
            let captures = match.captures.filter { captureNames.contains($0.nameComponents.joined(separator: ".")) }
            switch name {
            case "lua-match?":
                // Translate only the Lua patterns shipped by our pinned queries, not arbitrary Lua programs.
                guard let pattern = strings.first else { return false }
                let expression: String
                switch pattern {
                case "^[%u@][%u%d_]+$": expression = "^[A-Z@][A-Z0-9_]+$"
                case "^#!/": expression = "^#!/"
                default: return false
                }
                guard captures.allSatisfy({ capture in
                    guard let text = context.textProvider(capture.range, capture.node.pointRange) else { return false }
                    return text.range(of: expression, options: .regularExpression) != nil
                }) else { return false }
            case "has-ancestor?":
                guard captures.allSatisfy({ capture in
                    var node = capture.node.parent
                    while let parent = node {
                        if let type = parent.nodeType, strings.contains(type) { return true }
                        node = parent.parent
                    }
                    return false
                }) else { return false }
            default:
                return false
            }
        }
        return true
    }

    private func grammar(for language: SyntaxLanguage) -> Grammar? {
        lock.lock(); defer { lock.unlock() }
        if let grammar = grammars[language] { return grammar }
        if failed.contains(language) { return nil }
        let descriptor = language.grammar
        do {
            var data = Data()
            for file in descriptor.highlights {
                data.append(try Self.queryData(file))
                data.append(Data("\n".utf8))
            }
            let highlights = try Query(language: descriptor.language, data: data)
            let injections = try descriptor.injections.map { try Query(language: descriptor.language, data: Self.queryData($0)) }
            let grammar = Grammar(language: descriptor.language, highlights: highlights, injections: injections)
            grammars[language] = grammar
            return grammar
        } catch {
            failed.insert(language)
            Self.logger.error("Unable to load \(language.rawValue, privacy: .public) queries: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    private static func queryData(_ file: SyntaxGrammar.QueryFile) throws -> Data {
        for base in [Bundle.main.resourceURL, Bundle(for: TreeSitterHighlighter.self).resourceURL].compactMap({ $0 }) {
            for directory in ["queries", "Contents/Resources/queries"] {
                let url = base.appendingPathComponent("\(file.bundle).bundle/\(directory)/\(file.path)")
                if FileManager.default.isReadableFile(atPath: url.path) { return try Data(contentsOf: url) }
            }
        }
        throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: "\(file.bundle)/\(file.path)"])
    }
}
