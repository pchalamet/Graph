import Foundation

struct Commit: Identifiable, Hashable, Sendable {
    let id: String              // full SHA
    let parents: [String]
    let authorName: String
    let authorEmail: String
    let date: Date
    let subject: String
    let body: String
    var refs: [GitRef] = []

    var shortID: String { String(id.prefix(8)) }
    var isMerge: Bool { parents.count > 1 }
    var fullMessage: String { body.isEmpty ? subject : subject + "\n\n" + body }
}

enum RefKind: String, Sendable, Hashable {
    case localBranch, remoteBranch, tag, head, stash
}

struct GitRef: Identifiable, Hashable, Sendable {
    var id: String { fullName }
    let fullName: String        // refs/heads/main, refs/remotes/origin/main, refs/tags/v1
    let name: String            // main, origin/main, v1
    let kind: RefKind
    let target: String          // commit SHA
    var isCurrent: Bool = false
    var upstream: String? = nil
    var ahead: Int = 0
    var behind: Int = 0
    /// Folder of the worktree that has this local branch checked out, this one included.
    var worktreePath: String? = nil
    /// Resolved remote name when known (handles remotes whose name contains `/`).
    var explicitRemoteName: String? = nil

    /// A worktree other than this one holds the branch, so git refuses to check it out or delete it here.
    var isCheckedOutElsewhere: Bool { kind == .localBranch && !isCurrent && worktreePath != nil }

    var remoteName: String? {
        guard kind == .remoteBranch else { return nil }
        if let explicitRemoteName, !explicitRemoteName.isEmpty { return explicitRemoteName }
        return name.split(separator: "/").first.map(String.init)
    }
}

struct GitRemote: Identifiable, Hashable, Sendable {
    var id: String { name }
    let name: String
    let fetchURL: String
    let pushURL: String

    var hasDistinctPushURL: Bool {
        !pushURL.isEmpty && pushURL != fetchURL
    }
}

struct Stash: Identifiable, Hashable, Sendable {
    var id: String { ref }
    let ref: String             // stash@{0}
    let sha: String
    let message: String
    let date: Date
}

/// One entry of `git worktree list`.
struct GitWorktree: Identifiable, Hashable, Sendable {
    var id: String { path }
    let path: String
    var head: String? = nil
    var branch: String? = nil           // nil = detached
    var isMain = false
    var isBare = false
    /// The worktree open in this repository window.
    var isCurrent = false
    /// Non-nil when locked; empty when no reason was given.
    var lockReason: String? = nil
    /// Non-nil when the folder is gone and `git worktree prune` would forget it.
    var prunableReason: String? = nil

    var name: String { (path as NSString).lastPathComponent }
    var isLocked: Bool { lockReason != nil }
    var isPrunable: Bool { prunableReason != nil }
    var refLabel: String { branch ?? head.map { String($0.prefix(8)) } ?? "bare" }
    var canOpen: Bool { !isCurrent && !isPrunable && !isBare }
    var canRemove: Bool { !isMain && !isCurrent && !isPrunable && !isLocked }
}

/// Sync state of a Git submodule from `git submodule status`.
enum SubmoduleState: String, Hashable, Sendable {
    /// Checked-out commit matches the gitlink recorded in the parent repository.
    case clean
    /// Not initialized or not cloned yet (`-` prefix).
    case uninitialized
    /// Checked-out commit differs from the gitlink recorded in the parent (`+` prefix).
    case commitChanged
    /// Submodule gitlink has an unresolved merge conflict (`U` prefix).
    case conflicted
}

