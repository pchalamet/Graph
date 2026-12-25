import Foundation

/// A run of text inside a line; `emphasized` runs are the parts that changed.
struct DiffSegment: Hashable, Sendable {
    var text: String
    var emphasized: Bool
}

/// Intra-line (token level) diff for paired modified lines.
enum WordDiff {
    /// Splits into identifier/number runs, whitespace runs and single punctuation characters.
    static func tokenize(_ s: String) -> [String] {
        var tokens: [String] = []
        var cur = ""
        var curClass = -1
        for ch in s {
            let cls: Int = (ch.isLetter || ch.isNumber || ch == "_") ? 0 : (ch.isWhitespace ? 1 : 2)
            if cls == 2 {
                if !cur.isEmpty { tokens.append(cur); cur = "" }
                tokens.append(String(ch)); curClass = -1
            } else if cls == curClass {
                cur.append(ch)
            } else {
                if !cur.isEmpty { tokens.append(cur) }
                cur = String(ch); curClass = cls
            }
        }
        if !cur.isEmpty { tokens.append(cur) }
        return tokens
    }

    /// Returns segments for the old and new line. When the lines share too little (or are too long for token-level LCS),
    /// returns `nil` (the whole line is considered changed and no word emphasis is drawn).
    static let maxLineUTF16Length = 2_000
    static let maxTokenCount = 800

    static func compare(_ old: String, _ new: String, minimumSimilarity: Double = 0.3) -> (old: [DiffSegment], new: [DiffSegment])? {
        if old == new { return ([DiffSegment(text: old, emphasized: false)], [DiffSegment(text: new, emphasized: false)]) }
        if old.utf16.count > maxLineUTF16Length || new.utf16.count > maxLineUTF16Length { return nil }
        let a = tokenize(old), b = tokenize(new)
        if a.count > maxTokenCount || b.count > maxTokenCount { return nil }
        let ops = LineDiff.diff(a, b)
        var oldSegs: [DiffSegment] = [], newSegs: [DiffSegment] = []
        func push(_ segs: inout [DiffSegment], _ text: String, _ emph: Bool) {
            if let last = segs.last, last.emphasized == emph { segs[segs.count - 1].text += text }
            else { segs.append(DiffSegment(text: text, emphasized: emph)) }
        }
        for op in ops {
            switch op {
            case .equal(let i, let j):
                push(&oldSegs, a[i], false); push(&newSegs, b[j], false)
            case .delete(let i): push(&oldSegs, a[i], true)
            case .insert(let j): push(&newSegs, b[j], true)
            }
        }
        let total = max(old.count, new.count)
        let nonWhitespaceCommon = ops.reduce(0) { acc, op in
            if case .equal(let i, _) = op, !a[i].allSatisfy(\.isWhitespace) { return acc + a[i].count }
            return acc
        }
        if total > 0, Double(nonWhitespaceCommon) / Double(total) < minimumSimilarity { return nil }
        return (oldSegs, newSegs)
    }
}
