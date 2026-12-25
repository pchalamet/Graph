import Foundation

/// Action applied to a single commit during an interactive rebase.
enum RebaseAction: String, CaseIterable, Identifiable, Sendable {
    case pick
    case reword
    case squash
    case fixup
    case drop

    var id: String { rawValue }

    var title: String {
        switch self {
        case .pick: "Pick"
        case .reword: "Reword"
        case .squash: "Squash"
        case .fixup: "Fixup"
        case .drop: "Drop"
        }
    }

    var shortKey: String {
        switch self {
        case .pick: "P"
        case .reword: "R"
        case .squash: "S"
        case .fixup: "F"
        case .drop: "D"
        }
    }

    var summary: String {
        switch self {
        case .pick: "Keep commit as is"
        case .reword: "Keep commit, edit its message"
        case .squash: "Fold into the previous commit and combine messages"
        case .fixup: "Fold into the previous commit and discard this message"
        case .drop: "Remove commit from history"
        }
    }

    var foldsIntoPrevious: Bool { self == .squash || self == .fixup }
}

/// One commit row inside an interactive rebase plan.
struct RebaseEntry: Identifiable, Equatable, Sendable {
    let id: String          // full commit SHA
    let shortSHA: String
    let authorName: String
    let date: Date
    let originalSubject: String
    let originalBody: String
    let isMerge: Bool
    var action: RebaseAction = .pick
    /// Custom message replacing the default when `.reword` or when leading/folding a `.squash` group.
    var editedMessage: String? = nil

    var originalMessage: String {
        originalBody.isEmpty ? originalSubject : "\(originalSubject)\n\n\(originalBody)"
    }

    var effectiveMessage: String {
        if let edited = editedMessage?.trimmingCharacters(in: .whitespacesAndNewlines), !edited.isEmpty {
            return edited
        }
        return originalMessage
    }

    init(commit: Commit, action: RebaseAction = .pick) {
        self.id = commit.id
        self.shortSHA = commit.shortID
        self.authorName = commit.authorName
        self.date = commit.date
        self.originalSubject = commit.subject
        self.originalBody = commit.body
        self.isMerge = commit.isMerge
        self.action = action
    }

    init(
        id: String,
        shortSHA: String,
        authorName: String,
        date: Date = .distantPast,
        originalSubject: String,
        originalBody: String = "",
        isMerge: Bool = false,
        action: RebaseAction = .pick,
        editedMessage: String? = nil
    ) {
        self.id = id
        self.shortSHA = shortSHA
        self.authorName = authorName
        self.date = date
        self.originalSubject = originalSubject
        self.originalBody = originalBody
        self.isMerge = isMerge
        self.action = action
        self.editedMessage = editedMessage
    }
}

/// Pure, testable representation of a `git rebase -i` plan (entries ordered oldest → newest).
struct InteractiveRebasePlan: Equatable, Sendable {
    /// Base commit SHA onto which entries are replayed; `nil` means `--root`.
    let onto: String?
    var entries: [RebaseEntry]
    var autostash: Bool = false

    enum ValidationError: Equatable, Sendable {
        case empty
        case allDropped
        case firstActiveCannotSquash(shortSHA: String)
        case emptyMessage(shortSHA: String)
        case containsMergeCommit(shortSHA: String)

        var description: String {
            switch self {
            case .empty:
                "There are no commits to rebase."
            case .allDropped:
                "At least one commit must remain (all commits are marked Drop)."
            case .firstActiveCannotSquash(let sha):
                "The first kept commit (\(sha)) cannot be Squashed or Fixup’d because there is no preceding commit in this rebase to fold it into."
            case .emptyMessage(let sha):
                "Commit \(sha) requires a non-empty commit message."
            case .containsMergeCommit(let sha):
                "Merge commit \(sha) is inside this range. Interactive rebase only supports linear commit ranges."
            }
        }
    }

    var isRoot: Bool { onto == nil }

    func validate() -> ValidationError? {
        guard !entries.isEmpty else { return .empty }
        if let merge = entries.first(where: { $0.isMerge }) {
            return .containsMergeCommit(shortSHA: merge.shortSHA)
        }
        let active = entries.filter { $0.action != .drop }
        guard let first = active.first else { return .allDropped }
        if first.action.foldsIntoPrevious {
            return .firstActiveCannotSquash(shortSHA: first.shortSHA)
        }
        for entry in active where entry.action == .reword {
            let msg = (entry.editedMessage ?? entry.originalMessage).trimmingCharacters(in: .whitespacesAndNewlines)
            if msg.isEmpty {
                return .emptyMessage(shortSHA: entry.shortSHA)
            }
        }
        return nil
    }

    /// Number of commits that will exist after this rebase completes.
    var resultingCommitCount: Int {
        entries.filter { $0.action == .pick || $0.action == .reword }.count
    }