/// One Git submodule configured in the repository (direct or nested).
struct GitSubmodule: Identifiable, Hashable, Sendable {
    var id: String { path }
    /// Logical key in `.gitmodules` (`submodule.<name>.*`). Often equals `path`, but may differ.
    let name: String
    /// Relative path inside the enclosing repository (POSIX `/` separators).
    let path: String
    /// Resolved absolute path on disk.
    let absolutePath: String
    /// Configured remote URL from `.gitmodules` (or `.git/config`).
    var url: String = ""
    /// Optional tracking branch from `.gitmodules` (`submodule.<name>.branch`).
    var branch: String? = nil
    /// Commit SHA reported by `git submodule status`.
    var headSHA: String = ""
    /// Optional human-readable ref description from `git submodule status`.
    var describe: String? = nil
    var state: SubmoduleState = .clean
    /// Whether the submodule working tree has uncommitted or untracked changes.
    var isDirty: Bool = false
    /// Nesting depth: 0 for direct submodules, 1+ for nested submodules.
    var depth: Int = 0
    /// Relative path of the enclosing submodule when nested (`nil` for direct submodules).
    var parentPath: String? = nil

    var displayName: String { (path as NSString).lastPathComponent }
    var shortSHA: String { String(headSHA.prefix(8)) }
    var isDirect: Bool { depth == 0 }
    var isInitialized: Bool { state != .uninitialized }
    var canOpen: Bool { isInitialized }

    /// Compact label displayed on the trailing edge of a sidebar row.
    var refLabel: String {
        switch state {
        case .uninitialized: return "uninit"
        case .conflicted: return "conflict"
        case .clean, .commitChanged:
            if let describe, !describe.isEmpty {
                if describe.hasPrefix("heads/") { return String(describe.dropFirst("heads/".count)) }
                if describe.hasPrefix("tags/") { return String(describe.dropFirst("tags/".count)) }
                return describe
            }
            if let branch, !branch.isEmpty { return branch }
            return shortSHA
        }
    }
}

/// Submodule change flags parsed from the 4-character `sub` token (`S<c><m><u>`) of `git status --porcelain=v2`.
struct SubmoduleChangeState: Hashable, Sendable {
    let commitChanged: Bool
    let hasModifiedContent: Bool
    let hasUntrackedContent: Bool

    var isDirty: Bool { hasModifiedContent || hasUntrackedContent }

    /// Parses the `sub` token from `git status --porcelain=v2`. Returns `nil` for non-submodules (`N...`).
    init?(porcelainField field: String) {
        let chars = Array(field)
        guard chars.count == 4, chars[0] == "S" else { return nil }
        commitChanged = chars[1] == "C"
        hasModifiedContent = chars[2] == "M"
        hasUntrackedContent = chars[3] == "U"
    }

    init(commitChanged: Bool = false, hasModifiedContent: Bool = false, hasUntrackedContent: Bool = false) {
        self.commitChanged = commitChanged
        self.hasModifiedContent = hasModifiedContent
        self.hasUntrackedContent = hasUntrackedContent
    }
}

enum FileStatusCode: Character, Sendable {
    case modified = "M", added = "A", deleted = "D", renamed = "R", copied = "C"
    case untracked = "?", unmerged = "U", typeChanged = "T", ignored = "!", unmodified = "."

    var label: String {
        switch self {
        case .modified: "Modified"
        case .added: "Added"
        case .deleted: "Deleted"
        case .renamed: "Renamed"
        case .copied: "Copied"
        case .untracked: "Untracked"
        case .unmerged: "Conflict"
        case .typeChanged: "Type Changed"
        case .ignored: "Ignored"
        case .unmodified: "Unmodified"
        }
    }
    var letter: String { self == .untracked ? "U" : (self == .unmerged ? "!" : String(rawValue)) }
}

struct FileChange: Identifiable, Hashable, Sendable {
    var id: String { (staged ? "S:" : "W:") + path }
    let path: String
    let oldPath: String?
    let status: FileStatusCode
    let staged: Bool
    var additions: Int = 0
    var deletions: Int = 0
    var submoduleState: SubmoduleChangeState? = nil

    var isSubmodule: Bool { submoduleState != nil }
    var fileName: String { (path as NSString).lastPathComponent }
    var directory: String { (path as NSString).deletingLastPathComponent }
}

/// A multi-step git operation that is paused (usually on conflicts) and can be continued or aborted.
enum RepoOperation: String, Sendable, Equatable, CaseIterable {
    case merge, rebase, cherryPick, revert
    /// `git am` applying a mailbox patch.
    case am

