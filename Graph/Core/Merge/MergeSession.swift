import Foundation

/// Whole-file conflict (modify/delete, add/add binary, binary content, submodule gitlink) that has no text markers to resolve per hunk.
struct FileLevelConflict: Equatable, Sendable {
    var oursMissing: Bool
    var theirsMissing: Bool
    var binary: Bool
    var submoduleOursSHA: String? = nil
    var submoduleTheirsSHA: String? = nil
    var isSubmodule: Bool = false

    var title: String {
        if isSubmodule { return "Submodule commit conflict" }
        if binary { return "Binary file conflict" }
        if oursMissing { return "Deleted by us" }
        if theirsMissing { return "Deleted by them" }
        return "File conflict"
    }
}

/// Editing state for one conflicted file.
struct MergeFileSession: Equatable, Sendable {
    let path: String
    var original: ParsedConflictFile
    var parsed: ParsedConflictFile
    var resolutions: [Int: ConflictResolution] = [:]
    /// True once the result was replaced by manual editing.
    var edited = false
    var fileLevel: FileLevelConflict?
    var stages: Set<Int> = []
    /// Encoding detected when loading the working tree (`utf8` or lossless `isoLatin1` for non-UTF-8 files).
    var textEncoding: String.Encoding = .utf8

    var hunks: [ConflictHunk] { parsed.hunks }
    var unresolvedCount: Int { hunks.filter { (resolutions[$0.id] ?? .unresolved) == .unresolved }.count }
    var resolvedCount: Int { hunks.count - unresolvedCount }
    var readyToResolve: Bool { unresolvedCount == 0 }
    /// Whether finishing needs to write content (vs. just `git add`).
    var needsRewrite: Bool { edited || !parsed.hunks.isEmpty }

    func resolution(_ id: Int) -> ConflictResolution { resolutions[id] ?? .unresolved }
    var composedText: String { parsed.compose(resolutions) }

    mutating func applyManualEdit(_ text: String) {
        parsed = ConflictParser.parse(text)
        resolutions = [:]
        edited = true
    }

    mutating func reset() {
        parsed = original
        resolutions = [:]
        edited = false
    }
}

enum MergeLoader {
    struct StageEntry: Sendable {
        let mode: String
        let sha: String
        let stage: Int
    }

    static func stageEntries(repo: GitRepository, path: String) async -> [Int: StageEntry] {
        guard let out = try? await repo.raw(["ls-files", "-u", "--", path]) else { return [:] }
        var map: [Int: StageEntry] = [:]
        for line in out.split(separator: "\n") {
            let head = line.split(separator: "\t", maxSplits: 1).first ?? ""
            let parts = head.split(separator: " ").map(String.init)
            if parts.count >= 3, let stage = Int(parts[2]) {
                map[stage] = StageEntry(mode: parts[0], sha: parts[1], stage: stage)
            }
        }
        return map
    }

    /// Which index stages (1 base, 2 ours, 3 theirs) exist for `path`.
    static func stages(repo: GitRepository, path: String) async -> Set<Int> {
        Set(await stageEntries(repo: repo, path: path).keys)
    }

