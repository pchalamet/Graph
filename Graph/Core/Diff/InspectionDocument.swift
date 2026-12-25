import Foundation

enum InspectionLineKind: Sendable { case unchanged, added, deleted, modified, conflict, hunk, metadata, placeholder }

enum InspectionDocumentStyle: Sendable { case plain, patch, threeWay }

struct InspectionCodeCell: Sendable {
    let number: Int?
    let oldNumber: Int?
    let newNumber: Int?
    let text: String
    let kind: InspectionLineKind
    let syntax: [SyntaxSpan]?
    let hasPatchPrefix: Bool
    let widthUnits: Int
    let isShortened: Bool

    init(number: Int?, text: String, kind: InspectionLineKind,
         oldNumber: Int? = nil, newNumber: Int? = nil,
         syntax: [SyntaxSpan]? = nil, hasPatchPrefix: Bool = false) {
        self.number = number
        self.oldNumber = oldNumber
        self.newNumber = newNumber
        self.kind = kind
        self.hasPatchPrefix = hasPatchPrefix
        let prefix = text.prefix(4_096)
        isShortened = prefix.endIndex != text.endIndex
        self.text = String(prefix) + (isShortened ? " … [line shortened]" : "")
        let maxUTF16 = self.text.utf16.count
        if let syntax, !syntax.isEmpty {
            self.syntax = syntax.compactMap { span in
                guard span.start < maxUTF16 else { return nil }
                let clampedEnd = min(span.end, maxUTF16)
                guard clampedEnd > span.start else { return nil }
                return SyntaxSpan(start: span.start, length: clampedEnd - span.start, token: span.token)
            }
        } else {
            self.syntax = nil
        }
        widthUnits = self.text.utf16.count + self.text.utf8.reduce(0) { $0 + ($1 == 9 ? 7 : 0) }
    }
}

struct InspectionCodeRow: Sendable {
    let cells: [InspectionCodeCell]
    let startsChange: Bool
}

struct InspectionDocument: Sendable {
    let id = UUID()
    let titles: [String]
    let rows: [InspectionCodeRow]
    let notice: String?
    let style: InspectionDocumentStyle
    var changeRows: [Int] { rows.indices.filter { rows[$0].startsChange } }
    static let maximumRows = 20_000

    init(titles: [String], rows: [InspectionCodeRow], notice: String?, style: InspectionDocumentStyle = .plain) {
        self.titles = titles; self.rows = rows; self.style = style
        let shortened = rows.contains { $0.cells.contains(where: \.isShortened) }
        let combined = [notice, shortened ? "Long lines are shortened for display. Copy the complete source to read them in full." : nil]
            .compactMap { $0 }.joined(separator: " ")
        self.notice = combined.isEmpty ? nil : combined
    }

