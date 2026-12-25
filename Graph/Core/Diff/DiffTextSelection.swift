import Foundation

/// A caret position inside a `DiffLayout`: row index plus UTF-16 character offset inside that cell's text.
struct DiffTextPosition: Comparable, Hashable, Sendable {
    let rowIndex: Int
    let column: Int

    static func < (lhs: DiffTextPosition, rhs: DiffTextPosition) -> Bool {
        if lhs.rowIndex != rhs.rowIndex { return lhs.rowIndex < rhs.rowIndex }
        return lhs.column < rhs.column
    }
}

/// Active text selection across one side of a side-by-side diff, or across rows of a unified/blocks diff.
struct DiffTextSelection: Equatable, Sendable {
    enum Scope: Equatable, Sendable {
        case sideBySide(DiffSearchSide)
        case unified
    }

    let scope: Scope
    let anchor: DiffTextPosition
    var head: DiffTextPosition

    var start: DiffTextPosition { min(anchor, head) }
    var end: DiffTextPosition { max(anchor, head) }
    var isEmpty: Bool { anchor == head }

    /// UTF-16 range highlighted on `rowIndex` for `side`, or `nil` if not selected.
    func range(forRow rowIndex: Int, side: DiffSearchSide, textLength: Int) -> Range<Int>? {
        guard !isEmpty else { return nil }
        if case .sideBySide(let allowed) = scope, allowed != side { return nil }
        let s = start, e = end
        guard rowIndex >= s.rowIndex, rowIndex <= e.rowIndex else { return nil }
        let lo = rowIndex == s.rowIndex ? min(max(0, s.column), textLength) : 0
        let hi = rowIndex == e.rowIndex ? min(max(0, e.column), textLength) : textLength
        guard lo < hi || (rowIndex > s.rowIndex && rowIndex < e.rowIndex && textLength == 0) else { return nil }
        return lo..<hi
    }

    /// Extracts the plain selected text from `layout` (excluding line numbers, markers, and the opposite pane).
    func extractText(from layout: DiffLayout) -> String {
        guard !isEmpty, !layout.rows.isEmpty else { return "" }
        let s = start, e = end
        let firstRow = max(0, min(s.rowIndex, layout.rows.count - 1))
        let lastRow = max(firstRow, min(e.rowIndex, layout.rows.count - 1))

        var pieces: [String] = []
        pieces.reserveCapacity(lastRow - firstRow + 1)

        for r in firstRow...lastRow {
            let row = layout.rows[r]
            let cell: DiffCell? = switch scope {
            case .sideBySide(.left): row.left
            case .sideBySide(.right): row.right
            case .unified: row.right ?? row.left
            }
            guard let cell else { continue }
            let ns = cell.text as NSString
            let len = ns.length
            let lo = r == s.rowIndex ? min(max(0, s.column), len) : 0
            let hi = r == e.rowIndex ? min(max(0, e.column), len) : len
            if lo <= hi {
                pieces.append(ns.substring(with: NSRange(location: lo, length: hi - lo)))
            }
        }
        return pieces.joined(separator: "\n")
    }

    /// Computes a double-click word range (UTF-16 offsets) around `column` in `text`,
    /// preserving UTF-16 surrogate pairs for non-BMP Unicode scalars (emoji, CJK Supplementary Planes).
    static func wordRange(at column: Int, in text: String) -> Range<Int> {
        let ns = text as NSString
        let len = ns.length
        guard len > 0 else { return 0..<0 }
        var idx = min(max(0, column), len - 1)
        // If `column` lands on a trailing low surrogate paired with a preceding high surrogate, snap to its start.
        if idx > 0,
           (0xDC00...0xDFFF).contains(ns.character(at: idx)),
           (0xD800...0xDBFF).contains(ns.character(at: idx - 1)) {
            idx -= 1
        }

        let wordSet = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))
        let ws = CharacterSet.whitespaces

        func scalarForward(at i: Int) -> (scalar: UnicodeScalar, width: Int)? {
            guard i >= 0, i < len else { return nil }
            let u1 = ns.character(at: i)
            if (0xD800...0xDBFF).contains(u1), i + 1 < len {
                let u2 = ns.character(at: i + 1)
                if (0xDC00...0xDFFF).contains(u2) {
                    let cp = 0x10000 + ((UInt32(u1 - 0xD800) << 10) | UInt32(u2 - 0xDC00))
                    if let s = UnicodeScalar(cp) { return (s, 2) }
                }
            }
            if let s = UnicodeScalar(u1) { return (s, 1) }
            return nil
        }

        func scalarBackward(before i: Int) -> (scalar: UnicodeScalar, width: Int)? {
            guard i > 0, i <= len else { return nil }
            let uLast = ns.character(at: i - 1)
            if (0xDC00...0xDFFF).contains(uLast), i >= 2 {
                let uHigh = ns.character(at: i - 2)
                if (0xD800...0xDBFF).contains(uHigh) {
                    let cp = 0x10000 + ((UInt32(uHigh - 0xD800) << 10) | UInt32(uLast - 0xDC00))
                    if let s = UnicodeScalar(cp) { return (s, 2) }
                }
            }
            if let s = UnicodeScalar(uLast) { return (s, 1) }
            return nil
        }

        guard let current = scalarForward(at: idx) else {
            return idx..<(min(len, idx + 1))
        }
        var lo = idx
        var hi = min(len, idx + current.width)

        if wordSet.contains(current.scalar) {
            while let prev = scalarBackward(before: lo), wordSet.contains(prev.scalar) {
                lo -= prev.width
            }
            while let next = scalarForward(at: hi), wordSet.contains(next.scalar) {
                hi += next.width
            }
        } else if ws.contains(current.scalar) {
            while let prev = scalarBackward(before: lo), ws.contains(prev.scalar) {
                lo -= prev.width
            }
            while let next = scalarForward(at: hi), ws.contains(next.scalar) {
                hi += next.width
            }
        }
        return lo..<hi
    }
}
