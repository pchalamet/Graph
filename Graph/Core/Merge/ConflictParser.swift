import Foundation

/// How a single conflict hunk is resolved.
enum ConflictResolution: Equatable, Sendable {
    case unresolved
    case ours
    case theirs
    case oursThenTheirs
    case theirsThenOurs
    case base
}

/// One `<<<<<<< … >>>>>>>` region of a file with conflict markers.
struct ConflictHunk: Identifiable, Equatable, Sendable {
    let id: Int
    var ours: [String]
    var base: [String]?
    var theirs: [String]
    var oursLabel: String
    var baseLabel: String?
    var theirsLabel: String
    var markerSize: Int = 7

    /// Lines produced by a resolution, or nil when unresolved (or base is unavailable).
    func lines(for resolution: ConflictResolution) -> [String]? {
        switch resolution {
        case .unresolved: nil
        case .ours: ours
        case .theirs: theirs
        case .oursThenTheirs: ours + theirs
        case .theirsThenOurs: theirs + ours
        case .base: base
        }
    }

    /// The marker block exactly as git writes it.
    var markerLines: [String] {
        let open = String(repeating: "<", count: markerSize)
        let mid = String(repeating: "|", count: markerSize)
        let sep = String(repeating: "=", count: markerSize)
        let close = String(repeating: ">", count: markerSize)
        var out = [oursLabel.isEmpty ? open : "\(open) \(oursLabel)"]
        out += ours
        if let base {
            let bLabel = baseLabel ?? "base"
            out.append(bLabel.isEmpty ? mid : "\(mid) \(bLabel)")
            out += base
        }
        out.append(sep)
        out += theirs
        out.append(theirsLabel.isEmpty ? close : "\(close) \(theirsLabel)")
        return out
    }
}

enum MergeSegment: Equatable, Sendable {
    case common([String])
    case conflict(ConflictHunk)
}

enum MergeSide: Sendable { case ours, theirs }

/// A file split into common text and conflict hunks.
struct ParsedConflictFile: Equatable, Sendable {
    var segments: [MergeSegment]
    var trailingNewline: Bool
    var usesCRLF: Bool
    let hunks: [ConflictHunk]

    init(segments: [MergeSegment], trailingNewline: Bool = true, usesCRLF: Bool = false) {
        self.segments = segments
        self.trailingNewline = trailingNewline
        self.usesCRLF = usesCRLF
        self.hunks = segments.compactMap { if case .conflict(let h) = $0 { h } else { nil } }
    }

    var hasConflicts: Bool { !hunks.isEmpty }

    /// Lines of the whole file with each hunk replaced by its resolution (marker block when unresolved).
    func composedLines(_ resolutions: [Int: ConflictResolution]) -> [String] {
        var out: [String] = []
        for seg in segments {
            switch seg {
            case .common(let lines): out += lines
            case .conflict(let h): out += h.lines(for: resolutions[h.id] ?? .unresolved) ?? h.markerLines
            }
        }
        return out
    }

    func compose(_ resolutions: [Int: ConflictResolution]) -> String {
        join(composedLines(resolutions))
    }

    /// Full file as seen by one side (common text + that side of every hunk).
    func lines(side: MergeSide) -> [String] {
        var out: [String] = []
        for seg in segments {
            switch seg {
            case .common(let lines): out += lines
            case .conflict(let h): out += side == .ours ? h.ours : h.theirs
            }
        }
        return out
    }

    func join(_ lines: [String]) -> String {
        if lines.isEmpty { return "" }
        let eol = usesCRLF ? "\r\n" : "\n"
        return lines.joined(separator: eol) + (trailingNewline ? eol : "")
    }
}

enum ConflictParser {
    /// Splits text into lines using the same newline/CRLF conventions as `parse`.
    static func splitLines(_ text: String) -> (lines: [String], trailingNewline: Bool, usesCRLF: Bool) {
        let usesCRLF = text.contains("\r\n")
        var lines: [String] = text.isEmpty ? [] : text.components(separatedBy: "\n")
        var trailing = false
        if let last = lines.last, last.isEmpty, !lines.isEmpty {
            lines.removeLast()
            trailing = true
        }
        if usesCRLF {
            lines = lines.map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
        }
        return (lines, trailing, usesCRLF)
    }