    var summaryText: String {
        let total = entries.count
        let result = resultingCommitCount
        var details: [String] = []
        let reworded = entries.filter { $0.action == .reword }.count
        let squashed = entries.filter { $0.action == .squash }.count
        let fixed = entries.filter { $0.action == .fixup }.count
        let dropped = entries.filter { $0.action == .drop }.count
        if reworded > 0 { details.append("\(reworded) reworded") }
        if squashed > 0 { details.append("\(squashed) squashed") }
        if fixed > 0 { details.append("\(fixed) fixup") }
        if dropped > 0 { details.append("\(dropped) dropped") }
        let suffix = details.isEmpty ? "" : " (\(details.joined(separator: ", ")))"
        return "\(total) commit\(total == 1 ? "" : "s") → \(result)\(suffix)"
    }

    /// Returns the index of the head (`pick`/`reword`) entry that `index` folds into (or `index` itself).
    func groupHeadIndex(for index: Int) -> Int? {
        guard entries.indices.contains(index), entries[index].action != .drop else { return nil }
        if !entries[index].action.foldsIntoPrevious { return index }
        var i = index - 1
        while i >= 0 {
            if entries[i].action == .pick || entries[i].action == .reword { return i }
            i -= 1
        }
        return nil
    }

    /// Default combined message for a `pick`/`reword` entry and any immediately following `.squash` entries.
    func defaultCombinedMessage(forGroupAt headIndex: Int) -> String {
        guard entries.indices.contains(headIndex) else { return "" }
        var parts = [entries[headIndex].effectiveMessage]
        var i = headIndex + 1
        while i < entries.count {
            let e = entries[i]
            if e.action == .drop { i += 1; continue }
            if e.action == .squash {
                parts.append(e.effectiveMessage)
                i += 1
            } else if e.action == .fixup {
                i += 1
            } else {
                break
            }
        }
        return parts.joined(separator: "\n\n")
    }

    /// Builds a fully non-interactive `git-rebase-todo` plus commit-message files.
    ///
    /// Uses `pick`/`fixup`/`drop` together with guarded `exec` steps for any `reword` or `squash` message update.
    /// Recording `HEAD` before each `pick`/`fixup` ensures that if a step conflicts and the user chooses `Skip`
    /// (`git rebase --skip`), the skipped commit's message never overwrites `onto` or an earlier commit.
    func buildTodoAndMessages(messageDirectory: URL, gitExecutable: String = GitRunner.gitPath) -> (todo: String, messageFiles: [(url: URL, content: String)]) {
        let quotedGit = Self.shellQuote(gitExecutable)
        var lines: [String] = []
        var files: [(URL, String)] = []
        var headCheckIndex = 0

        func headMarkerPath() -> String {
            defer { headCheckIndex += 1 }
            return Self.shellQuote(messageDirectory.appendingPathComponent(String(format: "head-%03d.txt", headCheckIndex)).path)
        }

        func addMessageFile(_ content: String) -> String {
            let fileURL = messageDirectory.appendingPathComponent(String(format: "msg-%03d.txt", files.count))
            files.append((fileURL, content))
            return Self.shellQuote(fileURL.path)
        }

        var i = 0
        while i < entries.count {
            let entry = entries[i]
            if entry.action == .drop {
                lines.append("drop \(entry.id)")
                i += 1
                continue
            }

            // Head of a kept commit group (`pick` or `reword`).
            let customPickHeadEdit = entry.action == .pick
                && entry.editedMessage?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            let headNeedsAmend = (entry.action == .reword) || customPickHeadEdit

            if headNeedsAmend {
                let marker = headMarkerPath()
                let msgFile = addMessageFile(entry.effectiveMessage + "\n")
                lines.append("exec \(quotedGit) rev-parse HEAD > \(marker)")
                lines.append("pick \(entry.id)")
                lines.append("exec if test \"$(\(quotedGit) rev-parse HEAD)\" != \"$(cat \(marker))\"; then \(quotedGit) commit --amend --allow-empty --no-verify -F \(msgFile); fi")
            } else {
                lines.append("pick \(entry.id)")
            }

            var j = i + 1
            while j < entries.count {
                let next = entries[j]
                if next.action == .drop {
                    lines.append("drop \(next.id)")
                    j += 1
                } else if next.action == .fixup {
                    lines.append("fixup \(next.id)")
                    j += 1
                } else if next.action == .squash {
                    if customPickHeadEdit {
                        // The group leader already carries an explicit combined message override.
                        lines.append("fixup \(next.id)")
                    } else {
                        let marker = headMarkerPath()
                        let msgFile = addMessageFile(next.effectiveMessage + "\n")
                        lines.append("exec \(quotedGit) rev-parse HEAD > \(marker)")
                        lines.append("fixup \(next.id)")
                        lines.append("exec if test \"$(\(quotedGit) rev-parse HEAD)\" != \"$(cat \(marker))\"; then { printf '%s\\n\\n' \"$(\(quotedGit) log -1 --format=%B HEAD)\"; cat \(msgFile); } | \(quotedGit) commit --amend --allow-empty --no-verify -F -; fi")
                    }
                    j += 1
                } else {
                    break
                }
            }

            i = j
        }

        return (lines.joined(separator: "\n") + "\n", files)
    }

    static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
