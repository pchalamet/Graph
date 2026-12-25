import Foundation

struct MergeReviewSection: Identifiable, Sendable {
    let id: Int
    let title: String
    let document: InspectionDocument
}

struct MergeReviewDocument: Sendable {
    let raw: Data
    let sections: [MergeReviewSection]
    let fallbackReason: String?
    var text: String { String(decoding: raw, as: UTF8.self) }
    var isEmpty: Bool { raw.isEmpty }
}

/// A conservative adapter. An unfamiliar header or incomplete hunk falls back to the entire raw patch.
enum RemergeDiffParser {
    static func parse(_ data: Data) -> MergeReviewDocument {
        guard let text = String(data: data, encoding: .utf8) else {
            return fallback(data, "The patch contains non-UTF-8 bytes. Save the original output to preserve them.")
        }
        guard !data.isEmpty else { return MergeReviewDocument(raw: data, sections: [], fallbackReason: nil) }
        var sections: [MergeReviewSection] = []
        struct PendingRow {
            let line: String
            let number: Int?
            let oldNumber: Int?
            let newNumber: Int?
            let kind: InspectionLineKind
            let hasPatchPrefix: Bool
            let change: Bool
        }
        var pending: [PendingRow] = []
        var title: String?, oldLeft = 0, newLeft = 0, oldNumber = 0, newNumber = 0, rowCount = 0
        func append(_ line: String, number: Int? = nil, oldNum: Int? = nil, newNum: Int? = nil,
                    kind: InspectionLineKind = .unchanged, patchPrefix: Bool = false, change: Bool = false) {
            rowCount += 1
            if pending.count < InspectionDocument.maximumRows {
                pending.append(PendingRow(line: line, number: number, oldNumber: oldNum, newNumber: newNum,
                                          kind: kind, hasPatchPrefix: patchPrefix, change: change))
            }
        }
        func finish() {
            guard let title else { return }
            var oldCode: [String] = [], oldIndices: [Int] = []
            var newCode: [String] = [], newIndices: [Int] = []
            for (idx, row) in pending.enumerated() where row.hasPatchPrefix {
                let code = String(row.line.dropFirst())
                switch row.kind {
                case .deleted:
                    oldCode.append(code); oldIndices.append(idx)
                case .added:
                    newCode.append(code); newIndices.append(idx)
                default:
                    oldCode.append(code); oldIndices.append(idx)
                    newCode.append(code); newIndices.append(idx)
                }
            }
            var spansByRow: [Int: [SyntaxSpan]] = [:]
            if let oldSpans = InspectionDocument.highlightLines(oldCode, path: title) {
                for (i, rowIdx) in oldIndices.enumerated() where i < oldSpans.count && pending[rowIdx].kind == .deleted {
                    let code = oldCode[i]
                    if !InspectionDocument.isConflictMarker(code) { spansByRow[rowIdx] = oldSpans[i] }
                }
            }
            if let newSpans = InspectionDocument.highlightLines(newCode, path: title) {
                for (i, rowIdx) in newIndices.enumerated() where i < newSpans.count {
                    let code = newCode[i]
                    if !InspectionDocument.isConflictMarker(code) { spansByRow[rowIdx] = newSpans[i] }
                }
            }
            let rows = pending.enumerated().map { idx, row in
                InspectionCodeRow(
                    cells: [InspectionCodeCell(number: row.number, text: row.line, kind: row.kind,
                                               oldNumber: row.oldNumber, newNumber: row.newNumber,
                                               syntax: spansByRow[idx], hasPatchPrefix: row.hasPatchPrefix)],
                    startsChange: row.change
                )
            }
            let notice = rowCount > rows.count ? "Showing the first \(rows.count) lines of this file. Copy or save the complete output for more." : nil
            sections.append(MergeReviewSection(id: sections.count, title: title,
                                                document: InspectionDocument(titles: [title], rows: rows, notice: notice, style: .patch)))
            pending = []; rowCount = 0
        }
        for line in InspectionDocument.lines(text) {
            if Task.isCancelled { return fallback(data, "Loading was cancelled.") }
            if oldLeft > 0 || newLeft > 0 {
                switch line.first {
                case "+" where newLeft > 0:
                    append(line, number: newNumber, oldNum: nil, newNum: newNumber, kind: .added, patchPrefix: true)
                    newLeft -= 1; newNumber += 1
                case "-" where oldLeft > 0:
                    append(line, number: oldNumber, oldNum: oldNumber, newNum: nil, kind: .deleted, patchPrefix: true)
                    oldLeft -= 1; oldNumber += 1
                case " " where oldLeft > 0 && newLeft > 0:
                    append(line, number: newNumber, oldNum: oldNumber, newNum: newNumber, kind: .unchanged, patchPrefix: true)
                    oldLeft -= 1; newLeft -= 1; oldNumber += 1; newNumber += 1
                case "\\": append(line, kind: .metadata)
                default: return fallback(data, "An incomplete or unfamiliar hunk is shown as raw Git output.")
                }
                continue
            }
            if line.hasPrefix("diff --git ") {
                finish()
                guard !line.contains("\"") else { return fallback(data, "Quoted paths are shown exactly as Git returned them.") }
                title = String(line.dropFirst("diff --git ".count))
                append(line, kind: .metadata)
            } else if line.hasPrefix("@@ ") {
                guard title != nil, let hunk = hunkHeader(line) else { return fallback(data, "Unrecognized hunk header.") }
                (oldNumber, oldLeft, newNumber, newLeft) = hunk
                append(line, kind: .hunk, change: true)
            } else {
                let metadata = ["index ", "--- ", "+++ ", "new file mode ", "deleted file mode ", "old mode ", "new mode ",
                                "similarity index ", "dissimilarity index ", "rename from ", "rename to ", "copy from ", "copy to ",
                                "Binary files ", "remerge ", "\\ No newline at end of file"]
                guard title != nil, metadata.contains(where: { line.hasPrefix($0) }) else {
                    return fallback(data, "Unrecognized patch metadata is shown as raw Git output.")
                }
                if line.hasPrefix("+++ b/") { title = String(line.dropFirst(6)) }
                else if line.hasPrefix("--- a/"), title?.hasPrefix("a/") == true { title = String(line.dropFirst(6)) }
                append(line, kind: line.hasPrefix("remerge CONFLICT") ? .conflict : .metadata,
                       change: line.hasPrefix("remerge CONFLICT"))
            }
        }
        guard oldLeft == 0, newLeft == 0 else { return fallback(data, "The hunk counts are incomplete.") }
        finish()
        guard !sections.isEmpty else { return fallback(data, "Unrecognized Git output.") }
        return MergeReviewDocument(raw: data, sections: sections, fallbackReason: nil)
    }

    private static func hunkHeader(_ line: String) -> (Int, Int, Int, Int)? {
        let parts = line.split(separator: " ", maxSplits: 4)
        guard parts.count >= 4, parts[0] == "@@", parts[3] == "@@" else { return nil }
        func range(_ value: Substring, prefix: Character) -> (Int, Int)? {
            guard value.first == prefix else { return nil }
            let pair = value.dropFirst().split(separator: ",", omittingEmptySubsequences: false)
            guard (1...2).contains(pair.count), let start = Int(pair[0]), start >= 0,
                  let count = pair.count == 2 ? Int(pair[1]) : 1, count >= 0 else { return nil }
            return (start, count)
        }
        guard let old = range(parts[1], prefix: "-"), let new = range(parts[2], prefix: "+") else { return nil }
        return (old.0, old.1, new.0, new.1)
    }

    private static func fallback(_ data: Data, _ reason: String) -> MergeReviewDocument {
        MergeReviewDocument(raw: data, sections: [], fallbackReason: reason)
    }
}