    static func load(repo: GitRepository, path: String) async throws -> MergeFileSession {
        let entries = await stageEntries(repo: repo, path: path)
        let stages = Set(entries.keys)
        let isSubmoduleConflict = entries.values.contains { $0.mode == "160000" }
        if isSubmoduleConflict {
            let oursSHA = entries[2]?.sha
            let theirsSHA = entries[3]?.sha
            let baseSHA = entries[1]?.sha
            let hunk = ConflictHunk(
                id: 0,
                ours: oursSHA.map { ["Subproject commit \($0)"] } ?? [],
                base: baseSHA.map { ["Subproject commit \($0)"] },
                theirs: theirsSHA.map { ["Subproject commit \($0)"] } ?? [],
                oursLabel: "ours",
                baseLabel: baseSHA != nil ? "base" : nil,
                theirsLabel: "theirs"
            )
            let parsed = ParsedConflictFile(segments: [.conflict(hunk)])
            var s = MergeFileSession(path: path, original: parsed, parsed: parsed)
            s.stages = stages
            s.fileLevel = FileLevelConflict(
                oursMissing: oursSHA == nil,
                theirsMissing: theirsSHA == nil,
                binary: false,
                submoduleOursSHA: oursSHA,
                submoduleTheirsSHA: theirsSHA,
                isSubmodule: true
            )
            return s
        }

        let loadedWorking = try await repo.decodedFileContents(path: path, revision: nil)
        let working = loadedWorking.text
        let encoding = loadedWorking.encoding

        let missingSide = !stages.isEmpty && (!stages.contains(2) || !stages.contains(3))
        let binary = loadedWorking.isBinary
        if missingSide || (binary && stages.contains(2) && stages.contains(3)) {
            let oursLoaded = stages.contains(2) ? try await repo.decodedFileContents(path: path, revision: ":2:") : (text: "", encoding: .utf8, isBinary: false)
            let theirsLoaded = stages.contains(3) ? try await repo.decodedFileContents(path: path, revision: ":3:") : (text: "", encoding: .utf8, isBinary: false)
            let isBinary = binary || oursLoaded.isBinary || theirsLoaded.isBinary
            func lines(_ t: String, present: Bool) -> [String] {
                if !present { return [] }
                if isBinary { return ["(binary file)"] }
                return ConflictParser.parse(t).lines(side: .ours)
            }
            let hunk = ConflictHunk(id: 0,
                                    ours: lines(oursLoaded.text, present: stages.contains(2)),
                                    base: nil,
                                    theirs: lines(theirsLoaded.text, present: stages.contains(3)),
                                    oursLabel: "ours", baseLabel: nil, theirsLabel: "theirs")
            let parsed = ParsedConflictFile(segments: [.conflict(hunk)])
            var s = MergeFileSession(path: path, original: parsed, parsed: parsed)
            s.stages = stages
            s.textEncoding = oursLoaded.encoding == .isoLatin1 || theirsLoaded.encoding == .isoLatin1 ? .isoLatin1 : encoding
            s.fileLevel = FileLevelConflict(oursMissing: !stages.contains(2), theirsMissing: !stages.contains(3), binary: isBinary)
            return s
        }

        var expectedOurs: [String]?
        var expectedTheirs: [String]?
        if stages.contains(2) && stages.contains(3) {
            async let oursStage = try? repo.decodedFileContents(path: path, revision: ":2:")
            async let theirsStage = try? repo.decodedFileContents(path: path, revision: ":3:")
            let (o, t) = await (oursStage, theirsStage)
            if let o, let t, !o.isBinary, !t.isBinary {
                expectedOurs = ConflictParser.splitLines(o.text).lines
                expectedTheirs = ConflictParser.splitLines(t.text).lines
            }
        }

        var parsed = ConflictParser.parse(working, expectedOurs: expectedOurs, expectedTheirs: expectedTheirs)
        if parsed.hasConflicts, parsed.hunks.contains(where: { $0.base == nil }), stages.isSuperset(of: [1, 2, 3]) {
            parsed = await enrichBase(parsed, repo: repo, path: path)
        }
        var s = MergeFileSession(path: path, original: parsed, parsed: parsed)
        s.stages = stages
        s.textEncoding = encoding
        return s
    }

    /// Re-runs a diff3 merge of the three stages to recover base text for hunks the working tree has no base for.
    static func enrichBase(_ parsed: ParsedConflictFile, repo: GitRepository, path: String) async -> ParsedConflictFile {
        guard let base = try? await repo.fileContents(path: path, revision: ":1:"),
              let ours = try? await repo.fileContents(path: path, revision: ":2:"),
              let theirs = try? await repo.fileContents(path: path, revision: ":3:") else { return parsed }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("graph-merge-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let o = dir.appendingPathComponent("ours"), b = dir.appendingPathComponent("base"), t = dir.appendingPathComponent("theirs")
            try Data(ours.utf8).write(to: o)
            try Data(base.utf8).write(to: b)
            try Data(theirs.utf8).write(to: t)
            let out = try await repo.raw(["merge-file", "-p", "--diff3", "-L", "ours", "-L", "base", "-L", "theirs",
                                          o.path, b.path, t.path], allowedExitCodes: Set(0...127))
            let reference = ConflictParser.parse(
                out,
                expectedOurs: ConflictParser.splitLines(ours).lines,
                expectedTheirs: ConflictParser.splitLines(theirs).lines
            ).hunks
            var used = Set<Int>()
            var segments = parsed.segments
            for (idx, seg) in segments.enumerated() {
                guard case .conflict(var h) = seg, h.base == nil else { continue }
                if let m = reference.first(where: { !used.contains($0.id) && $0.base != nil && $0.ours == h.ours && $0.theirs == h.theirs }) {
                    used.insert(m.id)
                    h.base = m.base
                    h.baseLabel = m.baseLabel
                    segments[idx] = .conflict(h)
                }
            }
            return ParsedConflictFile(segments: segments, trailingNewline: parsed.trailingNewline, usesCRLF: parsed.usesCRLF)
        } catch {
            return parsed
        }
    }

