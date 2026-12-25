import Foundation

/// How the Commit Graph search query is evaluated.
enum HistorySearchMode: String, CaseIterable, Identifiable, Sendable {
    /// Instant client-side filter over loaded commits (message, author, SHA); press Return for full-history search.
    case quick
    /// Server-side `git log --grep` across full commit messages.
    case message
    /// Server-side `git log -S` (pickaxe) matching commits that add or remove a literal string.
    case content
    /// Server-side `git log -G` matching commits whose diff patch matches a regular expression.
    case regex
    /// Server-side `git log --author` across full history.
    case author
    /// Server-side `git log -- <path>` filtering commits that touch a file or directory.
    case path

    var id: String { rawValue }

    var title: String {
        switch self {
        case .quick: "Quick"
        case .message: "Message"
        case .content: "Code (-S)"
        case .regex: "Regex (-G)"
        case .author: "Author"
        case .path: "Path"
        }
    }

    var shortBadge: String {
        switch self {
        case .quick: "Quick"
        case .message: "Msg"
        case .content: "-S"
        case .regex: "-G"
        case .author: "Author"
        case .path: "Path"
        }
    }

    var placeholder: String {
        switch self {
        case .quick: "Search message, author, SHA"
        case .message: "Search commit messages (--grep)"
        case .content: "Search added/removed text (-S)"
        case .regex: "Search diff regex (-G)"
        case .author: "Search author name or email"
        case .path: "Filter by file or folder path"
        }
    }

    var symbol: String {
        switch self {
        case .quick: "magnifyingglass"
        case .message: "text.bubble"
        case .content: "chevron.left.forwardslash.chevron.right"
        case .regex: "asterisk"
        case .author: "person"
        case .path: "doc.text"
        }
    }

    var isServerOnly: Bool { self != .quick }
}

/// Complete search + filter specification for the Commit Graph.
struct HistorySearchQuery: Equatable, Hashable, Sendable {
    static let defaultLimit = 500

    var text: String = ""
    var mode: HistorySearchMode = .quick
    var authorFilter: String = ""
    var pathFilter: String = ""
    var sinceDate: Date? = nil
    var untilDate: Date? = nil
    var caseSensitive: Bool = false
    /// Set when the user presses Return (or clicks "Search Full History") while in `.quick` mode.
    var fullHistoryInQuickMode: Bool = false
    var limit: Int = defaultLimit

    var trimmedText: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedAuthor: String { authorFilter.trimmingCharacters(in: .whitespacesAndNewlines) }
    var trimmedPath: String { pathFilter.trimmingCharacters(in: .whitespacesAndNewlines) }

    var hasAdvancedFilters: Bool {
        !trimmedAuthor.isEmpty || !trimmedPath.isEmpty || sinceDate != nil || untilDate != nil || caseSensitive
    }

    var activeFilterCount: Int {
        var count = 0
        if !trimmedAuthor.isEmpty { count += 1 }
        if !trimmedPath.isEmpty { count += 1 }
        if sinceDate != nil { count += 1 }
        if untilDate != nil { count += 1 }
        if caseSensitive { count += 1 }
        return count
    }

    var isActive: Bool {
        !trimmedText.isEmpty || !trimmedAuthor.isEmpty || !trimmedPath.isEmpty || sinceDate != nil || untilDate != nil
    }

    /// True when this query must run `git log` instead of filtering only the in-memory commit list.
    var requiresServerSearch: Bool {
        guard isActive else { return false }
        if mode != .quick { return true }
        if fullHistoryInQuickMode { return true }
        return !trimmedAuthor.isEmpty || !trimmedPath.isEmpty || sinceDate != nil || untilDate != nil
    }

    /// True when `trimmedText` could be a hex commit SHA (4..64 hex characters for SHA-1 or SHA-256).
    var looksLikeCommitSHA: Bool {
        let s = trimmedText
        guard s.count >= 4 && s.count <= 64 else { return false }
        return s.unicodeScalars.allSatisfy { scalar in
            (scalar >= "0" && scalar <= "9")
                || (scalar >= "a" && scalar <= "f")
                || (scalar >= "A" && scalar <= "F")
        }
    }

    /// Builds `git log` arguments for this query.
    /// - Parameter quickOverrideFlag: When evaluating `.quick` in full-history mode, callers run separate passes
    ///   (e.g. `--grep` and `--author`) and merge results.
    func gitLogArguments(
        ref: String?,
        includeRemotes: Bool,
        includeHead: Bool = true,
        quickOverrideFlag: String? = nil
    ) -> [String] {
        var args = [
            "log", "--topo-order", "-n", String(max(1, limit)),
            "--format=%H\u{1f}%P\u{1f}%an\u{1f}%ae\u{1f}%at\u{1f}%s\u{1f}%b\u{1e}",
        ]

        if ref == nil {
            args += includeRemotes ? ["--branches", "--tags", "--remotes"] : ["--branches", "--tags"]
        }

        if !caseSensitive {
            args.append("--regexp-ignore-case")
        }

        let queryText = trimmedText
        var paths: [String] = []

        if !queryText.isEmpty {
            switch mode {
            case .quick:
                if let flag = quickOverrideFlag {
                    args.append("--fixed-strings")
                    args.append("\(flag)=\(queryText)")
                } else {
                    args.append("--fixed-strings")
                    args.append("--grep=\(queryText)")
                }
            case .message:
                args.append("--fixed-strings")
                args.append("--grep=\(queryText)")
            case .content:
                args += ["-S", queryText]
            case .regex:
                args += ["-E", "-G", queryText]
            case .author:
                args.append("--fixed-strings")
                args.append("--author=\(queryText)")
            case .path:
                paths.append(contentsOf: Self.splitPaths(queryText))
            }
        }

        if !trimmedAuthor.isEmpty, mode != .author {
            if mode == .regex {
                args.append("--author=\(NSRegularExpression.escapedPattern(for: trimmedAuthor))")
            } else {
                if !args.contains("--fixed-strings") {
                    args.append("--fixed-strings")
                }
                args.append("--author=\(trimmedAuthor)")
            }
        }

        if let sinceDate {
            args.append("--since=\(Self.formatISO8601(sinceDate))")
        }
        if let untilDate {
            args.append("--until=\(Self.formatISO8601(untilDate))")
        }

        if !trimmedPath.isEmpty {
            paths.append(contentsOf: Self.splitPaths(trimmedPath))
        }

        // Deduplicate while keeping order.
        var seenPaths = Set<String>()
        let uniquePaths = paths.filter { !$0.isEmpty && seenPaths.insert($0).inserted }

        if uniquePaths.count == 1,
           !uniquePaths[0].hasSuffix("/"),
           !uniquePaths[0].contains("*"),
           mode != .content && mode != .regex {
            args.append("--follow")
        }

        args.append("--end-of-options")
        if let ref {
            args.append(ref)
        } else if includeHead {
            args.append("HEAD")
        }

        args.append("--")
        if !uniquePaths.isEmpty {
            args.append(contentsOf: uniquePaths)
        }

        return args
    }

    static func splitPaths(_ raw: String) -> [String] {
        raw.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func formatISO8601(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }
}
