import Foundation

/// One hunk of a unified diff, kept as raw lines so it can be re-applied byte for byte.
///
/// Diff text handed to this file is decoded as ISO-8859-1 (a lossless byte <-> character mapping),
/// so patches round-trip files that are not valid UTF-8.
struct RawHunk: Equatable, Sendable, Identifiable {
    let index: Int
    let oldStart: Int
    let oldCount: Int
    let newStart: Int
    let newCount: Int
    let section: String
    /// Body lines including the leading `' '`, `'+'`, `'-'` or `'\'` marker.
    let lines: [String]

    var id: Int { index }
    var additions: Int { lines.reduce(0) { $0 + ($1.first == "+" ? 1 : 0) } }
    var deletions: Int { lines.reduce(0) { $0 + ($1.first == "-" ? 1 : 0) } }

    /// Line number of the first changed line: `old` for a deletion, `new` for an addition (exactly one is set).
    var firstChange: (old: Int?, new: Int?) {
        var o = oldCount == 0 ? oldStart + 1 : oldStart
        var n = newCount == 0 ? newStart + 1 : newStart
        for l in lines {
            switch l.first {
            case "-": return (o, nil)
            case "+": return (nil, n)
            case "\\": continue
            default: o += 1; n += 1
            }
        }
        return (nil, nil)
    }

    /// Maps each index in `lines` to its 1-based `(old, new)` line numbers and marker character.
    func numberedLines() -> [(index: Int, old: Int?, new: Int?, kind: Character)] {
        var o = oldCount == 0 ? oldStart + 1 : oldStart
        var n = newCount == 0 ? newStart + 1 : newStart
        var out: [(index: Int, old: Int?, new: Int?, kind: Character)] = []
        out.reserveCapacity(lines.count)
        for (i, l) in lines.enumerated() {
            switch l.first {
            case "-":
                out.append((i, o, nil, "-"))
                o += 1
            case "+":
                out.append((i, nil, n, "+"))
                n += 1
            case "\\":
                out.append((i, nil, nil, "\\"))
            default:
                out.append((i, o, n, " "))
                o += 1
                n += 1
            }
        }
        return out
    }
}

/// Identifies a single changed (`+` or `-`) line inside a `FileDiffPatch`.
struct HunkLineTarget: Hashable, Sendable {
    let hunkIndex: Int
    let lineIndex: Int
}

/// The header and hunks of the diff of a single file.
struct FileDiffPatch: Equatable, Sendable {
    /// Lines before the first `@@` (`diff --git`, `index`, mode lines, `---`, `+++`).
    var header: [String] = []
    var hunks: [RawHunk] = []
    var isBinary = false
    /// The file has no index entry, so there are no hunks to stage separately.
    var isUntracked = false
}

enum HunkPatch {
    /// Splits the diff of one file into header + hunks. Anything after the first file is ignored.
    static func split(_ diff: String) -> FileDiffPatch {
        var out = FileDiffPatch()
        var lines = diff.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }

        var current: (header: DiffHunk, body: [String])?
        func finish() {
            guard let c = current else { return }
            out.hunks.append(RawHunk(index: out.hunks.count, oldStart: c.header.oldStart, oldCount: c.header.oldCount,
                                     newStart: c.header.newStart, newCount: c.header.newCount,
                                     section: c.header.section, lines: c.body))
            current = nil
        }

