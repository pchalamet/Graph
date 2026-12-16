import Foundation

enum DiffChangeKind: Sendable, Hashable { case added, deleted, modified }
enum DiffRowKind: Sendable, Hashable { case unchanged, added, deleted, modified }

/// One side of a row: a real line of the file.
struct DiffCell: Hashable, Sendable {
    let number: Int          // 1-based line number
    let text: String
    var emphasis: [DiffSegment]? = nil
    /// Syntax highlighting runs (UTF-16 offsets into `text`); `nil` when highlighting is off or unsupported.
    var syntax: [SyntaxSpan]? = nil
}

struct DiffRow: Identifiable, Hashable, Sendable {
    let id: Int
    let kind: DiffRowKind
    let left: DiffCell?
    let right: DiffCell?
    /// Index into `DiffDocument.blocks` for changed rows.
    let block: Int?
    let indexInBlock: Int
}

/// A contiguous change (used for navigation, connectors and tinting).
struct DiffBlock: Identifiable, Hashable, Sendable {
    let id: Int
    let kind: DiffChangeKind
    /// Rows in the side-by-side layout.
    let rows: Range<Int>
    /// Rows in the unified layout.
    let unifiedRows: Range<Int>
    let leftCount: Int
    let rightCount: Int
}

/// A list of rows plus the unchanged runs that may be folded.
struct DiffLayout: Sendable {
    let rows: [DiffRow]
    let collapsible: [Range<Int>]

    func displayItems(expanded: Set<Int>) -> [DiffDisplayItem] {
        var items: [DiffDisplayItem] = []
        items.reserveCapacity(rows.count)
        var r = 0
        var c = 0
        while r < rows.count {
            if c < collapsible.count, collapsible[c].lowerBound == r {
                if expanded.contains(c) {
                    for i in collapsible[c] { items.append(.row(i)) }
                } else {
                    items.append(.collapsed(c))
                }
                r = collapsible[c].upperBound
                c += 1
            } else {
                items.append(.row(r)); r += 1
            }
        }
        return items
    }

    static func collapsibleRanges(_ rows: [DiffRow], context: Int, minimum: Int) -> [Range<Int>] {
        guard rows.contains(where: { $0.block != nil }) else { return [] }
        var out: [Range<Int>] = []
        var i = 0
        while i < rows.count {
            guard rows[i].block == nil else { i += 1; continue }
            let s = i
            while i < rows.count, rows[i].block == nil { i += 1 }
            let e = i
            let lo = s == 0 ? s : s + context
            let hi = e == rows.count ? e : e - context
            if hi - lo >= minimum { out.append(lo..<hi) }
        }
        return out
    }
}

enum DiffDisplayItem: Hashable, Identifiable, Sendable {
    case row(Int)
    case collapsed(Int)
    var id: Self { self }
}

/// Fully aligned diff of two file versions.
struct DiffDocument: Sendable {
    /// Stable across value copies, independent of the view model's publication counter.
    let id = UUID()
    let sideBySide: DiffLayout
    let unified: DiffLayout
    let blocks: [DiffBlock]
    let additions: Int       // added lines that are not paired with a deletion
    let deletions: Int       // deleted lines that are not paired with an addition
    let changes: Int         // paired (modified) lines
    let maxLineLength: Int
    let maxLineNumber: Int

    var isIdentical: Bool { blocks.isEmpty }