    /// Parses git conflict markers (default and diff3/zdiff3 styles, including custom marker sizes >= 7).
    /// When `expectedOurs` and `expectedTheirs` (from Git index stages `:2:` and `:3:`) are supplied,
    /// ambiguous literal marker lines before or inside a hunk are disambiguated exactly against both sides.
    /// Unterminated or malformed marker blocks are kept as ordinary text.
    static func parse(
        _ text: String,
        expectedOurs: [String]? = nil,
        expectedTheirs: [String]? = nil
    ) -> ParsedConflictFile {
        let (lines, trailing, usesCRLF) = splitLines(text)

        if let expectedOurs, let expectedTheirs,
           let guided = parseGuided(lines, expectedOurs: expectedOurs, expectedTheirs: expectedTheirs,
                                    trailingNewline: trailing, usesCRLF: usesCRLF) {
            return guided
        }

        return parseHeuristic(lines, trailingNewline: trailing, usesCRLF: usesCRLF)
    }

    // MARK: - Stage-Guided Parser (Exact Disambiguation via `:2:` / `:3:`)

    private struct GuidedCandidate {
        let hunk: ConflictHunk
        let nextIndex: Int
        let nextOursCursor: Int
        let nextTheirsCursor: Int
    }

    /// Walks `lines` against `expectedOurs` and `expectedTheirs` so any literal marker line
    /// appearing before or inside a hunk resolves to the exact hunk boundaries produced by Git,
    /// including when the file also contains non-conflicting auto-merged edits from either side.
    private static func parseGuided(
        _ lines: [String],
        expectedOurs: [String],
        expectedTheirs: [String],
        trailingNewline: Bool,
        usesCRLF: Bool
    ) -> ParsedConflictFile? {
        func canResync(cursor: Int, sync: Int, in target: [String], nextLineIndex: Int) -> Bool {
            if sync == cursor { return true }
            guard sync - cursor <= 32 else { return false }
            if nextLineIndex == lines.count { return true }
            if sync + 1 < target.count && lines[nextLineIndex] == target[sync + 1] { return true }
            return markerLength(lines[nextLineIndex], "<") != nil
        }

        var segments: [MergeSegment] = []
        var common: [String] = []
        var nextID = 0
        var i = 0
        var oCursor = 0
        var tCursor = 0

        while i < lines.count {
            if let openSize = markerLength(lines[i], "<") {
                // (a) Prefer interpreting lines[i] as a real conflict hunk at the exact stage cursors.
                if let match = matchGuidedHunk(
                    lines, from: i, markerSize: openSize, id: nextID,
                    expectedOurs: expectedOurs, oCursor: oCursor,
                    expectedTheirs: expectedTheirs, tCursor: tCursor,
                    exact: true
                ) {
                    if !common.isEmpty { segments.append(.common(common)); common = [] }
                    segments.append(.conflict(match.hunk))
                    nextID += 1
                    i = match.nextIndex
                    oCursor = match.nextOursCursor
                    tCursor = match.nextTheirsCursor
                    continue
                }
            }

            // (b) Exact common line present in both sides at the current cursors.
            if oCursor < expectedOurs.count, tCursor < expectedTheirs.count,
               lines[i] == expectedOurs[oCursor], lines[i] == expectedTheirs[tCursor] {
                common.append(lines[i])
                i += 1
                oCursor += 1
                tCursor += 1
                continue
            }

            if let openSize = markerLength(lines[i], "<") {
                // (c) Retry matching a real conflict hunk after an auto-merged region on either side.
                if let match = matchGuidedHunk(
                    lines, from: i, markerSize: openSize, id: nextID,
                    expectedOurs: expectedOurs, oCursor: oCursor,
                    expectedTheirs: expectedTheirs, tCursor: tCursor,
                    exact: false
                ) {
                    if !common.isEmpty { segments.append(.common(common)); common = [] }
                    segments.append(.conflict(match.hunk))
                    nextID += 1
                    i = match.nextIndex
                    oCursor = match.nextOursCursor
                    tCursor = match.nextTheirsCursor
                    continue
                }
            }

            // (d) Auto-merged line outside a hunk (came from one side or follows an auto-merged deletion).
            let line = lines[i]
            if oCursor < expectedOurs.count, line == expectedOurs[oCursor] {
                oCursor += 1
                if tCursor < expectedTheirs.count,
                   let tSync = expectedTheirs[tCursor...].firstIndex(of: line),
                   canResync(cursor: tCursor, sync: tSync, in: expectedTheirs, nextLineIndex: i + 1) {
                    tCursor = tSync + 1
                }
            } else if tCursor < expectedTheirs.count, line == expectedTheirs[tCursor] {
                tCursor += 1
                if oCursor < expectedOurs.count,
                   let oSync = expectedOurs[oCursor...].firstIndex(of: line),
                   canResync(cursor: oCursor, sync: oSync, in: expectedOurs, nextLineIndex: i + 1) {
                    oCursor = oSync + 1
                }
            } else {
                let oSync = oCursor < expectedOurs.count ? expectedOurs[oCursor...].firstIndex(of: line) : nil
                let tSync = tCursor < expectedTheirs.count ? expectedTheirs[tCursor...].firstIndex(of: line) : nil
                guard oSync != nil || tSync != nil else {
                    return nil
                }
                if let oSync { oCursor = oSync + 1 }
                if let tSync { tCursor = tSync + 1 }
            }

            common.append(line)
            i += 1
        }

        guard oCursor <= expectedOurs.count, tCursor <= expectedTheirs.count else { return nil }
        if !common.isEmpty { segments.append(.common(common)) }
        return ParsedConflictFile(segments: segments, trailingNewline: trailingNewline, usesCRLF: usesCRLF)
    }