    /// Writes the session's result to the working tree and stages it.
    static func finish(_ session: MergeFileSession, repo: GitRepository) async throws {
        let path = session.path
        if let fl = session.fileLevel {
            if fl.isSubmodule {
                let chosenSHA: String?
                switch session.resolution(0) {
                case .ours: chosenSHA = fl.submoduleOursSHA
                case .theirs: chosenSHA = fl.submoduleTheirsSHA
                default:
                    throw GitError(command: "resolve \(path)", status: 1, stderr: "Choose a side for \(path) first.")
                }
                if let sha = chosenSHA {
                    _ = try await repo.raw(["update-index", "--cacheinfo", "160000,\(sha),\(path)"])
                } else {
                    _ = try await repo.raw(["rm", "-f", "--", path])
                }
                return
            }
            switch session.resolution(0) {
            case .ours:
                if fl.oursMissing { _ = try await repo.raw(["rm", "-f", "--", path]) }
                else { _ = try await repo.raw(["checkout", "--ours", "--", path]); _ = try await repo.raw(["add", "--", path]) }
            case .theirs:
                if fl.theirsMissing { _ = try await repo.raw(["rm", "-f", "--", path]) }
                else { _ = try await repo.raw(["checkout", "--theirs", "--", path]); _ = try await repo.raw(["add", "--", path]) }
            default:
                throw GitError(command: "resolve \(path)", status: 1, stderr: "Choose a side for \(path) first.")
            }
        } else if session.needsRewrite {
            try await repo.resolveConflict(path: path, content: session.composedText, encoding: session.textEncoding)
        } else {
            _ = try await repo.raw(["add", "--", path])
        }
    }
}

// MARK: - Aligned three-pane layout

enum MergeCellKind: Equatable, Sendable {
    case plain, conflict, addition, deletion, modification, resolved, marker, placeholder
    case markerOurs, markerBase, markerSeparator, markerTheirs
    case conflictOurs, conflictBase, conflictTheirs
}

struct MergeCell: Equatable, Sendable {
    var number: Int?
    var text: String
    var kind: MergeCellKind
    var syntax: [SyntaxSpan]? = nil
}

struct MergeRow: Identifiable, Equatable, Sendable {
    let id: Int
    var a: MergeCell?
    var r: MergeCell?
    var b: MergeCell?
    var hunk: Int?
    var firstOfHunk = false
    var lastOfHunk = false
}

/// Precomputed syntax spans for the sides of a conflicted file, built off the main thread.
struct MergeFileSyntax: Equatable, Sendable {
    let ours: [[SyntaxSpan]]?
    let theirs: [[SyntaxSpan]]?
    let base: [[SyntaxSpan]]?

    static func cached(for session: MergeFileSession) -> MergeFileSyntax? {
        guard SyntaxSettings.isEnabled else { return nil }
        let oursLines = session.parsed.lines(side: .ours)
        let theirsLines = session.parsed.lines(side: .theirs)
        let firstLine = oursLines.first ?? theirsLines.first
        guard let language = SyntaxLanguage.detect(path: session.path, firstLine: firstLine) else { return nil }

        let cache = SyntaxCache.shared
        let oursEntry = oursLines.isEmpty ? SyntaxCache.Entry(spans: nil) : cache.entry(for: SyntaxCache.key(lines: oursLines, language: language))
        let theirsEntry = theirsLines.isEmpty ? SyntaxCache.Entry(spans: nil) : cache.entry(for: SyntaxCache.key(lines: theirsLines, language: language))
        guard let oursEntry, let theirsEntry else { return nil }

        var baseSpans: [[SyntaxSpan]]? = nil
        if session.parsed.hunks.contains(where: { $0.base != nil }) {
            var baseLines: [String] = []
            for seg in session.parsed.segments {
                switch seg {
                case .common(let lines): baseLines.append(contentsOf: lines)
                case .conflict(let h): baseLines.append(contentsOf: h.base ?? h.ours)
                }
            }
            guard let baseEntry = cache.entry(for: SyntaxCache.key(lines: baseLines, language: language)) else { return nil }
            baseSpans = baseEntry.spans
        }
        guard oursEntry.spans != nil || theirsEntry.spans != nil || baseSpans != nil else { return nil }
        return MergeFileSyntax(ours: oursEntry.spans, theirs: theirsEntry.spans, base: baseSpans)
    }