    static func build(old: [String], new: [String], ops: [DiffOp],
                      context: Int = 3, minimumCollapse: Int = 4, wordDiff: Bool = true,
                      oldSyntax: [[SyntaxSpan]]? = nil, newSyntax: [[SyntaxSpan]]? = nil) -> DiffDocument {
        var sRows: [DiffRow] = [], uRows: [DiffRow] = [], blocks: [DiffBlock] = []
        sRows.reserveCapacity(max(old.count, new.count))
        uRows.reserveCapacity(old.count + new.count)
        var dels: [Int] = [], ins: [Int] = []
        var additions = 0, deletions = 0, changes = 0
        var maxLen = 0

        func flush() {
            guard !dels.isEmpty || !ins.isEmpty else { return }
            let kind: DiffChangeKind = dels.isEmpty ? .added : (ins.isEmpty ? .deleted : .modified)
            let bi = blocks.count
            let sStart = sRows.count, uStart = uRows.count
            let n = max(dels.count, ins.count)
            var lefts: [DiffCell] = [], rights: [DiffCell] = []
            for r in 0..<n {
                var l: DiffCell? = r < dels.count ? DiffCell(number: dels[r] + 1, text: old[dels[r]], syntax: oldSyntax?[dels[r]]) : nil
                var rr: DiffCell? = r < ins.count ? DiffCell(number: ins[r] + 1, text: new[ins[r]], syntax: newSyntax?[ins[r]]) : nil
                if wordDiff, let a = l, let b = rr, let w = WordDiff.compare(a.text, b.text) {
                    l?.emphasis = w.old; rr?.emphasis = w.new
                }
                let rk: DiffRowKind = (l != nil && rr != nil) ? .modified : (l != nil ? .deleted : .added)
                sRows.append(DiffRow(id: sRows.count, kind: rk, left: l, right: rr, block: bi, indexInBlock: r))
                if let l { lefts.append(l) }
                if let rr { rights.append(rr) }
            }
            var idx = 0
            for l in lefts { uRows.append(DiffRow(id: uRows.count, kind: .deleted, left: l, right: nil, block: bi, indexInBlock: idx)); idx += 1 }
            for r in rights { uRows.append(DiffRow(id: uRows.count, kind: .added, left: nil, right: r, block: bi, indexInBlock: idx)); idx += 1 }
            let paired = min(dels.count, ins.count)
            changes += paired
            deletions += dels.count - paired
            additions += ins.count - paired
            blocks.append(DiffBlock(id: bi, kind: kind, rows: sStart..<sRows.count, unifiedRows: uStart..<uRows.count,
                                    leftCount: dels.count, rightCount: ins.count))
            dels.removeAll(keepingCapacity: true); ins.removeAll(keepingCapacity: true)
        }

        for op in ops {
            switch op {
            case .equal(let o, let n):
                flush()
                let l = DiffCell(number: o + 1, text: old[o], syntax: oldSyntax?[o]), r = DiffCell(number: n + 1, text: new[n], syntax: newSyntax?[n])
                sRows.append(DiffRow(id: sRows.count, kind: .unchanged, left: l, right: r, block: nil, indexInBlock: 0))
                uRows.append(DiffRow(id: uRows.count, kind: .unchanged, left: l, right: r, block: nil, indexInBlock: 0))
            case .delete(let o): dels.append(o)
            case .insert(let n): ins.append(n)
            }
        }
        flush()
        for s in old { maxLen = max(maxLen, s.utf16.count) }
        for s in new { maxLen = max(maxLen, s.utf16.count) }

        return DiffDocument(
            sideBySide: DiffLayout(rows: sRows, collapsible: DiffLayout.collapsibleRanges(sRows, context: context, minimum: minimumCollapse)),
            unified: DiffLayout(rows: uRows, collapsible: DiffLayout.collapsibleRanges(uRows, context: context, minimum: minimumCollapse)),
            blocks: blocks, additions: additions, deletions: deletions, changes: changes,
            maxLineLength: maxLen, maxLineNumber: max(old.count, new.count))
    }

    /// Splits file content into display lines (tabs expanded, CR stripped, trailing newline ignored).
    static func splitLines(_ content: String, tabWidth: Int = AppearanceSnapshot.defaultTabWidth) -> [String] {
        if content.isEmpty { return [] }
        let spaces = String(repeating: " ", count: max(1, tabWidth))
        var lines = content.components(separatedBy: "\n").map { sub -> String in
            var s = sub.hasSuffix("\r") ? String(sub.dropLast()) : String(sub)
            if s.contains("\t") { s = s.replacingOccurrences(of: "\t", with: spaces) }
            return s
        }
        if lines.last == "" { lines.removeLast() }
        return lines
    }
}