    private static func matchGuidedHunk(
        _ lines: [String],
        from start: Int,
        markerSize: Int,
        id: Int,
        expectedOurs: [String],
        oCursor: Int,
        expectedTheirs: [String],
        tCursor: Int,
        exact: Bool
    ) -> GuidedCandidate? {
        // Find all separator (`===`) positions with matching markerSize after `start`.
        var sepPositions: [Int] = []
        var basePositions: [Int] = []
        var j = start + 1
        while j < lines.count {
            if isMarker(lines[j], "=", count: markerSize, exact: true) {
                sepPositions.append(j)
            } else if isMarker(lines[j], "|", count: markerSize) {
                basePositions.append(j)
            }
            j += 1
        }

        var best: (candidate: GuidedCandidate, priority: Int, closeIndex: Int, skipCost: Int)?

        for sepIdx in sepPositions {
            // Try matching ours either directly (`start+1 ..< sepIdx`) or with a diff3 `|||||||` base block.
            let candidateBases: [Int?] = basePositions.filter { $0 > start && $0 < sepIdx }.map { Optional($0) } + [nil]
            for baseIdx in candidateBases {
                let oursEnd = baseIdx ?? sepIdx
                let oursSlice = Array(lines[(start + 1)..<oursEnd])
                let oMatch: Int?
                if exact {
                    oMatch = matchesPrefix(oursSlice, in: expectedOurs, at: oCursor) ? oCursor : nil
                } else {
                    oMatch = findSubsequence(oursSlice, in: expectedOurs, from: oCursor)
                }
                guard let oMatch else { continue }

                // Find closing `>>>` after `sepIdx` whose `theirs` matches `expectedTheirs` at/after `tCursor`.
                var k = sepIdx + 1
                while k < lines.count {
                    if isMarker(lines[k], ">", count: markerSize) {
                        let theirsSlice = Array(lines[(sepIdx + 1)..<k])
                        let tMatch: Int?
                        if exact {
                            tMatch = matchesPrefix(theirsSlice, in: expectedTheirs, at: tCursor) ? tCursor : nil
                        } else {
                            tMatch = findSubsequence(theirsSlice, in: expectedTheirs, from: tCursor)
                        }
                        if let tMatch {
                            let nextO = oMatch + oursSlice.count
                            let nextT = tMatch + theirsSlice.count
                            let nextIdx = k + 1

                            let strongAlign: Bool
                            if nextIdx == lines.count {
                                strongAlign = (nextO == expectedOurs.count && nextT == expectedTheirs.count)
                            } else if markerLength(lines[nextIdx], "<") != nil {
                                strongAlign = true
                            } else {
                                strongAlign = nextO < expectedOurs.count && nextT < expectedTheirs.count
                                    && lines[nextIdx] == expectedOurs[nextO]
                                    && lines[nextIdx] == expectedTheirs[nextT]
                            }

                            let weakAlign: Bool
                            if nextIdx == lines.count {
                                weakAlign = (nextO == expectedOurs.count || nextT == expectedTheirs.count)
                            } else {
                                weakAlign = (nextO < expectedOurs.count && lines[nextIdx] == expectedOurs[nextO])
                                    || (nextT < expectedTheirs.count && lines[nextIdx] == expectedTheirs[nextT])
                            }

                            let priority = strongAlign ? 2 : (weakAlign ? 1 : 0)
                            if priority > 0 && (exact || !oursSlice.isEmpty || !theirsSlice.isEmpty || strongAlign) {
                                let skipCost = (oMatch - oCursor) + (tMatch - tCursor)
                                let isBetter: Bool
                                if let current = best {
                                    if priority != current.priority {
                                        isBetter = priority > current.priority
                                    } else if k != current.closeIndex {
                                        isBetter = k > current.closeIndex
                                    } else {
                                        isBetter = skipCost < current.skipCost
                                    }
                                } else {
                                    isBetter = true
                                }

                                if isBetter {
                                    let baseLines = baseIdx.map { Array(lines[($0 + 1)..<sepIdx]) }
                                    let baseLabel = baseIdx.map { label(lines[$0], markerSize) }
                                    let hunk = ConflictHunk(
                                        id: id,
                                        ours: oursSlice,
                                        base: baseLines,
                                        theirs: theirsSlice,
                                        oursLabel: label(lines[start], markerSize),
                                        baseLabel: baseLabel,
                                        theirsLabel: label(lines[k], markerSize),
                                        markerSize: markerSize
                                    )
                                    let candidate = GuidedCandidate(
                                        hunk: hunk,
                                        nextIndex: nextIdx,
                                        nextOursCursor: nextO,
                                        nextTheirsCursor: nextT
                                    )
                                    best = (candidate, priority, k, skipCost)
                                }
                            }
                        }
                    }
                    k += 1
                }
            }
        }
        return best?.candidate
    }