    static func compute(for session: MergeFileSession) -> MergeFileSyntax? {
        guard SyntaxSettings.isEnabled else { return nil }
        let oursLines = session.parsed.lines(side: .ours)
        let theirsLines = session.parsed.lines(side: .theirs)
        let firstLine = oursLines.first ?? theirsLines.first
        guard SyntaxLanguage.detect(path: session.path, firstLine: firstLine) != nil else { return nil }

        let oursSpans = InspectionDocument.highlightLines(oursLines, path: session.path)
        let theirsSpans = InspectionDocument.highlightLines(theirsLines, path: session.path)

        var baseSpans: [[SyntaxSpan]]? = nil
        if session.parsed.hunks.contains(where: { $0.base != nil }) {
            var baseLines: [String] = []
            for seg in session.parsed.segments {
                switch seg {
                case .common(let lines): baseLines.append(contentsOf: lines)
                case .conflict(let h): baseLines.append(contentsOf: h.base ?? h.ours)
                }
            }
            baseSpans = InspectionDocument.highlightLines(baseLines, path: session.path)
        }
        guard oursSpans != nil || theirsSpans != nil || baseSpans != nil else { return nil }
        return MergeFileSyntax(ours: oursSpans, theirs: theirsSpans, base: baseSpans)
    }
}

struct MergeLayout: Equatable, Sendable {
    var rows: [MergeRow] = []
    var hunkFirstRow: [Int: Int] = [:]
    var additions = 0
    var deletions = 0
    var modifications = 0
    var changes: Int { additions + deletions + modifications }

    static let empty = MergeLayout()

    static func build(_ s: MergeFileSession, syntax: MergeFileSyntax? = nil) -> MergeLayout {
        var layout = MergeLayout()
        layout.rows.reserveCapacity(s.parsed.segments.reduce(0) {
            if case .common(let l) = $1 { $0 + l.count } else { $0 + 4 }
        })
        func span(_ lines: [[SyntaxSpan]]?, _ idx: Int) -> [SyntaxSpan]? {
            guard let lines, lines.indices.contains(idx) else { return nil }
            let s = lines[idx]
            return s.isEmpty ? nil : s
        }
        var an = 0, rn = 0, bn = 0, baseIdx = 0
        for seg in s.parsed.segments {
            switch seg {
            case .common(let lines):
                for l in lines {
                    let spA = span(syntax?.ours, an)
                    let spB = span(syntax?.theirs, bn) ?? spA
                    an += 1; rn += 1; bn += 1; baseIdx += 1
                    layout.rows.append(MergeRow(id: layout.rows.count,
                                                a: MergeCell(number: an, text: l, kind: .plain, syntax: spA),
                                                r: MergeCell(number: rn, text: l, kind: .plain, syntax: spA ?? spB),
                                                b: MergeCell(number: bn, text: l, kind: .plain, syntax: spB)))
                }
            case .conflict(let h):
                let res = s.resolution(h.id)
                let result = resultCells(h, res, s.fileLevel,
                                         oursBase: an, theirsBase: bn, baseStart: baseIdx, syntax: syntax)
                let count = max(h.ours.count, h.theirs.count, result.count, 1)
                layout.hunkFirstRow[h.id] = layout.rows.count
                for k in 0..<count {
                    var row = MergeRow(id: layout.rows.count, hunk: h.id, firstOfHunk: k == 0, lastOfHunk: k == count - 1)
                    let ours = k < h.ours.count ? h.ours[k] : nil
                    let theirs = k < h.theirs.count ? h.theirs[k] : nil
                    if let o = ours {
                        let kind: MergeCellKind = theirs == nil ? .deletion : (theirs == o ? .conflict : .modification)
                        row.a = MergeCell(number: an + k + 1, text: o, kind: kind, syntax: span(syntax?.ours, an + k))
                        switch kind {
                        case .deletion: layout.deletions += 1
                        case .modification: layout.modifications += 1
                        default: break
                        }
                    } else if k == 0, h.ours.isEmpty, s.fileLevel != nil {
                        row.a = MergeCell(number: nil, text: "File deleted", kind: .placeholder)
                    }
                    if let t = theirs {
                        let kind: MergeCellKind = ours == nil ? .addition : (ours == t ? .conflict : .modification)
                        row.b = MergeCell(number: bn + k + 1, text: t, kind: kind, syntax: span(syntax?.theirs, bn + k))
                        if kind == .addition { layout.additions += 1 }
                    } else if k == 0, h.theirs.isEmpty, s.fileLevel != nil {
                        row.b = MergeCell(number: nil, text: "File deleted", kind: .placeholder)
                    }
                    if k < result.count {
                        var c = result[k]
                        if c.number != nil { c.number = rn + k + 1 }
                        row.r = c
                    }
                    layout.rows.append(row)
                }
                an += h.ours.count; bn += h.theirs.count
                baseIdx += (h.base ?? h.ours).count
                rn += result.filter { $0.number != nil }.count
            }
        }
        return layout
    }