    static func lines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" { lines.removeLast() }
        return lines.map { $0.hasSuffix("\r") ? String($0.dropLast()) : $0 }
    }

    static func highlightLines(_ lines: [String], path: String) -> [[SyntaxSpan]]? {
        guard SyntaxSettings.isEnabled, !lines.isEmpty,
              let language = SyntaxLanguage.detect(path: path, firstLine: lines.first) else { return nil }
        let key = SyntaxCache.key(lines: lines, language: language)
        if let cached = SyntaxCache.shared.entry(for: key) { return cached.spans }
        let spans = TreeSitterHighlighter.shared.highlight(lines: lines, language: language)
        if !Task.isCancelled { SyntaxCache.shared.store(spans, for: key) }
        return spans
    }

    static func isConflictMarker(_ line: String) -> Bool {
        line.hasPrefix("<<<<<<<") || line.hasPrefix("=======")
            || line.hasPrefix(">>>>>>>") || line.hasPrefix("|||||||")
    }

    static func patch(_ text: String, title: String = "Changes") -> Self {
        let source = lines(text)
        let rows = source.prefix(maximumRows).enumerated().map { index, line -> InspectionCodeRow in
            let kind: InspectionLineKind
            if line.hasPrefix("+"), !line.hasPrefix("+++") { kind = .added }
            else if line.hasPrefix("-"), !line.hasPrefix("---") { kind = .deleted }
            else if line.hasPrefix("remerge ") { kind = .conflict }
            else if line.hasPrefix("@@") { kind = .hunk }
            else if line.hasPrefix("diff --git ") || line.hasPrefix("index ")
                || line.hasPrefix("--- ") || line.hasPrefix("+++ ") { kind = .metadata }
            else { kind = .unchanged }
            return InspectionCodeRow(cells: [InspectionCodeCell(number: index + 1, text: line, kind: kind)],
                                      startsChange: line.hasPrefix("@@") || line.hasPrefix("remerge CONFLICT"))
        }
        return Self(titles: [title], rows: rows,
                    notice: source.count > maximumRows ? "Showing the first \(maximumRows) lines. Copy the output to read it in full." : nil,
                    style: .plain)
    }

    static func merge(_ file: MergePreviewFile, showBase: Bool = false) -> Self {
        let first = showBase ? file.base : file.ours
        let ours = lines(first?.text ?? ""), result = lines(file.result.text ?? ""), theirs = lines(file.theirs.text ?? "")
        let titles = [showBase ? "BASE" : "OURS · \(shortLabel(file.ours.label))", "MERGE RESULT", "THEIRS · \(shortLabel(file.theirs.label))"]
        let firstPath = first?.path.display ?? file.path.display
        let resultPath = file.result.path.display
        let theirsPath = file.theirs.path.display
        let oursSyntax = highlightLines(ours, path: firstPath)
        let resultSyntax = highlightLines(result, path: resultPath)
        let theirsSyntax = highlightLines(theirs, path: theirsPath)
        let largest = max(ours.count, result.count, theirs.count)
        guard largest <= 5_000 else {
            let rows = (0..<min(largest, maximumRows)).map { index in
                InspectionCodeRow(cells: [
                    cell(ours, index, syntax: oursSyntax),
                    cell(result, index, syntax: resultSyntax),
                    cell(theirs, index, syntax: theirsSyntax)
                ], startsChange: false)
            }
            return Self(titles: titles, rows: rows, notice: largest > maximumRows
                        ? "Large file: first \(maximumRows) lines shown without alignment. Open the full diff for more."
                        : "Large file: numbered snapshots are shown without line alignment.",
                        style: .threeWay)
        }
        let a = alignment(old: ours, result: result)
        let b = alignment(old: theirs, result: result)
        var rows: [InspectionCodeRow] = []
        var previousChange = false
        for index in 0...result.count {
            if Task.isCancelled { break }
            let deletedA = a.before[index] ?? [], deletedB = b.before[index] ?? []
            for offset in 0..<max(deletedA.count, deletedB.count) {
                let left = offset < deletedA.count ? deletedA[offset] : nil
                let right = offset < deletedB.count ? deletedB[offset] : nil
                rows.append(InspectionCodeRow(cells: [cell(ours, left, kind: .deleted, syntax: oursSyntax),
                                                      InspectionCodeCell(number: nil, text: "", kind: .placeholder),
                                                      cell(theirs, right, kind: .deleted, syntax: theirsSyntax)], startsChange: !previousChange))
                previousChange = true
            }
            guard index < result.count else { continue }
            let left = a.at[index], right = b.at[index]
            let marker = isConflictMarker(result[index])
            let changed = (left.map { ours[$0] != result[index] } ?? true)
                || (right.map { theirs[$0] != result[index] } ?? true)
            let resultSpans = marker ? nil : (resultSyntax.flatMap { $0.indices.contains(index) ? $0[index] : nil })
            rows.append(InspectionCodeRow(cells: [
                cell(ours, left, kind: left.map { ours[$0] == result[index] } == true ? .unchanged : .modified, syntax: oursSyntax),
                InspectionCodeCell(number: index + 1, text: result[index], kind: marker ? .conflict : changed ? .modified : .unchanged, syntax: resultSpans),
                cell(theirs, right, kind: right.map { theirs[$0] == result[index] } == true ? .unchanged : .modified, syntax: theirsSyntax)
            ], startsChange: result[index].hasPrefix("<<<<<<<") || changed && !previousChange))
            previousChange = changed
        }
        return Self(titles: titles, rows: rows, notice: nil, style: .threeWay)
    }

    private static func cell(_ lines: [String], _ index: Int?, kind: InspectionLineKind = .unchanged,
                             syntax: [[SyntaxSpan]]? = nil) -> InspectionCodeCell {
        guard let index, lines.indices.contains(index) else {
            return InspectionCodeCell(number: nil, text: "", kind: .placeholder)
        }
        let spans = syntax.flatMap { $0.indices.contains(index) ? $0[index] : nil }
        return InspectionCodeCell(number: index + 1, text: lines[index], kind: kind, syntax: spans)
    }

    private static func shortLabel(_ label: String) -> String {
        for prefix in ["refs/heads/", "refs/remotes/", "refs/tags/"] where label.hasPrefix(prefix) {
            return String(label.dropFirst(prefix.count))
        }
        return label
    }

    private struct Alignment {
        var at: [Int: Int] = [:]
        var before: [Int: [Int]] = [:]
    }

    private static func alignment(old: [String], result: [String]) -> Alignment {
        let ops = LineDiff.diffLines(old, result)
        let document = DiffDocument.build(old: old, new: result, ops: ops, wordDiff: false)
        var output = Alignment(), cursor = 0
        for row in document.sideBySide.rows {
            if let number = row.right?.number {
                if let left = row.left?.number { output.at[number - 1] = left - 1 }
                cursor = number
            } else if let left = row.left?.number { output.before[cursor, default: []].append(left - 1) }
        }
        return output
    }
}
