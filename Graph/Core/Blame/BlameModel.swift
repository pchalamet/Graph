import Foundation

/// Commit metadata attached to one or more blamed lines.
struct BlameCommit: Hashable, Sendable {
    static let uncommittedSHA = String(repeating: "0", count: 40)
    static let uncommittedSHA256 = String(repeating: "0", count: 64)

    let sha: String
    let authorName: String
    let authorEmail: String
    let authorDate: Date
    let summary: String
    let previousSHA: String?
    let previousFilename: String?
    let isBoundary: Bool

    var shortSHA: String { String(sha.prefix(8)) }
    var isUncommitted: Bool { sha == Self.uncommittedSHA || sha == Self.uncommittedSHA256 }

    /// Compact display name for dense blame gutters (e.g. "Trong Duong" → "Trong D.").
    var compactAuthor: String {
        if isUncommitted { return "Uncommitted" }
        let trimmed = authorName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Unknown" }
        let tokens = trimmed.split(whereSeparator: \.isWhitespace)
        guard tokens.count >= 2, let first = tokens.first, let lastInitial = tokens.last?.first else {
            return trimmed
        }
        return "\(first) \(lastInitial)."
    }
}

/// Blame attribution for a single 1-based line in a file.
struct BlameLine: Hashable, Sendable {
    let lineNumber: Int
    let originalLineNumber: Int
    let commitSHA: String
    let filename: String?
}

/// Full blame result for one `(path, revision)` pair with O(1) lookup by 1-based line number.
struct BlameDocument: Equatable, Sendable {
    let path: String
    let revision: String?
    let commits: [String: BlameCommit]
    /// 0-based index corresponds to `lineNumber - 1`; `nil` if a line was absent.
    private let linesByIndex: [BlameLine?]
    let minDate: Date
    let maxDate: Date

    init(path: String, revision: String?, commits: [String: BlameCommit], lines: [BlameLine]) {
        self.path = path
        self.revision = revision
        self.commits = commits

        let maxLine = lines.map(\.lineNumber).max() ?? 0
        var indexed = [BlameLine?](repeating: nil, count: maxLine)
        for line in lines where line.lineNumber >= 1 && line.lineNumber <= maxLine {
            indexed[line.lineNumber - 1] = line
        }
        self.linesByIndex = indexed

        let dated = commits.values.filter { !$0.isUncommitted }.map(\.authorDate)
        self.minDate = dated.min() ?? .distantPast
        self.maxDate = dated.max() ?? .distantPast
    }

    var lineCount: Int { linesByIndex.count }
    var isEmpty: Bool { linesByIndex.isEmpty }

    /// O(1) lookup for a 1-based line number.
    func line(at number: Int) -> BlameLine? {
        let index = number - 1
        guard index >= 0, index < linesByIndex.count else { return nil }
        return linesByIndex[index]
    }

    func commit(forLine number: Int) -> BlameCommit? {
        guard let line = line(at: number) else { return nil }
        return commits[line.commitSHA]
    }

    /// Relative age in `0...1` (`0` = oldest commit in file, `1` = newest commit in file) for heat strips.
    func ageRatio(for sha: String) -> Double {
        guard let commit = commits[sha] else { return 0 }
        if commit.isUncommitted { return 1 }
        let span = maxDate.timeIntervalSince(minDate)
        guard span > 0 else { return 1 }
        let value = commit.authorDate.timeIntervalSince(minDate) / span
        return min(1, max(0, value))
    }
}

/// Pure Foundation parser for `git blame --porcelain` output.
enum BlameParser {
    private struct MutableCommit {
        var sha: String
        var authorName = ""
        var authorEmail = ""
        var authorTime: TimeInterval = 0
        var summary = ""
        var previousSHA: String?
        var previousFilename: String?
        var isBoundary = false
    }