    private static func resultCells(_ h: ConflictHunk, _ res: ConflictResolution, _ fileLevel: FileLevelConflict?,
                                    oursBase: Int, theirsBase: Int, baseStart: Int, syntax: MergeFileSyntax?) -> [MergeCell] {
        func span(_ lines: [[SyntaxSpan]]?, _ idx: Int) -> [SyntaxSpan]? {
            guard let lines, lines.indices.contains(idx) else { return nil }
            let s = lines[idx]
            return s.isEmpty ? nil : s
        }
        if let fl = fileLevel {
            switch res {
            case .ours where fl.oursMissing, .theirs where fl.theirsMissing:
                return [MergeCell(number: nil, text: "File will be deleted", kind: .placeholder)]
            case .ours:
                return h.ours.enumerated().map { MergeCell(number: 0, text: $1, kind: .resolved, syntax: span(syntax?.ours, oursBase + $0)) }
            case .theirs:
                return h.theirs.enumerated().map { MergeCell(number: 0, text: $1, kind: .resolved, syntax: span(syntax?.theirs, theirsBase + $0)) }
            default:
                return [MergeCell(number: nil, text: "Unresolved: choose A or B", kind: .placeholder)]
            }
        }
        switch res {
        case .ours:
            return h.ours.enumerated().map { MergeCell(number: 0, text: $1, kind: .resolved, syntax: span(syntax?.ours, oursBase + $0)) }
        case .theirs:
            return h.theirs.enumerated().map { MergeCell(number: 0, text: $1, kind: .resolved, syntax: span(syntax?.theirs, theirsBase + $0)) }
        case .oursThenTheirs:
            let a = h.ours.enumerated().map { MergeCell(number: 0, text: $1, kind: .resolved, syntax: span(syntax?.ours, oursBase + $0)) }
            let b = h.theirs.enumerated().map { MergeCell(number: 0, text: $1, kind: .resolved, syntax: span(syntax?.theirs, theirsBase + $0)) }
            return a + b
        case .theirsThenOurs:
            let b = h.theirs.enumerated().map { MergeCell(number: 0, text: $1, kind: .resolved, syntax: span(syntax?.theirs, theirsBase + $0)) }
            let a = h.ours.enumerated().map { MergeCell(number: 0, text: $1, kind: .resolved, syntax: span(syntax?.ours, oursBase + $0)) }
            return b + a
        case .base:
            if let base = h.base {
                return base.enumerated().map { MergeCell(number: 0, text: $1, kind: .resolved, syntax: span(syntax?.base, baseStart + $0)) }
            }
        case .unresolved:
            break
        }
        var cells: [MergeCell] = [MergeCell(number: 0, text: h.oursLabel, kind: .markerOurs)]
        cells += h.ours.enumerated().map { MergeCell(number: 0, text: $1, kind: .conflictOurs, syntax: span(syntax?.ours, oursBase + $0)) }
        if let base = h.base {
            cells.append(MergeCell(number: 0, text: h.baseLabel ?? "base", kind: .markerBase))
            cells += base.enumerated().map { MergeCell(number: 0, text: $1, kind: .conflictBase, syntax: span(syntax?.base, baseStart + $0)) }
        }
        cells.append(MergeCell(number: 0, text: "", kind: .markerSeparator))
        cells += h.theirs.enumerated().map { MergeCell(number: 0, text: $1, kind: .conflictTheirs, syntax: span(syntax?.theirs, theirsBase + $0)) }
        cells.append(MergeCell(number: 0, text: h.theirsLabel, kind: .markerTheirs))
        return cells
    }
}