    private static func findSubsequence(_ needle: [String], in target: [String], from start: Int) -> Int? {
        if needle.isEmpty { return start }
        guard start + needle.count <= target.count else { return nil }
        for offset in start...(target.count - needle.count) where matchesPrefix(needle, in: target, at: offset) {
            return offset
        }
        return nil
    }

    private static func matchesPrefix(_ slice: [String], in target: [String], at offset: Int) -> Bool {
        guard offset + slice.count <= target.count else { return false }
        for idx in slice.indices where target[offset + idx] != slice[idx] {
            return false
        }
        return true
    }

    // MARK: - Heuristic Text-Only Parser

    private enum Phase { case ours, base, theirs }

    private static func parseHeuristic(
        _ lines: [String],
        trailingNewline: Bool,
        usesCRLF: Bool
    ) -> ParsedConflictFile {
        var segments: [MergeSegment] = []
        var common: [String] = []
        var nextID = 0
        var i = 0
        while i < lines.count {
            if let openSize = markerLength(lines[i], "<"),
               let (hunk, next) = parseHunk(lines, from: i, markerSize: openSize, id: nextID) {
                if !common.isEmpty { segments.append(.common(common)); common = [] }
                segments.append(.conflict(hunk))
                nextID += 1
                i = next
            } else {
                common.append(lines[i])
                i += 1
            }
        }
        if !common.isEmpty { segments.append(.common(common)) }
        return ParsedConflictFile(segments: segments, trailingNewline: trailingNewline, usesCRLF: usesCRLF)
    }