    static func parse(_ output: String, path: String, revision: String?) -> BlameDocument {
        guard !output.isEmpty else {
            return BlameDocument(path: path, revision: revision, commits: [:], lines: [])
        }

        var commits: [String: MutableCommit] = [:]
        var lines: [BlameLine] = []

        var currentSHA: String?
        var currentOrigLine = 0
        var currentFinalLine = 0
        var currentFilename: String?

        for rawLine in output.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "\n" }) {
            let line = rawLine.hasSuffix("\r") ? rawLine.dropLast() : rawLine

            // Content line starts with a tab and terminates the current porcelain entry.
            if line.first == "\t" {
                if let sha = currentSHA {
                    lines.append(BlameLine(
                        lineNumber: currentFinalLine,
                        originalLineNumber: currentOrigLine,
                        commitSHA: sha,
                        filename: currentFilename
                    ))
                }
                currentSHA = nil
                currentOrigLine = 0
                currentFinalLine = 0
                currentFilename = nil
                continue
            }

            if currentSHA == nil {
                guard !line.isEmpty else { continue }
                let parts = line.split(separator: " ")
                guard parts.count >= 3,
                      GitRepository.isHexOID(parts[0]),
                      let orig = Int(parts[1]),
                      let final = Int(parts[2]) else { continue }
                let sha = String(parts[0])
                currentSHA = sha
                currentOrigLine = orig
                currentFinalLine = final
                if commits[sha] == nil {
                    commits[sha] = MutableCommit(sha: sha)
                }
                continue
            }

            guard let sha = currentSHA else { continue }

            if line.hasPrefix("author ") {
                commits[sha]?.authorName = String(line.dropFirst(7))
            } else if line.hasPrefix("author-mail ") {
                var mail = String(line.dropFirst(12)).trimmingCharacters(in: .whitespaces)
                if mail.hasPrefix("<") && mail.hasSuffix(">") && mail.count >= 2 {
                    mail = String(mail.dropFirst().dropLast())
                }
                commits[sha]?.authorEmail = mail
            } else if line.hasPrefix("author-time ") {
                if let ts = TimeInterval(line.dropFirst(12).trimmingCharacters(in: .whitespaces)) {
                    commits[sha]?.authorTime = ts
                }
            } else if line.hasPrefix("summary ") {
                commits[sha]?.summary = String(line.dropFirst(8))
            } else if line.hasPrefix("previous ") {
                let rest = line.dropFirst(9)
                if let space = rest.firstIndex(of: " ") {
                    commits[sha]?.previousSHA = String(rest[..<space])
                    commits[sha]?.previousFilename = Self.unquotePath(String(rest[rest.index(after: space)...]))
                } else if !rest.isEmpty {
                    commits[sha]?.previousSHA = String(rest)
                }
            } else if line == "boundary" {
                commits[sha]?.isBoundary = true
            } else if line.hasPrefix("filename ") {
                currentFilename = Self.unquotePath(String(line.dropFirst(9)))
            }
        }

        let frozen = commits.mapValues {
            BlameCommit(
                sha: $0.sha,
                authorName: $0.authorName,
                authorEmail: $0.authorEmail,
                authorDate: Date(timeIntervalSince1970: $0.authorTime),
                summary: $0.summary,
                previousSHA: $0.previousSHA,
                previousFilename: $0.previousFilename,
                isBoundary: $0.isBoundary
            )
        }

        return BlameDocument(path: path, revision: revision, commits: frozen, lines: lines)
    }

    /// Unquotes a C-escaped path emitted by `git blame --porcelain` when a path contains quotes, tabs, or backslashes.
    static func unquotePath(_ raw: String) -> String {
        guard raw.count >= 2, raw.first == "\"", raw.last == "\"" else { return raw }
        var bytes: [UInt8] = []
        let inner = Array(raw.utf8.dropFirst().dropLast())
        var i = 0
        while i < inner.count {
            let b = inner[i]
            if b == UInt8(ascii: "\\"), i + 1 < inner.count {
                let next = inner[i + 1]
                switch next {
                case UInt8(ascii: "a"): bytes.append(0x07); i += 2
                case UInt8(ascii: "b"): bytes.append(0x08); i += 2
                case UInt8(ascii: "t"): bytes.append(0x09); i += 2
                case UInt8(ascii: "n"): bytes.append(0x0A); i += 2
                case UInt8(ascii: "v"): bytes.append(0x0B); i += 2
                case UInt8(ascii: "f"): bytes.append(0x0C); i += 2
                case UInt8(ascii: "r"): bytes.append(0x0D); i += 2
                case UInt8(ascii: "\\"), UInt8(ascii: "\""): bytes.append(next); i += 2
                case UInt8(ascii: "0")...UInt8(ascii: "7"):
                    var val: UInt8 = 0
                    var len = 0
                    while len < 3, i + 1 + len < inner.count {
                        let d = inner[i + 1 + len]
                        guard d >= UInt8(ascii: "0"), d <= UInt8(ascii: "7") else { break }
                        val = val &* 8 &+ (d - UInt8(ascii: "0"))
                        len += 1
                    }
                    bytes.append(val)
                    i += 1 + len
                default:
                    bytes.append(next)
                    i += 2
                }
            } else {
                bytes.append(b)
                i += 1
            }
        }
        return String(bytes: bytes, encoding: .utf8) ?? String(bytes: bytes, encoding: .isoLatin1) ?? raw
    }
}