        var seenFile = false
        for line in lines {
            if line.hasPrefix("@@"), let h = DiffParser.parseHunkHeader(line) {
                finish()
                current = (h, [])
            } else if current != nil, let f = line.first, f == " " || f == "+" || f == "-" || f == "\\" {
                current!.body.append(line)
            } else if current != nil, line.isEmpty {
                current!.body.append(" ")      // context line whose single space was stripped
            } else if line.hasPrefix("diff --git ") || line.hasPrefix("diff --cc ") {
                if seenFile { break }
                seenFile = true
                finish()
                out.header.append(line)
            } else {
                finish()
                if line.hasPrefix("Binary files ") || line.hasPrefix("GIT binary patch") { out.isBinary = true }
                if out.hunks.isEmpty { out.header.append(line) }
            }
        }
        finish()
        return out
    }

    /// Builds a minimal patch containing just `hunk`.
    ///
    /// `reverse == false` produces a patch to apply forward to the *old* side (stage a worktree hunk);
    /// `reverse == true` one for `git apply -R` against the *new* side (unstage / discard). The start
    /// line of the side being patched is the real one; the other side is derived so the hunk is
    /// self-consistent even when earlier hunks of the file are left out.
    static func patch(header: [String], hunk: RawHunk, reverse: Bool) -> String {
        var body: [String] = []
        var oc = 0, nc = 0
        for l in hunk.lines {
            switch l.first {
            case "+": nc += 1; body.append(l)
            case "-": oc += 1; body.append(l)
            case "\\": body.append(l)
            case " ": oc += 1; nc += 1; body.append(l)
            default: oc += 1; nc += 1; body.append(" " + l)
            }
        }
        let os: Int, ns: Int
        if reverse {
            ns = hunk.newStart
            os = counterpartStart(of: ns, count: nc, otherCount: oc)
        } else {
            os = hunk.oldStart
            ns = counterpartStart(of: os, count: oc, otherCount: nc)
        }
        var text = header.joined(separator: "\n") + "\n"
        text += "@@ -\(os),\(oc) +\(ns),\(nc) @@" + (hunk.section.isEmpty ? "" : " " + hunk.section) + "\n"
        text += body.joined(separator: "\n") + "\n"
        return text
    }

    /// Builds a minimal patch affecting only `selectedLines` (indices into `hunk.lines`).
    ///
    /// - `reverse == false`: forward patch against the `old` side (stage selected lines into the index).
    ///   Unselected `+` lines are dropped; unselected `-` lines become context (`' '`).
    /// - `reverse == true`: reverse patch for `git apply -R` against the `new` side (unstage or discard).
    ///   Unselected `-` lines are dropped; unselected `+` lines become context (`' '`).
    /// Returns `nil` when `selectedLines` contains no `+` or `-` lines of `hunk`.
    static func linePatch(header: [String], hunk: RawHunk, selectedLines: IndexSet, reverse: Bool) -> String? {
        struct TaggedLine {
            let index: Int
            let text: String
            let noNewline: String?
        }

        // Pair each line with any immediately following `\ No newline at end of file` marker.
        var tagged: [TaggedLine] = []
        tagged.reserveCapacity(hunk.lines.count)
        var idx = 0
        while idx < hunk.lines.count {
            let line = hunk.lines[idx]
            if line.first == "\\" {
                idx += 1
                continue
            }
            var marker: String? = nil
            if idx + 1 < hunk.lines.count, hunk.lines[idx + 1].first == "\\" {
                marker = hunk.lines[idx + 1]
            }
            tagged.append(TaggedLine(index: idx, text: line, noNewline: marker))
            idx += marker != nil ? 2 : 1
        }

        struct EmittedLine {
            let text: String
            let noNewline: String?
        }

        var emitted: [EmittedLine] = []
        emitted.reserveCapacity(hunk.lines.count)
        var oc = 0, nc = 0
        var selectedChangeCount = 0

        func emitContext(_ text: String, noNewline: String?) {
            oc += 1; nc += 1
            emitted.append(EmittedLine(text: text, noNewline: noNewline))
        }
        func emitDelete(_ text: String, noNewline: String?) {
            oc += 1; selectedChangeCount += 1
            emitted.append(EmittedLine(text: text, noNewline: noNewline))
        }
        func emitAdd(_ text: String, noNewline: String?) {
            nc += 1; selectedChangeCount += 1
            emitted.append(EmittedLine(text: text, noNewline: noNewline))
        }

        var pos = 0
        while pos < tagged.count {
            let firstChar = tagged[pos].text.first
            if firstChar != "-" && firstChar != "+" {
                let item = tagged[pos]
                let ctx = item.text.first == " " ? item.text : " " + item.text
                emitContext(ctx, noNewline: item.noNewline)
                pos += 1
                continue
            }

            // Collect a contiguous cluster of `-` lines followed by `+` lines.
            var dels: [TaggedLine] = []
            while pos < tagged.count, tagged[pos].text.first == "-" {
                dels.append(tagged[pos])
                pos += 1
            }
            var adds: [TaggedLine] = []
            while pos < tagged.count, tagged[pos].text.first == "+" {
                adds.append(tagged[pos])
                pos += 1
            }

            // Emit paired positions together so staging/discarding line k of a modified block
            // places the replacement at line k rather than shifting past unselected siblings.
            let count = max(dels.count, adds.count)
            for k in 0..<count {
                if k < dels.count {
                    let d = dels[k]
                    if selectedLines.contains(d.index) {
                        emitDelete(d.text, noNewline: d.noNewline)
                    } else if !reverse {
                        emitContext(" " + String(d.text.dropFirst()), noNewline: d.noNewline)
                    }
                }
                if k < adds.count {
                    let a = adds[k]
                    if selectedLines.contains(a.index) {
                        emitAdd(a.text, noNewline: a.noNewline)
                    } else if reverse {
                        emitContext(" " + String(a.text.dropFirst()), noNewline: a.noNewline)
                    }
                }
            }
        }

        guard selectedChangeCount > 0 else { return nil }

        var body: [String] = []
        body.reserveCapacity(emitted.count + 4)
        for (idx, item) in emitted.enumerated() {
            guard let noNewline = item.noNewline else {
                body.append(item.text)
                continue
            }
            let kind = item.text.first
            let hasLaterOld = emitted[(idx + 1)...].contains { $0.text.first == "-" || $0.text.first == " " }
            let hasLaterNew = emitted[(idx + 1)...].contains { $0.text.first == "+" || $0.text.first == " " }
            switch kind {
            case "-":
                body.append(item.text)
                if !hasLaterOld { body.append(noNewline) }
            case "+":
                body.append(item.text)
                if !hasLaterNew { body.append(noNewline) }
            default:
                let content = String(item.text.dropFirst())
                if !reverse && hasLaterNew && !hasLaterOld {
                    // Old side ended at this line without a newline, while new side continues with added lines:
                    // rewrite the context line as `-content` (no newline) + `+content` (with newline); oc/nc stay 1/1.
                    body.append("-" + content)
                    body.append(noNewline)
                    body.append("+" + content)
                } else if reverse && hasLaterOld && !hasLaterNew {
                    body.append("-" + content)
                    body.append("+" + content)
                    body.append(noNewline)
                } else {
                    body.append(item.text)
                    if !hasLaterOld && !hasLaterNew { body.append(noNewline) }
                }
            }
        }

        let os: Int, ns: Int
        if reverse {
            ns = hunk.newStart
            os = counterpartStart(of: ns, count: nc, otherCount: oc)
        } else {
            os = hunk.oldStart
            ns = counterpartStart(of: os, count: oc, otherCount: nc)
        }

        let effectiveHeader = adjustedHeaderForPartialPatch(header, oldCount: oc, newCount: nc, reverse: reverse)
        var text = effectiveHeader.joined(separator: "\n") + "\n"
        text += "@@ -\(os),\(oc) +\(ns),\(nc) @@" + (hunk.section.isEmpty ? "" : " " + hunk.section) + "\n"
        text += body.joined(separator: "\n") + "\n"
        return text
    }

    /// Keeps `git apply` valid when partially unstaging a newly-added file or partially staging a deleted file.
    private static func adjustedHeaderForPartialPatch(_ header: [String], oldCount: Int, newCount: Int, reverse: Bool) -> [String] {
        func extractSidePath(_ line: String, marker: String, prefix: String) -> (path: String, quoted: Bool)? {
            guard line.hasPrefix(marker + " ") else { return nil }
            let rest = String(line.dropFirst(marker.count + 1))
            if rest.hasPrefix(prefix) {
                return (String(rest.dropFirst(prefix.count)), false)
            }
            if rest.hasPrefix("\"" + prefix), rest.hasSuffix("\"") {
                let inner = String(rest.dropFirst(1 + prefix.count).dropLast())
                return (inner, true)
            }
            return nil
        }

        var out = header
        if reverse && oldCount > 0,
           let plusInfo = out.lazy.compactMap({ extractSidePath($0, marker: "+++", prefix: "b/") }).first,
           out.contains("--- /dev/null") {
            out.removeAll { $0.hasPrefix("new file mode ") }
            let replacement = plusInfo.quoted ? "--- \"a/\(plusInfo.path)\"" : "--- a/\(plusInfo.path)"
            out = out.map { $0 == "--- /dev/null" ? replacement : $0 }
        }
        if !reverse && newCount > 0,
           let minusInfo = out.lazy.compactMap({ extractSidePath($0, marker: "---", prefix: "a/") }).first,
           out.contains("+++ /dev/null") {
            out.removeAll { $0.hasPrefix("deleted file mode ") }
            let replacement = minusInfo.quoted ? "+++ \"b/\(minusInfo.path)\"" : "+++ b/\(minusInfo.path)"
            out = out.map { $0 == "+++ /dev/null" ? replacement : $0 }
        }
        return out
    }

    /// Indexes 1-based old/new line numbers of every changed (`-`/`+`) line across `hunks`.
    static func lineLookup(hunks: [RawHunk]) -> (byOldLine: [Int: HunkLineTarget], byNewLine: [Int: HunkLineTarget]) {
        var byOld: [Int: HunkLineTarget] = [:]
        var byNew: [Int: HunkLineTarget] = [:]
        for hunk in hunks {
            for entry in hunk.numberedLines() {
                if entry.kind == "-", let o = entry.old {
                    byOld[o] = HunkLineTarget(hunkIndex: hunk.index, lineIndex: entry.index)
                } else if entry.kind == "+", let n = entry.new {
                    byNew[n] = HunkLineTarget(hunkIndex: hunk.index, lineIndex: entry.index)
                }
            }
        }
        return (byOld, byNew)
    }

    /// Start line of the other side of a lone hunk. Empty ranges are addressed as "after line N".
    static func counterpartStart(of start: Int, count: Int, otherCount: Int) -> Int {
        switch (count > 0, otherCount > 0) {
        case (true, false): return max(0, start - 1)
        case (false, true): return start + 1
        default: return start
        }
    }

    /// Finds `target` in a freshly generated diff by content (closest start line wins on duplicates).
    static func locate(_ target: RawHunk, in hunks: [RawHunk]) -> RawHunk? {
        hunks.filter { $0.lines == target.lines }
            .min { abs($0.oldStart - target.oldStart) < abs($1.oldStart - target.oldStart) }
    }

    /// Encodes a patch for `git apply` (inverse of the ISO-8859-1 decoding of diff output).
    static func data(_ patch: String) -> Data {
        patch.data(using: .isoLatin1, allowLossyConversion: true) ?? Data(patch.utf8)
    }

    /// Maps git hunks onto the diff view's change blocks: returns block index -> hunk index.
    /// The i-th block never maps to an earlier hunk's block, so anchors stay in document order.
    static func anchors(hunks: [RawHunk], spans: [BlockSpan]) -> [Int: Int] {
        var result: [Int: Int] = [:]
        var last = -1
        for (hi, h) in hunks.enumerated() {
            let fc = h.firstChange
            var chosen: Int?
            for bi in spans.indices where bi > last {
                let s = spans[bi]
                if let o = fc.old, let r = s.old, r.contains(o) { chosen = bi; break }
                if fc.old == nil, let n = fc.new, let r = s.new, r.contains(n) { chosen = bi; break }
            }
            if chosen == nil {
                let target = fc.old ?? fc.new ?? 0
                chosen = spans.indices.filter { $0 > last }.min {
                    abs((spans[$0].old?.lowerBound ?? spans[$0].new?.lowerBound ?? 0) - target)
                        < abs((spans[$1].old?.lowerBound ?? spans[$1].new?.lowerBound ?? 0) - target)
                }
            }
            if let c = chosen { result[c] = hi; last = c }
        }
        return result
    }
}

/// Old/new line-number extents (1-based, inclusive) of a diff block.
struct BlockSpan: Equatable, Sendable {
    var old: ClosedRange<Int>?
    var new: ClosedRange<Int>?
}

extension DiffDocument {
    func blockSpans() -> [BlockSpan] {
        func extend(_ r: inout ClosedRange<Int>?, _ n: Int) {
            r = r.map { min($0.lowerBound, n)...max($0.upperBound, n) } ?? n...n
        }
        return blocks.map { b in
            var span = BlockSpan()
            for row in sideBySide.rows[b.rows] {
                if let l = row.left?.number { extend(&span.old, l) }
                if let r = row.right?.number { extend(&span.new, r) }
            }
            return span
        }
    }
}