    private static func parseHunk(
        _ lines: [String],
        from start: Int,
        markerSize: Int,
        id: Int
    ) -> (ConflictHunk, Int)? {
        let startLooksReal = looksLikeGitOpeningLabel(label(lines[start], markerSize))
        var phase = Phase.ours
        var ours: [String] = [], base: [String]? = nil, theirs: [String] = []
        var baseLabel: String?
        var j = start + 1
        while j < lines.count {
            let line = lines[j]
            switch phase {
            case .ours:
                if let nestedSize = markerLength(line, "<") {
                    // Only bail out of `start` when `start` does NOT look like a real Git opening marker
                    // (e.g. a stray prose/example line before the hunk) while this later line does.
                    // When `start` is a real Git marker (e.g. `<<<<<<< HEAD`), a literal `<<<<<<<` inside
                    // the Ours side must stay inside `ours` so resolving to Theirs never leaves `<<<<<<< HEAD` behind.
                    if !startLooksReal && looksLikeGitOpeningLabel(label(line, nestedSize)) {
                        return nil
                    }
                    ours.append(line)
                } else if isMarker(line, "|", count: markerSize) {
                    phase = .base; base = []; baseLabel = label(line, markerSize)
                } else if isMarker(line, "=", count: markerSize, exact: true) {
                    phase = .theirs
                } else {
                    ours.append(line)
                }
            case .base:
                if let nestedSize = markerLength(line, "<") {
                    if !startLooksReal && looksLikeGitOpeningLabel(label(line, nestedSize)) {
                        return nil
                    }
                    base?.append(line)
                } else if isMarker(line, "=", count: markerSize, exact: true) {
                    phase = .theirs
                } else {
                    base?.append(line)
                }
            case .theirs:
                if isMarker(line, ">", count: markerSize) {
                    let hunk = ConflictHunk(id: id, ours: ours, base: base, theirs: theirs,
                                            oursLabel: label(lines[start], markerSize), baseLabel: baseLabel,
                                            theirsLabel: label(line, markerSize), markerSize: markerSize)
                    return (hunk, j + 1)
                }
                theirs.append(line)
            }
            j += 1
        }
        return nil
    }

    /// Returns the marker run length (`>= 7`) when `line` starts with a conflict marker of character `ch`,
    /// followed by end-of-line or a space (unless `exact`, which requires the entire line to be `ch`).
    private static func markerLength(_ line: String, _ ch: Character, exact: Bool = false) -> Int? {
        var count = 0
        var idx = line.startIndex
        while idx < line.endIndex && line[idx] == ch {
            count += 1
            idx = line.index(after: idx)
        }
        guard count >= 7 else { return nil }
        if idx == line.endIndex { return count }
        if exact { return nil }
        return line[idx] == " " ? count : nil
    }

    private static func isMarker(_ line: String, _ ch: Character, count expectedCount: Int, exact: Bool = false) -> Bool {
        markerLength(line, ch, exact: exact) == expectedCount
    }

    /// Recognizes standard Git conflict opening labels (`HEAD`, `ours`, `Updated upstream`,
    /// `Stashed changes`, `merge rev`, commit SHAs, or single-token ref/file labels without prose spaces).
    private static func looksLikeGitOpeningLabel(_ raw: String) -> Bool {
        guard !raw.isEmpty else { return false }
        if raw == "HEAD" || raw == "ours" || raw == "Updated upstream" || raw == "Stashed changes" || raw == "merge rev" {
            return true
        }
        // Reject prose/example lines containing spaces unless they look like `<sha> (<subject>)` or `HEAD~...`
        if !raw.contains(" ") && !raw.contains("\t") {
            return true
        }
        let firstToken = String(raw.prefix(while: { $0 != " " && $0 != "\t" }))
        return firstToken == "HEAD" || GitRepository.isHexOID(firstToken)
    }

    private static func label(_ line: String, _ n: Int) -> String {
        line.count > n ? String(line.dropFirst(n)).trimmingCharacters(in: .whitespaces) : ""
    }
}