    var title: String {
        switch self {
        case .merge: "Merge"
        case .rebase: "Rebase"
        case .cherryPick: "Cherry-pick"
        case .revert: "Revert"
        case .am: "Patch apply"
        }
    }
    var inProgressTitle: String { "\(title) in progress" }
    /// Everything except a merge can skip the current step.
    var canSkip: Bool { self != .merge }
    /// How the operation reads in a sentence ("Abort the …?").
    var noun: String { self == .am ? "patch apply" : command }
    /// The git sub-command name.
    var command: String {
        switch self {
        case .merge: "merge"
        case .rebase: "rebase"
        case .cherryPick: "cherry-pick"
        case .revert: "revert"
        case .am: "am"
        }
    }
}

struct WorkingTreeStatus: Sendable, Equatable {
    var branch: String? = nil
    var upstream: String? = nil
    var ahead = 0
    var behind = 0
    var staged: [FileChange] = []
    var unstaged: [FileChange] = []
    var conflicted: [FileChange] = []
    var mergeInProgress = false
    var rebaseInProgress = false
    /// Which operation is paused, if any (`mergeInProgress` / `rebaseInProgress` mirror it).
    var operation: RepoOperation? = nil

    var isClean: Bool { staged.isEmpty && unstaged.isEmpty && conflicted.isEmpty }
}

/// Changed file inside a commit.
struct CommitFile: Identifiable, Hashable, Sendable {
    var id: String { path }
    let path: String
    let oldPath: String?
    let status: FileStatusCode
    let additions: Int
    let deletions: Int
}

/// What a diff is comparing. `nil` revisions mean the working tree.
enum DiffSource: Hashable, Sendable, Codable {
    case workingTree(path: String)          // index → worktree
    case staged(path: String)               // HEAD → index
    case commit(sha: String, path: String)  // sha^ → sha
    case compare(a: String, b: String, path: String, oldPath: String? = nil)
    case snapshots(a: DiffSide, b: DiffSide)

    var path: String {
        switch self {
        case .workingTree(let p), .staged(let p), .commit(_, let p), .compare(_, _, let p, _): p
        case .snapshots(_, let b): b.path
        }
    }

    var isObjectSnapshot: Bool {
        if case .snapshots = self { return true }
        return false
    }
}

/// Payload for opening a standalone diff window.
struct DiffWindowRequest: Hashable, Codable, Sendable {
    let repoPath: String
    let source: DiffSource
    var showBlame: Bool = false

    let showCommitFiles: Bool
    var showsFile = false

    init(repoPath: String, source: DiffSource, showBlame: Bool = false, showCommitFiles: Bool = false) {
        self.showCommitFiles = showCommitFiles
        self.repoPath = repoPath
        self.source = source
        self.showBlame = showBlame
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        repoPath = try container.decode(String.self, forKey: .repoPath)
        source = try container.decode(DiffSource.self, forKey: .source)
        showsFile = try container.decodeIfPresent(Bool.self, forKey: .showsFile) ?? false
        showCommitFiles = try container.decodeIfPresent(Bool.self, forKey: .showCommitFiles) ?? false
        showBlame = try container.decodeIfPresent(Bool.self, forKey: .showBlame) ?? false
    }
}

/// How two revisions are compared in the multi-file compare window.
enum CompareMode: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Direct snapshot difference between A and B (`git diff A..B`).
    case twoDot
    /// Changes introduced on B since its merge-base with A (`git diff A...B`, PR-style).
    case threeDot

    var id: String { rawValue }

    var title: String {
        switch self {
        case .twoDot: "Direct (A..B)"
        case .threeDot: "Since Common Ancestor (A...B)"
        }
    }

    var shortTitle: String {
        switch self {
        case .twoDot: "Direct"
        case .threeDot: "Merge Base"
        }
    }
}

/// Payload for opening a standalone multi-file comparison window.
/// An empty `targetRef` compares `baseRef` against the working copy.
struct CompareRequest: Hashable, Codable, Sendable {
    let repoPath: String
    var baseRef: String
    var baseLabel: String
    var targetRef: String
    var targetLabel: String
    var mode: CompareMode = .twoDot

    var isComparingWorkingTree: Bool { targetRef.isEmpty }
}
