import Foundation

enum DiffSearchSide: Hashable, Sendable {
    case left
    case right
}

/// One occurrence of a search query inside a `DiffLayout`.
struct DiffSearchMatch: Equatable, Hashable, Sendable {
    /// Index into `DiffLayout.rows`.
    let rowIndex: Int
    let side: DiffSearchSide
    /// UTF-16 offset range inside `DiffCell.text`.
    let range: Range<Int>
}

/// Pre-indexed search results so each visible diff cell looks up its matches in O(1).
struct DiffSearchResult: Equatable, Sendable {
    let query: String
    let caseSensitive: Bool
    let wholeWord: Bool
    let matches: [DiffSearchMatch]
    let matchesByRow: [Int: [DiffSearchMatch]]

    static let empty = DiffSearchResult(query: "", caseSensitive: false, wholeWord: false, matches: [], matchesByRow: [:])

    var isEmpty: Bool { matches.isEmpty }
    var count: Int { matches.count }

    func matches(forRow rowIndex: Int) -> [DiffSearchMatch] {
        matchesByRow[rowIndex] ?? []
    }
}

enum DiffSearch {
    private static let wordCharacters = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_"))

    static func search(
        query: String,
        in layout: DiffLayout,
        sideBySide: Bool,
        caseSensitive: Bool = false,
        wholeWord: Bool = false
    ) -> DiffSearchResult {
        guard !query.isEmpty else {
            return DiffSearchResult(query: "", caseSensitive: caseSensitive, wholeWord: wholeWord, matches: [], matchesByRow: [:])
        }

        let options: NSString.CompareOptions = caseSensitive ? [] : [.caseInsensitive]
        var matches: [DiffSearchMatch] = []
        var byRow: [Int: [DiffSearchMatch]] = [:]

        func scan(_ text: String, rowIndex: Int, side: DiffSearchSide) {
            let ns = text as NSString
            let length = ns.length
            guard length > 0 else { return }
            var searchStart = 0
            while searchStart < length {
                let found = ns.range(of: query, options: options, range: NSRange(location: searchStart, length: length - searchStart))
                guard found.location != NSNotFound, found.length > 0 else { break }
                let lo = found.location
                let hi = found.location + found.length
                if !wholeWord || isWholeWord(in: ns, range: found) {
                    let match = DiffSearchMatch(rowIndex: rowIndex, side: side, range: lo..<hi)
                    matches.append(match)
                    byRow[rowIndex, default: []].append(match)
                }
                searchStart = hi
            }
        }

        for (index, row) in layout.rows.enumerated() {
            if sideBySide {
                if let left = row.left { scan(left.text, rowIndex: index, side: .left) }
                if let right = row.right { scan(right.text, rowIndex: index, side: .right) }
            } else if let cell = row.right ?? row.left {
                scan(cell.text, rowIndex: index, side: row.right != nil ? .right : .left)
            }
        }

        return DiffSearchResult(
            query: query,
            caseSensitive: caseSensitive,
            wholeWord: wholeWord,
            matches: matches,
            matchesByRow: byRow
        )
    }

    private static func isWholeWord(in text: NSString, range: NSRange) -> Bool {
        if range.location > 0 {
            if let scalar = scalarBefore(range.location, in: text), wordCharacters.contains(scalar) {
                return false
            }
        }
        let end = range.location + range.length
        if end < text.length {
            if let scalar = scalarAt(end, in: text), wordCharacters.contains(scalar) {
                return false
            }
        }
        return true
    }

    private static func scalarBefore(_ index: Int, in text: NSString) -> UnicodeScalar? {
        guard index > 0, index <= text.length else { return nil }
        let low = text.character(at: index - 1)
        if (0xDC00...0xDFFF).contains(low), index >= 2 {
            let high = text.character(at: index - 2)
            if (0xD800...0xDBFF).contains(high) {
                let cp = 0x10000 + ((UInt32(high - 0xD800) << 10) | UInt32(low - 0xDC00))
                return UnicodeScalar(cp)
            }
        }
        return UnicodeScalar(low)
    }

    private static func scalarAt(_ index: Int, in text: NSString) -> UnicodeScalar? {
        guard index >= 0, index < text.length else { return nil }
        let high = text.character(at: index)
        if (0xD800...0xDBFF).contains(high), index + 1 < text.length {
            let low = text.character(at: index + 1)
            if (0xDC00...0xDFFF).contains(low) {
                let cp = 0x10000 + ((UInt32(high - 0xD800) << 10) | UInt32(low - 0xDC00))
                return UnicodeScalar(cp)
            }
        }
        return UnicodeScalar(high)
    }
}
