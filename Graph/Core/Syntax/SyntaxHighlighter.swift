import Foundation

/// Produces per-line syntax spans for a whole file.
protocol SyntaxHighlighter: Sendable {
    /// `lines` contain original source, including tabs. Returns one span list per line, or `nil`
    /// when the file can't be highlighted (unsupported, too large, parse timed out).
    func highlight(lines: [String], language: SyntaxLanguage) -> [[SyntaxSpan]]?
}

enum SyntaxLimits {
    static let maxLines = 20_000
    static let maxLineLength = 4_000
    static let maxJSONLineLength = 65_536
    static let maxUTF16 = 2_000_000
    static let parseTimeout: TimeInterval = 1.5
    static let maxCaptures = 500_000
    static let maxInjectionDepth = 3
    static let maxInjections = 256
}

enum SyntaxSource {
    /// Preserve syntax-significant tabs (Make recipes, shell heredocs, Python indentation).
    static func lines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines = text.components(separatedBy: "\n").map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        if lines.last == "" { lines.removeLast() }
        return lines
    }

    /// Matches DiffDocument's fixed-width tab expansion, including tabs inside highlighted runs.
    static func displaySpans(_ spans: [[SyntaxSpan]]?, lines: [String], tabWidth: Int) -> [[SyntaxSpan]]? {
        guard let spans, spans.count == lines.count else { return nil }
        let extra = max(1, tabWidth) - 1
        guard extra > 0 else { return spans }
        return zip(lines, spans).map { line, spans in
            guard line.contains("\t"), !spans.isEmpty else { return spans }
            var offsets = [Int](repeating: 0, count: line.utf16.count + 1)
            var shift = 0
            for (i, unit) in line.utf16.enumerated() {
                offsets[i] = i + shift
                if unit == 9 { shift += extra }
            }
            offsets[offsets.count - 1] = line.utf16.count + shift
            return spans.map { SyntaxSpan(start: offsets[$0.start], length: offsets[$0.end] - offsets[$0.start], token: $0.token) }
        }
    }
}

/// User preference for syntax highlighting (shared with @AppStorage in Settings).
enum SyntaxSettings {
    static let enabledKey = "syntax.enabled"
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }
}
