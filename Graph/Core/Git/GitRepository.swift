import Foundation

/// Async Git API with libgit2 fast paths for local reads. Stateless apart from the path; safe to use from any task.
struct GitRepository: Sendable {
    let url: URL
    private let git: GitRunner
    private var local: LocalGitReader { LocalGitReader(directory: url) }

    var name: String { url.lastPathComponent }

    init(url: URL, gitExecutable: String = GitRunner.gitPath) {
        self.url = url
        self.git = GitRunner(workingDirectory: url, executable: gitExecutable)
    }

    var gitExecutable: String { git.executable }

    /// Resolves the top-level working tree for any folder inside a repository.
    static func open(_ folder: URL) async throws -> GitRepository {
        let top = try await GitRunner(workingDirectory: folder).run(["rev-parse", "--show-toplevel"])
        return GitRepository(url: URL(fileURLWithPath: top.trimmingCharacters(in: .whitespacesAndNewlines)))
    }

    /// Infers a local folder name from an HTTPS or SSH remote URL (e.g. `https://github.com/org/repo.git` → `repo`).
    static func inferredRepositoryName(from remoteURL: String) -> String {
        var trimmed = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while trimmed.hasSuffix("/") { trimmed.removeLast() }
        guard !trimmed.isEmpty else { return "" }
        let lastSegment = trimmed.split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? ""
        if lastSegment.lowercased().hasSuffix(".git") {
            return String(lastSegment.dropLast(4))
        }
        return lastSegment
    }

    /// Clones `remoteURL` into `destination` and returns the opened repository. Cancelling the calling task
    /// stops the clone and removes what it had written. `sshKey` is saved as the new repository's key.
    static func clone(remoteURL: String, to destination: URL, sshKey: String? = nil, username: String? = nil,
                      account: GitHubCLIPin? = nil, recurseSubmodules: Bool = false,
                      environment: [String: String] = [:],
                      progress: (@Sendable (CloneProgress) -> Void)? = nil) async throws -> GitRepository {
        let trimmedURL = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else {
            throw GitError(command: "clone", status: 1, stderr: "Remote URL cannot be empty.")
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            throw GitError(command: "clone", status: 1, stderr: "Destination already exists: \(destination.path)")
        }
        let parent = destination.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        var args = ["clone", "--progress"]
        if recurseSubmodules { args.append("--recurse-submodules") }
        if let sshKey { args += ["-c", "core.sshCommand=\(SSHKey.command(for: sshKey))"] }
        // `clone -c` signs in with the setting and writes it into the new repository.
        for setting in usernameConfig(username, for: trimmedURL) + pinConfig(account, for: trimmedURL) { args += ["-c", setting] }
        args += ["--", trimmedURL, destination.path]
        do {
            try await GitRunner(workingDirectory: parent).runCancellable(args, environment: environment, onErrorOutput: { chunk in
                if let update = CloneProgress.latest(in: chunk) { progress?(update) }
            })
        } catch is CancellationError {
            // Safe to remove: the destination did not exist when this clone started.
            try? FileManager.default.removeItem(at: destination)
            throw CancellationError()
        } catch let error as GitError {
            // Progress lines share stderr with the failure; keep only the failure.
            throw GitError(command: error.command, status: error.status, stderr: CloneProgress.removing(from: error.stderr))
        }
        return GitRepository(url: destination)
    }

    /// True when `s` is a valid 40-char (SHA-1) or 64-char (SHA-256) hexadecimal Git object ID.
    static func isHexOID<S: StringProtocol>(_ s: S) -> Bool {
        guard s.count == 40 || s.count == 64 else { return false }
        return s.utf8.allSatisfy {
            ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x61 && $0 <= 0x66) || ($0 >= 0x41 && $0 <= 0x46)
        }
    }

    /// Initializes a new Git repository at `destination`, optionally committing an initial `README.md`.
    static func create(at destination: URL, initialBranch: String = "main", createReadme: Bool = false) async throws -> GitRepository {
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let branch = initialBranch.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetBranch = branch.isEmpty ? "main" : branch
        let runner = GitRunner(workingDirectory: destination)
        try await runner.run(["init", "--initial-branch=\(targetBranch)"])
        if createReadme {
            let readmeURL = destination.appendingPathComponent("README.md")
            let content = "# \(destination.lastPathComponent)\n"
            try content.write(to: readmeURL, atomically: true, encoding: .utf8)
            try await runner.run(["add", "--", "README.md"])
            try await runner.run(["commit", "-m", "Initial commit"])
        }
        return GitRepository(url: destination)
    }

    func raw(_ args: [String], stdin: String? = nil, allowedExitCodes: Set<Int32> = [0]) async throws -> String {
        try await git.run(args, stdin: stdin, allowedExitCodes: allowedExitCodes)
    }

    @discardableResult
    func rawData(_ args: [String], stdin: Data? = nil, allowedExitCodes: Set<Int32> = [0]) async throws -> Data {
        try await git.runData(args, stdin: stdin, allowedExitCodes: allowedExitCodes)
    }

    func rawResult(_ args: [String], stdin: Data? = nil, timeout: TimeInterval? = 60,
                   maxOutputBytes: Int? = 32 * 1_048_576,
                   environment: [String: String] = ["GIT_NO_LAZY_FETCH": "1"]) async throws -> GitCommandResult {
        try await git.runResult(args, stdin: stdin, environment: environment,
                                timeout: timeout, maxOutputBytes: maxOutputBytes)
    }

    func rawCancellable(_ args: [String], environment: [String: String] = [:], timeout: TimeInterval? = nil,
                        onErrorOutput: (@Sendable (String) -> Void)? = nil) async throws -> String {
        try await git.runCancellable(args, environment: environment, timeout: timeout, onErrorOutput: onErrorOutput)
    }

    /// Lightweight metadata snapshot captured via POSIX `stat` (zero subprocesses) to detect whether refs/HEAD
    /// or the index changed while the app was inactive.
    struct MetadataFingerprint: Equatable, Sendable {
        struct FileStat: Equatable, Sendable {
            let exists: Bool
            let sec: Int
            let nsec: Int
            let size: Int64
            let inode: UInt64
        }

        let head: FileStat
        let headLog: FileStat
        let branchRef: FileStat
        let refsHeadsDir: FileStat
        let refsRemotesDir: FileStat
        let refsTagsDir: FileStat
        let packedRefs: FileStat
        let stashLog: FileStat
        let mergeHead: FileStat
        let rebaseMerge: FileStat
        let rebaseApply: FileStat
        let cherryPickHead: FileStat
        let revertHead: FileStat
        let index: FileStat

        let historyInputs: HistoryInputs?

        /// A bounded change detector for overlapping reads within ONE reload. Never a history cache.
        /// Unknown storage, symlinks and large loose-ref trees use the single ref query then log.
        struct HistoryInputs: Equatable, Sendable {
            let files: [String: FileStat]
            let packedSize: Int64
            // Non-nil only when the loose tree exceeded the sequential scan budget.
            var overflowRefs: Data? = nil

            static func capture(gitDir: URL, commonDir: URL, validatingFallback: Bool = false) -> Self? {
                let env = ProcessInfo.processInfo.environment
                guard ["GIT_DIR", "GIT_COMMON_DIR", "GIT_NAMESPACE", "GIT_SHALLOW_FILE", "GIT_GRAFT_FILE"]
                    .allSatisfy({ env[$0] == nil }) else { return nil }
                var files = [String: FileStat]()
                func record(_ path: String) -> Bool {
                    var st = stat()
                    guard lstat(path, &st) == 0 else { return errno == ENOENT }
                    let type = st.st_mode & S_IFMT
                    guard type == S_IFREG || type == S_IFDIR else { return false }
                    files[path] = FileStat(exists: true, sec: st.st_mtimespec.tv_sec, nsec: st.st_mtimespec.tv_nsec,
                                           size: st.st_size, inode: st.st_ino)
                    return true
                }
                let common = commonDir.path
                let head = gitDir.path + "/HEAD"
                let packed = common + "/packed-refs"
                guard record(head), files[head] != nil, record(gitDir.path + "/config.worktree"),
                      record(common + "/reftable") else { return nil }
                if validatingFallback {
                    guard record(gitDir.path + "/FETCH_HEAD") else { return nil }
                }
                if files[common + "/reftable"] != nil {
                    // The stack manifest is replaced on ref updates. Do not use this to skip log.
                    let manifest = common + "/reftable/tables.list"
                    guard validatingFallback, record(manifest), files[manifest] != nil else { return nil }
                }
                for name in ["packed-refs", "config", "shallow", "info/grafts"] {
                    guard record(common + "/" + name) else { return nil }
                }
                // Switching between two existing branches changes ownership without moving a ref.
                // Reftable stores a linked checkout's HEAD in its own stack.
                let limit = validatingFallback ? 4096 : 512
                let worktrees = common + "/worktrees"
                guard record(common + "/HEAD"), record(worktrees) else { return nil }
                if files[worktrees] != nil {
                    guard let ids = try? FileManager.default.contentsOfDirectory(atPath: worktrees),
                          ids.count <= limit else { return nil }
                    for id in ids {
                        let dir = worktrees + "/" + id
                        var st = stat()
                        guard lstat(dir, &st) == 0, st.st_mode & S_IFMT == S_IFDIR,
                              record(dir + "/HEAD"), record(dir + "/gitdir"),
                              record(dir + "/reftable") else { return nil }
                        if files[dir + "/reftable"] != nil {
                            guard validatingFallback, record(dir + "/reftable/tables.list"),
                                  files[dir + "/reftable/tables.list"] != nil else { return nil }
                        }
                        guard files.count <= limit else { return nil }
                    }
                }
                let markers = validatingFallback ? files : nil
                let root = commonDir.appendingPathComponent("refs")
                var failed = false
                guard record(root.path), files[root.path] != nil,
                      let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [],
                          errorHandler: { _, _ in failed = true; return false }) else { return nil }
                for case let url as URL in entries {
                    if files.count >= limit {
                        return markers.map { Self(files: $0, packedSize: $0[packed]?.size ?? 0, overflowRefs: Data()) }
                    }
                    guard record(url.path), files[url.path] != nil else { return nil }
                }
                guard !failed else { return nil }
                return Self(files: files, packedSize: files[packed]?.size ?? 0)
            }
        }

        func refsOrOperationDiffers(from other: MetadataFingerprint) -> Bool {
            historyInputs == nil || historyInputs != other.historyInputs
                || head != other.head
                || headLog != other.headLog
                || branchRef != other.branchRef
                || refsHeadsDir != other.refsHeadsDir
                || refsRemotesDir != other.refsRemotesDir
                || refsTagsDir != other.refsTagsDir
                || packedRefs != other.packedRefs
                || stashLog != other.stashLog
                || mergeHead != other.mergeHead
                || rebaseMerge != other.rebaseMerge
                || rebaseApply != other.rebaseApply
                || cherryPickHead != other.cherryPickHead
                || revertHead != other.revertHead
        }

        func indexDiffers(from other: MetadataFingerprint) -> Bool {
            index != other.index
        }

        private static func statFile(_ path: String) -> FileStat {
            var st = stat()
            if lstat(path, &st) == 0 {
                return FileStat(
                    exists: true,
                    sec: st.st_mtimespec.tv_sec,
                    nsec: st.st_mtimespec.tv_nsec,
                    size: st.st_size,
                    inode: st.st_ino
                )
            }
            return FileStat(exists: false, sec: 0, nsec: 0, size: 0, inode: 0)
        }

        static func capture(gitDir: URL, commonDir: URL, branch: String?) -> MetadataFingerprint {
            let headPath = gitDir.appendingPathComponent("HEAD").path
            let resolvedBranch: String? = branch ?? {
                guard let content = try? String(contentsOfFile: headPath, encoding: .utf8) else { return nil }
                let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
                guard trimmed.hasPrefix("ref: refs/heads/") else { return nil }
                return String(trimmed.dropFirst("ref: refs/heads/".count))
            }()
            let branchRefPath = resolvedBranch.map {
                commonDir.appendingPathComponent("refs/heads/\($0)").path
            } ?? ""
            return MetadataFingerprint(
                head: statFile(headPath),
                headLog: statFile(gitDir.appendingPathComponent("logs/HEAD").path),
                branchRef: branchRefPath.isEmpty ? FileStat(exists: false, sec: 0, nsec: 0, size: 0, inode: 0) : statFile(branchRefPath),
                refsHeadsDir: statFile(commonDir.appendingPathComponent("refs/heads").path),
                refsRemotesDir: statFile(commonDir.appendingPathComponent("refs/remotes").path),
                refsTagsDir: statFile(commonDir.appendingPathComponent("refs/tags").path),
                packedRefs: statFile(commonDir.appendingPathComponent("packed-refs").path),
                stashLog: statFile(commonDir.appendingPathComponent("logs/refs/stash").path),
                mergeHead: statFile(gitDir.appendingPathComponent("MERGE_HEAD").path),
                rebaseMerge: statFile(gitDir.appendingPathComponent("rebase-merge").path),
                rebaseApply: statFile(gitDir.appendingPathComponent("rebase-apply").path),
                cherryPickHead: statFile(gitDir.appendingPathComponent("CHERRY_PICK_HEAD").path),
                revertHead: statFile(gitDir.appendingPathComponent("REVERT_HEAD").path),
                index: statFile(gitDir.appendingPathComponent("index").path),
                historyInputs: HistoryInputs.capture(gitDir: gitDir, commonDir: commonDir)
            )
        }
    }

    /// Sequential reads can validate larger trees. On overflow compare Git's raw ref
    /// names, object IDs and symbolic targets, never just FETCH_HEAD or a directory mtime.
    func sequentialHistoryInputs(gitDir: URL, commonDir: URL) async throws -> MetadataFingerprint.HistoryInputs? {
        var inputs = MetadataFingerprint.HistoryInputs.capture(
            gitDir: gitDir, commonDir: commonDir, validatingFallback: true)
        if inputs?.overflowRefs != nil {
            inputs?.overflowRefs = try await git.runData(["for-each-ref", "--format=%(refname)%00%(objectname)%00%(symref)"])
        }
        return inputs
    }

    /// Minimal badge summary for background tabs (single fast `git status --untracked-files=no`).
    struct QuickBadgeStatus: Equatable, Sendable {
        let branch: String?
        let isDirty: Bool
        let ahead: Int
        let behind: Int
    }

    /// Resolves `.git` directly on disk without spawning `git` when `.git` is a directory or `gitdir:` file.
    static func fastGitDirectories(for repoURL: URL) -> (gitDir: URL, commonDir: URL)? {
        let dotGit = repoURL.appendingPathComponent(".git")
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGit.path, isDirectory: &isDir) else { return nil }
        let gitDir: URL
        if isDir.boolValue {
            gitDir = URL(fileURLWithPath: Self.canonicalPath(dotGit.path))
        } else if let text = try? String(contentsOf: dotGit, encoding: .utf8) {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.hasPrefix("gitdir:") else { return nil }
            let raw = trimmed.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.isEmpty else { return nil }
            let resolved = raw.hasPrefix("/") ? URL(fileURLWithPath: raw) : repoURL.appendingPathComponent(raw)
            gitDir = URL(fileURLWithPath: Self.canonicalPath(resolved.path))
        } else {
            return nil
        }

        let commondirFile = gitDir.appendingPathComponent("commondir")
        if let rawCommon = try? String(contentsOf: commondirFile, encoding: .utf8) {
            let trimmed = rawCommon.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                let resolved = trimmed.hasPrefix("/") ? URL(fileURLWithPath: trimmed) : gitDir.appendingPathComponent(trimmed)
                let commonDir = URL(fileURLWithPath: Self.canonicalPath(resolved.path))
                return (gitDir, commonDir)
            }
        }
        return (gitDir, gitDir)
    }

    /// Resolves the canonical `.git` directory and shared common directory (differs for linked worktrees).
    func gitDirectories() async throws -> (gitDir: URL, commonDir: URL) {
        if let fast = Self.fastGitDirectories(for: url) {
            return fast
        }
        let out = try await git.run(["rev-parse", "--git-dir", "--git-common-dir"])
        let lines = out.components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        func resolve(_ raw: String) -> URL {
            let candidate = raw.hasPrefix("/") ? URL(fileURLWithPath: raw) : url.appendingPathComponent(raw)
            return URL(fileURLWithPath: Self.canonicalPath(candidate.path))
        }
        let gitDir = lines.indices.contains(0) ? resolve(lines[0]) : URL(fileURLWithPath: Self.canonicalPath(url.appendingPathComponent(".git").path))
        let commonDir = lines.indices.contains(1) ? resolve(lines[1]) : gitDir
        return (gitDir, commonDir)
    }

    // MARK: - History

    private static let fieldSep = "\u{1f}"
    private static let recordSep = "\u{1e}"

    /// Commits in topological order. `all` includes every ref (local, remote, tags).
    func log(limit: Int = 2000, all: Bool = true, includeRemotes: Bool = true, ref: String? = nil, path: String? = nil, follow: Bool = false) async throws -> [Commit] {
        var args = ["log", "--topo-order", "-n", String(limit),
                    "--format=%H\u{1f}%P\u{1f}%an\u{1f}%ae\u{1f}%at\u{1f}%s\u{1f}%b\u{1e}"]
        if ref == nil && all {
            args += includeRemotes ? ["--branches", "--tags", "--remotes"] : ["--branches", "--tags"]
        }
        if follow { args.append("--follow") }
        args.append("--end-of-options")
        if let ref {
            args.append(ref)
        } else if all {
            if (try? await headSHA()) != nil {
                args.append("HEAD")
            }
        }
        args.append("--")
        if let path { args.append(path) }
        let out = try await git.run(args, allowedExitCodes: [0, 128])
        return Self.parseLog(out)
    }

    static func parseLog(_ out: String) -> [Commit] {
        out.components(separatedBy: recordSep).compactMap { rec in
            let r = rec.trimmingCharacters(in: .newlines)
            guard !r.isEmpty else { return nil }
            let f = r.components(separatedBy: fieldSep)
            guard f.count >= 7 else { return nil }
            return Commit(id: f[0],
                          parents: f[1].split(separator: " ").map(String.init),
                          authorName: f[2], authorEmail: f[3],
                          date: Date(timeIntervalSince1970: TimeInterval(f[4]) ?? 0),
                          subject: f[5],
                          body: f[6].trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    func commit(_ sha: String) async throws -> Commit? {
        try Task.checkCancellation()
        if let commit = local.commit(sha) { return commit }
        return try await log(limit: 1, all: false, ref: sha).first
    }

    /// Files changed by a commit (relative to its first parent; root commits vs empty tree).
    /// Cancelling the calling task stops git, so skimming past commits leaves nothing running.
    func commitFiles(_ sha: String) async throws -> [CommitFile] {
        let out = try await git.runCancellable(["show", "--format=", "--raw", "--numstat", "-z", "-M", "--first-parent", "--end-of-options", sha, "--"])
        return Self.parseRawNumstatZ(out)
    }

    /// Output of `--raw --numstat -z`: lossless NUL-delimited parsing of statuses, renames, and line counts.
    static func parseRawNumstatZ(_ out: String) -> [CommitFile] {
        var tokens = out.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)[...]
        if tokens.last == "" { _ = tokens.popLast() }
        var rawItems: [(path: String, oldPath: String?, status: FileStatusCode)] = []
        var stats: [String: (Int, Int)] = [:]

        while let tok = tokens.popFirst() {
            if tok.isEmpty { continue }
            if tok.hasPrefix(":") {
                // `:100644 100644 1a2b3c 4d5e6f R087` followed by 1 path (or oldPath + newPath for R/C).
                guard let space = tok.lastIndex(of: " ") else { continue }
                let statusToken = tok[tok.index(after: space)...]
                guard let code = statusToken.first else { continue }
                let status = FileStatusCode(rawValue: code) ?? .modified
                if code == "R" || code == "C" {
                    guard let oldP = tokens.popFirst(), let newP = tokens.popFirst() else { break }
                    rawItems.append((path: newP, oldPath: oldP, status: status))
                } else {
                    guard let p = tokens.popFirst() else { break }
                    rawItems.append((path: p, oldPath: nil, status: status))
                }
            } else {
                let parts = tok.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
                guard parts.count == 3 else { continue }
                let add = Int(parts[0]) ?? 0
                let del = Int(parts[1]) ?? 0
                let path: String
                if parts[2].isEmpty {
                    guard let _ = tokens.popFirst(), let newP = tokens.popFirst() else { break }
                    path = newP
                } else {
                    path = parts[2]
                }
                stats[path] = (add, del)
            }
        }
        return rawItems.map { item in
            let s = stats[item.path] ?? (0, 0)
            return CommitFile(path: item.path, oldPath: item.oldPath, status: item.status, additions: s.0, deletions: s.1)
        }
    }

    /// Output of `--raw --numstat`: one run of git yields both the statuses and the line counts.
    static func parseRawNumstat(_ out: String) -> [CommitFile] {
        if out.contains("\0") { return parseRawNumstatZ(out) }
        var nameStatus: [Substring] = [], numstat: [Substring] = []
        for line in out.split(separator: "\n") {
            guard line.hasPrefix(":") else { numstat.append(line); continue }
            // `:100644 100644 1a2b3c 4d5e6f R087\told\tnew` → `R087\told\tnew`
            guard let tab = line.firstIndex(of: "\t"), let space = line[..<tab].lastIndex(of: " ") else { continue }
            nameStatus.append(line[line.index(after: space)...])
        }
        return parseChangedFiles(nameStatus: nameStatus.joined(separator: "\n"), numstat: numstat.joined(separator: "\n"))
    }

    /// Files changed between two refs (or between `base` and the working tree when `target` is empty).
    func compareFiles(from base: String, to target: String, mode: CompareMode = .twoDot) async throws -> [CommitFile] {
        let rangeArgs: [String]
        if target.isEmpty {
            rangeArgs = [base]
        } else {
            rangeArgs = [mode == .threeDot ? "\(base)...\(target)" : "\(base)..\(target)"]
        }
        async let ns = git.run(["diff", "--name-status", "-z", "-M", "--end-of-options"] + rangeArgs + ["--"])
        async let num = git.run(["diff", "--numstat", "-z", "-M", "--end-of-options"] + rangeArgs + ["--"])
        let (nameStatus, numstat) = try await (ns, num)
        return Self.parseChangedFilesZ(nameStatus: nameStatus, numstat: numstat)
    }

    /// Common ancestor commit SHA of `a` and `b`, or `nil` when they share no history.
    func mergeBase(_ a: String, _ b: String) async throws -> String? {
        let out = try await git.run(["merge-base", "--end-of-options", a, b], allowedExitCodes: [0, 1, 128])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.isHexOID(out) ? out : nil
    }

    /// Commits reachable from `target` but not `base`.
    func commitsBetween(from base: String, to target: String, limit: Int = 500) async throws -> [Commit] {
        guard !target.isEmpty else { return [] }
        return try await log(limit: limit, all: false, ref: "\(base)..\(target)")
    }

    /// Parses `git diff --numstat -z` output into `path -> (additions, deletions)`.
    static func parseNumstatZ(_ numstat: String) -> [String: (Int, Int)] {
        var stats: [String: (Int, Int)] = [:]
        var tokens = numstat.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)[...]
        if tokens.last == "" { _ = tokens.popLast() }
        while let tok = tokens.popFirst() {
            if tok.isEmpty { continue }
            let parts = tok.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
            guard parts.count == 3 else { continue }
            let add = Int(parts[0]) ?? 0
            let del = Int(parts[1]) ?? 0
            let path: String
            if parts[2].isEmpty {
                guard let _ = tokens.popFirst(), let newP = tokens.popFirst() else { break }
                path = newP
            } else {
                path = parts[2]
            }
            stats[path] = (add, del)
        }
        return stats
    }

    static func parseChangedFilesZ(nameStatus: String, numstat: String) -> [CommitFile] {
        let stats = parseNumstatZ(numstat)
        var tokens = nameStatus.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)[...]
        if tokens.last == "" { _ = tokens.popLast() }
        var out: [CommitFile] = []
        while let statusTok = tokens.popFirst() {
            guard let code = statusTok.first else { continue }
            let status = FileStatusCode(rawValue: code) ?? .modified
            if code == "R" || code == "C" {
                guard let oldP = tokens.popFirst(), let newP = tokens.popFirst() else { break }
                let s = stats[newP] ?? (0, 0)
                out.append(CommitFile(path: newP, oldPath: oldP, status: status, additions: s.0, deletions: s.1))
            } else {
                guard let p = tokens.popFirst() else { break }
                let s = stats[p] ?? (0, 0)
                out.append(CommitFile(path: p, oldPath: nil, status: status, additions: s.0, deletions: s.1))
            }
        }
        return out
    }

    static func parseChangedFiles(nameStatus: String, numstat: String) -> [CommitFile] {
        if nameStatus.contains("\0") || numstat.contains("\0") {
            return parseChangedFilesZ(nameStatus: nameStatus, numstat: numstat)
        }
        var stats: [String: (Int, Int)] = [:]
        for line in numstat.split(separator: "\n") {
            let p = line.split(separator: "\t", maxSplits: 2).map(String.init)
            guard p.count == 3 else { continue }
            let path = p[2].contains(" => ") ? Self.resolveRenamePath(p[2]) : p[2]
            stats[path] = (Int(p[0]) ?? 0, Int(p[1]) ?? 0)
        }
        return nameStatus.split(separator: "\n").compactMap { line in
            let p = line.split(separator: "\t").map(String.init)
            guard p.count >= 2, let c = p[0].first else { return nil }
            let status = FileStatusCode(rawValue: c) ?? .modified
            let path = p.count >= 3 ? p[2] : p[1]
            let s = stats[path] ?? (0, 0)
            return CommitFile(path: path, oldPath: p.count >= 3 ? p[1] : nil, status: status, additions: s.0, deletions: s.1)
        }
    }

    /// `dir/{a => b}/file` → `dir/b/file` (crash-safe even on literal `{`/`}` or root moves `{src => }/file`).
    static func resolveRenamePath(_ s: String) -> String {
        guard let arrow = s.range(of: " => ") else { return s }
        if let open = s[..<arrow.lowerBound].lastIndex(of: "{"),
           let close = s[arrow.upperBound...].firstIndex(of: "}"),
           open < close {
            let newPart = String(s[arrow.upperBound..<close])
            var joined = String(s[..<open]) + newPart + String(s[s.index(after: close)...])
            while joined.contains("//") {
                joined = joined.replacingOccurrences(of: "//", with: "/")
            }
            if !s.hasPrefix("/") && joined.hasPrefix("/") {
                joined.removeFirst()
            }
            if !s.hasSuffix("/") && joined.hasSuffix("/") && joined.count > 1 {
                joined.removeLast()
            }
            return joined
        }
        return String(s[arrow.upperBound...])
    }

    // MARK: - Refs

    /// Splits a short remote-branch name (`origin/feature/x` or `upstream/team/main`) against configured remotes,
    /// preferring the longest matching remote prefix so remote names containing `/` work reliably.
    static func splitRemoteBranch(_ remoteBranch: String, knownRemotes: [String] = []) -> (remote: String, branch: String)? {
        for remote in knownRemotes.sorted(by: { $0.count > $1.count }) where !remote.isEmpty {
            let prefix = remote + "/"
            if remoteBranch.hasPrefix(prefix) {
                let branch = String(remoteBranch.dropFirst(prefix.count))
                if !branch.isEmpty {
                    return (remote, branch)
                }
            }
        }
        let parts = remoteBranch.split(separator: "/", maxSplits: 1).map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return (parts[0], parts[1])
    }

    func refs() async throws -> [GitRef] {
        async let remoteNames = (try? remotes()) ?? []
        async let out = readRefData(["refs/heads", "refs/remotes", "refs/tags"])
        let (data, knownRemotes) = try await (out, remoteNames)
        return Self.parseRefs(data, knownRemotes: knownRemotes)
    }

    /// Partition only large packed snapshots. Git still sees all namespaces for :short,
    /// tracking, tag peeling and worktree ownership, including when given a path prefix.
    func partitionedRefs(splitRemotes: Bool = false) async throws -> [GitRef] {
        async let remoteNames = (try? remotes()) ?? []
        async let local = readRefs(["refs/heads", "refs/tags"])
        let knownRemotes = await remoteNames
        async let remote = splitRemotes
            ? groupedRemoteRefs(knownRemotes: knownRemotes)
            : readRefs(["refs/remotes"], knownRemotes: knownRemotes)
        let (both, branches) = try await (local, remote)
        let tags = both.firstIndex { $0.kind == .tag } ?? both.endIndex
        return Array(both[..<tags]) + branches + both[tags...]
    }

    private typealias RemotePrefix = (prefix: ArraySlice<UInt8>, count: Int)

    private static func remotePrefixes(_ names: ArraySlice<ArraySlice<UInt8>>, offset: Int) -> [RemotePrefix]? {
        var groups = [RemotePrefix]()
        for name in names {
            let rest = name.dropFirst(offset)
            guard !rest.isEmpty else { return nil }
            let prefix = name[..<(rest.firstIndex(of: 47) ?? name.endIndex)]
            if groups.last?.prefix == prefix {
                groups[groups.count - 1].count += 1
            } else {
                guard groups.count < 256 else { return nil }
                groups.append((prefix, 1))
            }
        }
        return groups
    }

    /// Group consecutive prefixes without changing Git's byte ordering. If one remote
    /// dominates, try one more directory level within that run only. Never mix a parent
    /// prefix with its children or turn a flat namespace into thousands of arguments.
    static func remoteGroups(_ names: [ArraySlice<UInt8>]) -> [[String]]? {
        guard let first = names.first, let last = names.last,
              first.starts(with: "refs/remotes/".utf8), last.starts(with: "refs/remotes/".utf8) else { return nil }
        let common = zip(first, last).prefix { $0 == $1 }.count
        guard let slash = first.prefix(common).lastIndex(of: 47),
              var groups = remotePrefixes(names[...], offset: slash - first.startIndex + 1) else { return nil }
        if let i = groups.firstIndex(where: { $0.count * 2 > names.count }) {
            let start = groups[..<i].reduce(0) { $0 + $1.count }
            let run = names[start..<(start + groups[i].count)]
            let offset = groups[i].prefix.count + 1
            guard let children = remotePrefixes(run, offset: offset),
                  children.contains(where: { $0.count > 1 }),
                  groups.count - 1 + children.count <= 256 else { return nil }
            groups.replaceSubrange(i...i, with: children)
        }
        let bytes = groups.reduce(0) { $0 + $1.prefix.count + 1 + MemoryLayout<UnsafeRawPointer>.size }
        guard groups.count >= 3, bytes <= 16_384 else { return nil }
        var parts: [[String]] = [[]]
        var total = 0, size = 0
        for (i, group) in groups.enumerated() {
            let target = names.count * parts.count / 3
            if parts.count < 3, size > 0,
               (abs(total - target) <= abs(total + group.count - target) || groups.count - i == 3 - parts.count) {
                parts.append([])
                size = 0
            }
            size += group.count
            total += group.count
            guard size * 2 <= names.count, let path = String(bytes: group.prefix, encoding: .utf8) else { return nil }
            parts[parts.count - 1].append(path)
        }
        return parts.count == 3 ? parts : nil
    }

    private func groupedRemoteRefs(knownRemotes: [String] = []) async throws -> [GitRef] {
        #if GRAPH_PERF
        let start = ContinuousClock.now
        #endif
        let discovery = try await git.runData(["for-each-ref", "--format=%(refname)", "refs/remotes"])
        #if GRAPH_PERF
        let received = ContinuousClock.now
        #endif
        let names = Array(discovery).split(separator: 10)
        let plan = names.count >= 12_000 ? Self.remoteGroups(names) : nil
        #if GRAPH_PERF
        print("REMOTE discovery=\(received - start) grouping=\(ContinuousClock.now - received) groups=\(plan?.map(\.count) ?? [])")
        #endif
        guard let groups = plan else {
            return try await readRefs(["refs/remotes"], knownRemotes: knownRemotes)
        }
        async let a = readRefData(groups[0])
        async let b = readRefData(groups[1])
        async let c = readRefData(groups[2])
        let chunks = try await [a, b, c]
        // Check even symbolic HEAD records before parseRefs filters them out. A mismatch
        // takes the store's sequential retry, including a fresh log and a single ref read.
        guard Self.matchesRemoteNames(chunks, names: names) else { throw RemoteNamesChanged() }
        return chunks.flatMap { Self.parseRefs($0, knownRemotes: knownRemotes) }
    }

    private struct RemoteNamesChanged: Error {}

    static func matchesRemoteNames(_ chunks: [Data], names: [ArraySlice<UInt8>]) -> Bool {
        var index = 0
        for chunk in chunks {
            let valid = chunk.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                var start = 0
                for end in bytes.indices where bytes[end] == 0 {
                    guard index < names.count, let separator = bytes[start..<end].firstIndex(of: 31),
                          bytes[start..<separator].elementsEqual(names[index]) else { return false }
                    index += 1
                    start = end + 1
                    if start < bytes.count, bytes[start] == 10 { start += 1 }
                }
                return start == bytes.count
            }
            if !valid { return false }
        }
        return index == names.count
    }

    private func readRefData(_ namespaces: [String]) async throws -> Data {
        try await git.runData(["for-each-ref",
            "--format=%(refname)\u{1f}%(refname:short)\u{1f}%(objectname)\u{1f}%(*objectname)\u{1f}%(HEAD)\u{1f}%(upstream:short)\u{1f}%(upstream:track,nobracket)\u{1f}%(symref)\u{1f}%(worktreepath)%00",
        ] + namespaces)
    }

    private func readRefs(_ namespaces: [String], knownRemotes: [String] = []) async throws -> [GitRef] {
        #if GRAPH_PERF
        let start = ContinuousClock.now
        #endif
        let out = try await readRefData(namespaces)
        #if GRAPH_PERF
        let received = ContinuousClock.now
        let refs = Self.parseRefs(out, knownRemotes: knownRemotes)
        print("REFCOST count=\(refs.count) git=\(received - start) parse=\(ContinuousClock.now - received)")
        return refs
        #else
        return Self.parseRefs(out, knownRemotes: knownRemotes)
        #endif
    }

    /// Keep Git's disambiguated short names and peeled targets. A NUL terminates each record
    /// because a linked worktree path may itself contain newlines or the field separator.
    static func parseRefs(_ data: Data, knownRemotes: [String] = []) -> [GitRef] {
        data.withUnsafeBytes { buffer in
            let bytes = buffer.bindMemory(to: UInt8.self)
            var result: [GitRef] = []
            var start = 0
            for end in bytes.indices where bytes[end] == 0 {
                let record = bytes[start..<end]
                start = end + 1
                if start < bytes.count, bytes[start] == 10 { start += 1 }
                let f = record.split(separator: 0x1f, maxSplits: 8, omittingEmptySubsequences: false)
                guard f.count == 9 else { continue }
                func field(_ i: Int) -> String { String(decoding: f[i], as: UTF8.self) }
                let full = field(0)
                let kind: RefKind = full.hasPrefix("refs/heads/") ? .localBranch
                    : full.hasPrefix("refs/remotes/") ? .remoteBranch : .tag
                if kind == .remoteBranch, !f[7].isEmpty, full.hasSuffix("/HEAD") { continue }
                var ahead = 0, behind = 0
                if !f[6].isEmpty {
                    for part in field(6).components(separatedBy: ", ") {
                        let kv = part.split(separator: " ")
                        guard kv.count == 2 else { continue }
                        if kv[0] == "ahead" { ahead = Int(kv[1]) ?? 0 }
                        if kv[0] == "behind" { behind = Int(kv[1]) ?? 0 }
                    }
                }
                let shortName = field(1)
                let resolvedRemote = kind == .remoteBranch && !knownRemotes.isEmpty
                    ? Self.splitRemoteBranch(shortName, knownRemotes: knownRemotes)?.remote
                    : nil
                result.append(GitRef(fullName: full, name: shortName, kind: kind,
                                     target: field(f[3].isEmpty ? 2 : 3), isCurrent: f[4].first == 42,
                                     upstream: f[5].isEmpty ? nil : field(5), ahead: ahead, behind: behind,
                                     worktreePath: f[8].isEmpty ? nil : field(8),
                                     explicitRemoteName: resolvedRemote))
            }
            return result
        }
    }

    func headSHA() async throws -> String? {
        try Task.checkCancellation()
        if let sha = local.headSHA() { return sha }
        let s = try await git.run(["rev-parse", "--verify", "-q", "HEAD"], allowedExitCodes: [0, 1, 128])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return Self.isHexOID(s) ? s : nil
    }

    func currentBranch() async throws -> String? {
        let s = try await git.run(["symbolic-ref", "--short", "-q", "HEAD"], allowedExitCodes: [0, 1, 128])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    func remotes() async throws -> [String] {
        try await git.run(["remote"]).split(separator: "\n").map(String.init)
    }

    func remoteInfos() async throws -> [GitRemote] {
        let out = try await git.run(["remote", "-v"])
        return Self.parseRemotes(out)
    }

    /// Parses `git remote -v` output into sorted `GitRemote` records (one entry per remote name).
    static func parseRemotes(_ out: String) -> [GitRemote] {
        var fetchByName: [String: String] = [:]
        var pushByName: [String: String] = [:]
        var names: Set<String> = []
        for rawLine in out.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard let tab = line.firstIndex(of: "\t") else { continue }
            let name = String(line[..<tab]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            let rest = String(line[line.index(after: tab)...])
            names.insert(name)
            if rest.hasSuffix(" (fetch)") {
                if fetchByName[name] == nil {
                    fetchByName[name] = String(rest.dropLast(" (fetch)".count)).trimmingCharacters(in: .whitespaces)
                }
            } else if rest.hasSuffix(" (push)") {
                if pushByName[name] == nil {
                    pushByName[name] = String(rest.dropLast(" (push)".count)).trimmingCharacters(in: .whitespaces)
                }
            }
        }
        return names.sorted().map { name in
            let fetch = fetchByName[name] ?? pushByName[name] ?? ""
            let push = pushByName[name] ?? fetch
            return GitRemote(name: name, fetchURL: fetch, pushURL: push)
        }
    }

    func addRemote(name: String, url: String) async throws {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty,
              !trimmedName.hasPrefix("-"),
              trimmedName.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw GitError(command: "remote add", status: 1, stderr: "Remote name cannot be empty, start with '-', or contain spaces.")
        }
        guard !trimmedURL.isEmpty else {
            throw GitError(command: "remote add", status: 1, stderr: "Remote URL cannot be empty.")
        }
        try await git.run(["remote", "add", "--", trimmedName, trimmedURL])
    }

    /// Updates a remote's fetch URL and optionally sets a distinct push URL (passing `nil` or matching `fetchURL` clears any separate pushurl).
    func setRemoteURL(name: String, fetchURL: String, pushURL: String? = nil) async throws {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedFetch = fetchURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw GitError(command: "remote set-url", status: 1, stderr: "Remote name cannot be empty.")
        }
        guard !trimmedFetch.isEmpty else {
            throw GitError(command: "remote set-url", status: 1, stderr: "Remote URL cannot be empty.")
        }
        try await git.run(["remote", "set-url", "--", trimmedName, trimmedFetch])
        let trimmedPush = pushURL?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedPush.isEmpty && trimmedPush != trimmedFetch {
            try await git.run(["remote", "set-url", "--push", "--", trimmedName, trimmedPush])
        } else {
            // Exit code 5 means the key did not exist, which is expected when no distinct pushurl was configured.
            try await git.run(["config", "--unset-all", "remote.\(trimmedName).pushurl"], allowedExitCodes: [0, 5])
        }
    }

    func renameRemote(_ old: String, to new: String) async throws {
        let trimmedOld = old.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedNew = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedNew.isEmpty,
              !trimmedNew.hasPrefix("-"),
              trimmedNew.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            throw GitError(command: "remote rename", status: 1, stderr: "Remote name cannot be empty, start with '-', or contain spaces.")
        }
        guard trimmedOld != trimmedNew else { return }
        try await git.run(["remote", "rename", "--", trimmedOld, trimmedNew])
    }

    func removeRemote(_ name: String) async throws {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else {
            throw GitError(command: "remote remove", status: 1, stderr: "Remote name cannot be empty.")
        }
        try await git.run(["remote", "remove", "--", trimmedName])
    }

    func stashes() async throws -> [Stash] {
        let out = try await git.run(["stash", "list", "--format=%gd\u{1f}%H\u{1f}%at\u{1f}%s"])
        return out.split(separator: "\n").compactMap { line in
            let f = line.components(separatedBy: Self.fieldSep)
            guard f.count >= 4 else { return nil }
            return Stash(ref: f[0], sha: f[1], message: f[3], date: Date(timeIntervalSince1970: TimeInterval(f[2]) ?? 0))
        }
    }

    // MARK: - Status

    /// Fast single-subprocess probe for background tab strip badges (branch, dirty flag, ahead/behind).
    func quickBadgeStatus() async throws -> QuickBadgeStatus {
        let out = try await git.run(["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=no"])
        let st = Self.parseStatus(out)
        return QuickBadgeStatus(
            branch: st.branch,
            isDirty: !st.isClean,
            ahead: st.ahead,
            behind: st.behind
        )
    }

    func status(knownGitDir: URL? = nil) async throws -> WorkingTreeStatus {
        #if GRAPH_PERF
        let start = ContinuousClock.now
        #endif
        let out = try await git.run(["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"])
        #if GRAPH_PERF
        let received = ContinuousClock.now
        #endif
        var st = Self.parseStatus(out)
        st.operation = try await currentOperation(knownGitDir: knownGitDir)
        st.mergeInProgress = st.operation == .merge
        st.rebaseInProgress = st.operation == .rebase

        // Only spawn `git diff --numstat` when there are tracked files on that side, and run both concurrently.
        let needsUnstagedNumstat = st.unstaged.contains { $0.status != .untracked }
        let needsStagedNumstat = !st.staged.isEmpty
        if needsUnstagedNumstat || needsStagedNumstat {
            #if GRAPH_PERF
            let numStart = ContinuousClock.now
            #endif
            async let unstagedNum: String? = needsUnstagedNumstat ? try await git.run(["diff", "--numstat", "-z"]) : nil
            async let stagedNum: String? = needsStagedNumstat ? try await git.run(["diff", "--cached", "--numstat", "-z"]) : nil
            let (uOut, sOut) = try await (unstagedNum, stagedNum)
            #if GRAPH_PERF
            if st.unstaged.count == 5000 {
                print("STATUSCOST git=\(received - start) numstat=\(ContinuousClock.now - numStart)")
            }
            #endif
            func apply(_ num: String, to list: inout [FileChange]) {
                let map = Self.parseNumstatZ(num)
                for i in list.indices { if let s = map[list[i].path] { list[i].additions = s.0; list[i].deletions = s.1 } }
            }
            if let uOut { apply(uOut, to: &st.unstaged) }
            if let sOut { apply(sOut, to: &st.staged) }
        }
        return st
    }

    static func parseStatus(_ out: String) -> WorkingTreeStatus {
        var st = WorkingTreeStatus()
        var entries = out.components(separatedBy: "\0")[...]
        while let entry = entries.popFirst() {
            guard !entry.isEmpty else { continue }
            if entry.hasPrefix("# branch.head ") {
                let b = String(entry.dropFirst("# branch.head ".count)); st.branch = b == "(detached)" ? nil : b
            } else if entry.hasPrefix("# branch.upstream ") {
                st.upstream = String(entry.dropFirst("# branch.upstream ".count))
            } else if entry.hasPrefix("# branch.ab ") {
                let p = entry.dropFirst("# branch.ab ".count).split(separator: " ")
                if p.count == 2 { st.ahead = Int(p[0].dropFirst()) ?? 0; st.behind = Int(p[1].dropFirst()) ?? 0 }
            } else if entry.hasPrefix("1 ") || entry.hasPrefix("2 ") {
                let isRename = entry.hasPrefix("2 ")
                let parts = entry.split(separator: " ", maxSplits: isRename ? 9 : 8, omittingEmptySubsequences: false).map(String.init)
                guard parts.count >= (isRename ? 10 : 9) else { continue }
                let xy = Array(parts[1])
                let subState = SubmoduleChangeState(porcelainField: parts[2])
                let path = parts.last!
                var oldPath: String? = nil
                if isRename { oldPath = entries.popFirst() }
                if xy[0] != "." {
                    st.staged.append(FileChange(path: path, oldPath: oldPath, status: FileStatusCode(rawValue: xy[0]) ?? .modified, staged: true, submoduleState: subState))
                }
                if xy[1] != "." {
                    st.unstaged.append(FileChange(path: path, oldPath: oldPath, status: FileStatusCode(rawValue: xy[1]) ?? .modified, staged: false, submoduleState: subState))
                }
            } else if entry.hasPrefix("u ") {
                let parts = entry.split(separator: " ", maxSplits: 10, omittingEmptySubsequences: false).map(String.init)
                let subState = parts.count > 2 ? SubmoduleChangeState(porcelainField: parts[2]) : nil
                if let path = parts.last {
                    st.conflicted.append(FileChange(path: path, oldPath: nil, status: .unmerged, staged: false, submoduleState: subState))
                }
            } else if entry.hasPrefix("? ") {
                st.unstaged.append(FileChange(path: String(entry.dropFirst(2)), oldPath: nil, status: .untracked, staged: false))
            }
        }
        return st
    }

    // MARK: - Diff

    /// Unified diff text for a source. `context` lines of context (use a large value to get the full file).
    func diff(_ source: DiffSource, context: Int = 3, ignoreWhitespace: Bool = false) async throws -> String {
        var args = ["diff", "--no-ext-diff", "--no-color", "-M", "-U\(context)"]
        if ignoreWhitespace { args.append("-w") }
        switch source {
        case .workingTree(let path):
            // Untracked files: diff against /dev/null.
            let tracked = try await git.run(["ls-files", "--error-unmatch", "--", path], allowedExitCodes: [0, 1])
            if tracked.isEmpty {
                return try await git.run(["diff", "--no-color", "--no-index", "-U\(context)", "--", "/dev/null", path], allowedExitCodes: [0, 1])
            }
            args += ["--", path]
        case .staged(let path):
            args += ["--cached", "--", path]
        case .commit(let sha, let path):
            let parents = try await commit(sha)?.parents ?? []
            if let p = parents.first { args += [p, sha, "--", path] }
            else { args = ["show", "--format=", "--no-color", "-U\(context)", sha, "--", path] }
        case .compare(let a, let b, let path, let oldPath):
            if let oldPath, oldPath != path {
                args += ["\(a):\(oldPath)", "\(b):\(path)"]
            } else {
                args += [a, b, "--", path]
            }
        case .snapshots(let a, let b):
            return try await snapshotDiffText(a: a, b: b, context: context, ignoreWhitespace: ignoreWhitespace)
        }
        return try await git.run(args)
    }

    /// Decodes file contents at a revision (`nil` = working tree, `":"` = index, `":1:"`..`":3:"` = merge stages)
    /// while preserving non-UTF-8 encodings (Latin-1 fallback) and capping oversized binary reads.
    func decodedFileContents(path: String, revision: String?, maxBytes: Int64 = 32 * 1024 * 1024) async throws -> (text: String, encoding: String.Encoding, isBinary: Bool) {
        let blob = try await fileBlob(path: path, revision: revision, maxBytes: maxBytes)
        if blob.isTooLargeForPreview {
            return ("", .utf8, true)
        }
        guard blob.exists, let data = blob.data else {
            return ("", .utf8, false)
        }
        if data.prefix(8192).contains(0) {
            return (String(data: data, encoding: .isoLatin1) ?? "", .isoLatin1, true)
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return (utf8, .utf8, false)
        }
        return (String(data: data, encoding: .isoLatin1) ?? "", .isoLatin1, false)
    }

    /// File contents at a revision (`nil` = working tree, ":" = index, ":1:"/":2:"/":3:" = merge stages).
    func fileContents(path: String, revision: String?) async throws -> String {
        try await decodedFileContents(path: path, revision: revision).text
    }

    /// Raw file bytes + metadata at a revision (`nil` = working tree, `":"` = index, `<sha>` = commit).
    /// Blobs larger than `maxBytes` skip loading bytes into RAM and return metadata with `isTooLargeForPreview = true`.
    func fileBlob(path: String, revision: String?, maxBytes: Int64 = BinaryDiffPayload.defaultMaxPreviewBytes) async throws -> BinarySideData {
        guard let revision else {
            let fileURL = url.appendingPathComponent(path)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: fileURL.path, isDirectory: &isDir), !isDir.boolValue else {
                return .missing
            }
            let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path)
            let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            if size > maxBytes {
                return BinarySideData(exists: true, byteSize: size, sha256: nil, isTooLargeForPreview: true, data: nil)
            }
            let data = try Data(contentsOf: fileURL)
            return BinarySideData(
                exists: true,
                byteSize: Int64(data.count),
                sha256: BinarySideData.sha256Hex(of: data),
                isTooLargeForPreview: false,
                data: data
            )
        }

        try Task.checkCancellation()
        let blob: LocalGitReader.Blob
        if let result = local.blob(path: path, revision: revision, maxBytes: maxBytes) {
            blob = result
        } else {
            let spec = revision.hasPrefix(":") ? "\(revision)\(path)" : "\(revision):\(path)"
            let meta = try await git.run(
                ["cat-file", "--batch-check=%(objecttype) %(objectsize)"],
                stdin: spec + "\n",
                allowedExitCodes: [0, 1, 128]
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = meta.split(separator: " ")
            guard parts.count == 2, parts[0] == "blob", let size = Int64(parts[1]) else { return .missing }
            blob = size > maxBytes ? .tooLarge(size) : .bytes(try await git.runData(["show", spec], allowedExitCodes: [0, 128]))
        }
        try Task.checkCancellation()
        switch blob {
        case .tooLarge(let size):
            return BinarySideData(exists: true, byteSize: size, sha256: nil, isTooLargeForPreview: true, data: nil)
        case .bytes(let data):
            return BinarySideData(exists: true, byteSize: Int64(data.count), sha256: BinarySideData.sha256Hex(of: data),
                                  isTooLargeForPreview: false, data: data)
        }
    }

    /// Commits that touched a path (follows renames).
    func fileHistory(path: String, limit: Int = 300) async throws -> [Commit] {
        try await log(limit: limit, all: false, ref: "HEAD", path: path, follow: true)
    }

    // MARK: - Working copy

    private static let pathsFromStdin = ["--pathspec-from-file=-", "--pathspec-file-nul"]

    /// Paths come from status, so treat them literally and pass them on stdin for large selections.
    func stage(_ paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        try await git.run(["--literal-pathspecs", "add"] + Self.pathsFromStdin,
                          stdin: paths.joined(separator: "\0") + "\0")
    }

    func stageAll() async throws { try await git.run(["add", "-A"]) }

    func unstage(_ paths: [String]) async throws {
        guard !paths.isEmpty else { return }
        // With no explicit revision, reset uses the empty tree on an unborn branch.
        try await git.run(["--literal-pathspecs", "reset", "-q"] + Self.pathsFromStdin,
                          stdin: paths.joined(separator: "\0") + "\0")
    }

    func unstageAll() async throws { try await git.run(["reset", "-q"], allowedExitCodes: [0, 128]) }

    func discard(_ changes: [FileChange]) async throws {
        let submodules = Array(Set(changes.filter(\.isSubmodule).map(\.path))).sorted()
        let untracked = changes.filter { !$0.isSubmodule && $0.status == .untracked }.map(\.path)
        let stagedAddedOrCopied = changes.filter { !$0.isSubmodule && $0.staged && ($0.status == .added || $0.status == .copied) }
        let stagedRenamed = changes.filter { !$0.isSubmodule && $0.staged && $0.status == .renamed }
        let stagedTrackedInHead = changes.filter {
            !$0.isSubmodule && $0.staged && $0.status != .untracked && $0.status != .added && $0.status != .copied && $0.status != .renamed
        }
        let unstagedTracked = Array(Set(changes.filter { !$0.isSubmodule && !$0.staged && $0.status != .untracked }.map(\.path))).sorted()

        let hasStaged = !stagedAddedOrCopied.isEmpty || !stagedRenamed.isEmpty || !stagedTrackedInHead.isEmpty
        let hasHead = hasStaged ? (try await headSHA() != nil) : false

        var pathsToTrash = Set(untracked)
        var handledPaths = Set<String>()

        let stagedNewPaths = Array(Set(stagedAddedOrCopied.map(\.path) + stagedRenamed.map(\.path))).sorted()
        if !stagedNewPaths.isEmpty {
            try await git.run(["rm", "--cached", "-f", "--"] + stagedNewPaths)
            handledPaths.formUnion(stagedNewPaths)
            for change in stagedAddedOrCopied {
                pathsToTrash.insert(change.path)
            }
            for change in stagedRenamed where change.path != change.oldPath {
                pathsToTrash.insert(change.path)
            }
        }

        var restoreFromHead = Set(stagedTrackedInHead.map(\.path))
        for change in stagedRenamed {
            if let oldPath = change.oldPath, !oldPath.isEmpty {
                restoreFromHead.insert(oldPath)
            }
        }
        handledPaths.formUnion(restoreFromHead)

        if !restoreFromHead.isEmpty {
            if hasHead {
                try await git.run(["checkout", "HEAD", "--"] + restoreFromHead.sorted())
            } else {
                try await git.run(["rm", "--cached", "-f", "--"] + restoreFromHead.sorted())
            }
        }

        let remainingUnstaged = unstagedTracked.filter { !handledPaths.contains($0) }
        if !remainingUnstaged.isEmpty {
            try await git.run(["checkout", "--"] + remainingUnstaged)
        }
        if !submodules.isEmpty {
            try await git.run(["submodule", "update", "--force", "--"] + submodules)
            let fm = FileManager.default
            for sub in submodules {
                let subURL = url.appendingPathComponent(sub)
                if fm.fileExists(atPath: subURL.appendingPathComponent(".git").path) {
                    let subRunner = GitRunner(workingDirectory: subURL)
                    _ = try? await subRunner.run(["checkout", "--", "."])
                    _ = try? await subRunner.run(["clean", "-fd"])
                }
            }
        }
        let fm = FileManager.default
        for p in pathsToTrash.sorted() {
            let target = url.appendingPathComponent(p)
            guard fm.fileExists(atPath: target.path) else { continue }
            do {
                try fm.trashItem(at: target, resultingItemURL: nil)
            } catch {
                try fm.removeItem(at: target)
            }
        }
    }

    // MARK: Hunks

    enum HunkOperation: Sendable { case stage, unstage, discard }

    /// The `git diff` of one file (worktree vs index, or index vs HEAD) split into header + hunks.
    func hunkDiff(path: String, staged: Bool) async throws -> FileDiffPatch {
        if !staged {
            let tracked = try await git.run(["ls-files", "--error-unmatch", "--", path], allowedExitCodes: [0, 1])
            if tracked.isEmpty { return FileDiffPatch(isUntracked: true) }
        }
        var args = ["diff", "--no-ext-diff", "--no-color", "--no-renames", "--src-prefix=a/", "--dst-prefix=b/", "-U3"]
        if staged { args.append("--cached") }
        args += ["--", path]
        let data = try await git.runData(args)
        return HunkPatch.split(String(data: data, encoding: .isoLatin1) ?? "")
    }

    /// Stages, unstages or discards a single hunk by applying a minimal patch.
    /// The hunk is re-located in a fresh diff first, so a file edited since the diff was shown is detected
    /// instead of patched blindly.
    func applyHunk(_ op: HunkOperation, path: String, hunk: RawHunk) async throws {
        let current = try await hunkDiff(path: path, staged: op == .unstage)
        guard let target = HunkPatch.locate(hunk, in: current.hunks) else {
            throw GitError(command: "apply", status: 1,
                           stderr: "This hunk no longer matches the file, so nothing was changed. The diff has been refreshed.")
        }
        let patch = HunkPatch.patch(header: current.header, hunk: target, reverse: op != .stage)
        var args = ["apply", "--recount", "--whitespace=nowarn"]
        switch op {
        case .stage: args.append("--cached")
        case .unstage: args += ["--cached", "-R"]
        case .discard: args.append("-R")
        }
        args.append("-")
        try await git.runData(args, stdin: HunkPatch.data(patch))
    }

    /// Stages, unstages or discards only the selected lines inside `hunk`.
    func applyLines(_ op: HunkOperation, path: String, hunk: RawHunk, selectedLines: IndexSet) async throws {
        let current = try await hunkDiff(path: path, staged: op == .unstage)
        guard let target = HunkPatch.locate(hunk, in: current.hunks) else {
            throw GitError(command: "apply", status: 1,
                           stderr: "This hunk no longer matches the file, so nothing was changed. The diff has been refreshed.")
        }
        guard let patch = HunkPatch.linePatch(header: current.header, hunk: target,
                                              selectedLines: selectedLines, reverse: op != .stage) else {
            return
        }
        var args = ["apply", "--recount", "--whitespace=nowarn"]
        switch op {
        case .stage: args.append("--cached")
        case .unstage: args += ["--cached", "-R"]
        case .discard: args.append("-R")
        }
        args.append("-")
        try await git.runData(args, stdin: HunkPatch.data(patch))
    }

    func commit(message: String, amend: Bool = false) async throws {
        var args = ["commit", "-F", "-"]
        if amend { args.append("--amend") }
        try await git.run(args, stdin: message)
    }

    // MARK: - Branches / remotes

    /// Resolves a revision argument so it can never be parsed as a CLI option by `git checkout` or `git reset`
    /// without passing `--end-of-options`, which breaks on Apple Git 2.39.3 (macOS 14 Sonoma) before Git 2.43.1.
    private func safeNonOptionRevision(_ ref: String, command: String, preferFullRef: Bool = false) async throws -> String {
        guard ref.hasPrefix("-") else { return ref }
        if preferFullRef {
            let sym = try await git.run(
                ["rev-parse", "--verify", "-q", "--symbolic-full-name", "--end-of-options", ref],
                allowedExitCodes: [0, 1, 128]
            ).trimmingCharacters(in: .whitespacesAndNewlines)
            if !sym.isEmpty, !sym.hasPrefix("-") { return sym }
        }
        let oid = try await git.run(
            ["rev-parse", "--verify", "-q", "--end-of-options", "\(ref)^{commit}"],
            allowedExitCodes: [0, 1, 128]
        ).trimmingCharacters(in: .whitespacesAndNewlines)
        if Self.isHexOID(oid) { return oid }
        throw GitError(command: command, status: 128, stderr: "Invalid revision name '\(ref)'.")
    }

    func checkout(_ ref: String) async throws {
        let safeRef = try await safeNonOptionRevision(ref, command: "checkout", preferFullRef: true)
        try await git.run(["checkout", safeRef, "--"])
    }

    /// Detaches HEAD at a commit.
    func checkoutDetached(_ sha: String) async throws {
        let safeSHA = try await safeNonOptionRevision(sha, command: "checkout")
        try await git.run(["checkout", "--detach", safeSHA, "--"])
    }

    /// Checks out a remote branch as a new local tracking branch.
    func checkoutRemote(_ remoteBranch: String) async throws {
        let knownRemotes = (try? await remotes()) ?? []
        let local = Self.splitRemoteBranch(remoteBranch, knownRemotes: knownRemotes)?.branch
            ?? remoteBranch.split(separator: "/").dropFirst().joined(separator: "/")
        guard !local.isEmpty, !local.hasPrefix("-") else {
            throw GitError(command: "checkout", status: 128, stderr: "Invalid local branch name '\(local)'.")
        }
        let safeRemote = remoteBranch.hasPrefix("-") ? "refs/remotes/\(remoteBranch)" : remoteBranch
        try await git.run(["checkout", "-b", local, "--track", safeRemote, "--"])
    }

    func createBranch(_ name: String, from start: String? = nil, checkout: Bool = true) async throws {
        if checkout {
            guard !name.hasPrefix("-") else {
                throw GitError(command: "checkout", status: 128, stderr: "Invalid branch name '\(name)'.")
            }
            if let start {
                let safeStart = try await safeNonOptionRevision(start, command: "checkout", preferFullRef: true)
                try await git.run(["checkout", "-b", name, safeStart, "--"])
            } else {
                try await git.run(["checkout", "-b", name])
            }
        } else {
            try await git.run(["branch", "--end-of-options", name] + (start.map { [$0] } ?? []))
        }
    }

    func deleteBranch(_ name: String, force: Bool = false) async throws {
        try await git.run(["branch", force ? "-D" : "-d", "--end-of-options", name])
    }

    func renameBranch(_ old: String, to new: String) async throws {
        try await git.run(["branch", "-m", "--end-of-options", old, new])
    }

    /// A configured `remote.<name>.fetch` refspec entry from Git config.
    struct RemoteFetchMapping: Equatable, Sendable {
        let remote: String
        let refspec: String
    }

    /// Parses `git config --null --get-regexp '^remote\..*\.fetch$'` output into fetch mappings.
    static func parseRemoteFetchMappings(_ out: String) -> [RemoteFetchMapping] {
        var result: [RemoteFetchMapping] = []
        for record in out.split(separator: "\0", omittingEmptySubsequences: true) {
            let text = String(record)
            guard let nl = text.firstIndex(of: "\n") else { continue }
            let key = String(text[..<nl])
            let value = String(text[text.index(after: nl)...])
            guard key.hasPrefix("remote."), key.hasSuffix(".fetch") else { continue }
            let remoteStart = key.index(key.startIndex, offsetBy: "remote.".count)
            let remoteEnd = key.index(key.endIndex, offsetBy: -".fetch".count)
            guard remoteStart < remoteEnd else { continue }
            let remote = String(key[remoteStart..<remoteEnd])
            if !value.isEmpty {
                result.append(RemoteFetchMapping(remote: remote, refspec: value))
            }
        }
        return result
    }

    func remoteFetchMappings() async throws -> [RemoteFetchMapping] {
        let out = try await git.run(
            ["config", "--null", "--get-regexp", "^remote\\..*\\.fetch$"],
            allowedExitCodes: [0, 1]
        )
        return Self.parseRemoteFetchMappings(out)
    }

    /// Resolves a remote-tracking ref (`origin/feature/x`, `remotes/origin/feature/x`, or `refs/remotes/origin/feature/x`)
    /// to its exact `(remote, branch)` deletion target using configured `remote.<name>.fetch` refspecs.
    /// Respects negative refspecs (`^...`) and throws a clear error when no fetch mapping matches or when multiple
    /// mappings match ambiguously.
    static func resolveRemoteBranchDeletion(
        _ remoteBranch: String,
        fetchMappings: [RemoteFetchMapping]
    ) throws -> (remote: String, branch: String) {
        let fullTrackingRef: String
        if remoteBranch.hasPrefix("refs/remotes/") {
            fullTrackingRef = remoteBranch
        } else if remoteBranch.hasPrefix("remotes/") {
            fullTrackingRef = "refs/\(remoteBranch)"
        } else {
            fullTrackingRef = "refs/remotes/\(remoteBranch)"
        }

        // Collect negative refspecs per remote (`^refs/heads/...` or `^refs/remotes/...`) so excluded branches are ignored.
        var negativeByRemote: [String: [String]] = [:]
        for mapping in fetchMappings where mapping.refspec.hasPrefix("^") {
            let pattern = String(mapping.refspec.dropFirst())
            if !pattern.isEmpty {
                negativeByRemote[mapping.remote, default: []].append(pattern)
            }
        }

        func matchesPattern(_ value: String, pattern: String) -> Bool {
            if let star = pattern.firstIndex(of: "*") {
                let prefix = String(pattern[..<star])
                let suffix = String(pattern[pattern.index(after: star)...])
                guard !suffix.contains("*"),
                      value.hasPrefix(prefix),
                      value.hasSuffix(suffix),
                      value.count >= prefix.count + suffix.count else { return false }
                return true
            }
            return value == pattern
        }

        var matches: [(remote: String, branch: String)] = []
        var seen = Set<String>()

        for mapping in fetchMappings {
            var spec = mapping.refspec
            if spec.hasPrefix("^") { continue } // negative refspec handled above
            if spec.hasPrefix("+") { spec.removeFirst() }
            guard let colon = spec.firstIndex(of: ":") else { continue }
            let src = String(spec[..<colon])
            let dst = String(spec[spec.index(after: colon)...])
            guard !src.isEmpty, !dst.isEmpty else { continue }

            let resolvedSrc: String?
            if let dstStar = dst.firstIndex(of: "*"), let srcStar = src.firstIndex(of: "*") {
                // Standard single-wildcard refspec (e.g. +refs/heads/*:refs/remotes/origin/*)
                let dstPrefix = String(dst[..<dstStar])
                let dstSuffix = String(dst[dst.index(after: dstStar)...])
                guard !dstSuffix.contains("*"), !src[src.index(after: srcStar)...].contains("*"),
                      fullTrackingRef.hasPrefix(dstPrefix),
                      fullTrackingRef.hasSuffix(dstSuffix),
                      fullTrackingRef.count >= dstPrefix.count + dstSuffix.count else { continue }
                let matchStart = fullTrackingRef.index(fullTrackingRef.startIndex, offsetBy: dstPrefix.count)
                let matchEnd = fullTrackingRef.index(fullTrackingRef.endIndex, offsetBy: -dstSuffix.count)
                let wildcard = String(fullTrackingRef[matchStart..<matchEnd])
                guard !wildcard.isEmpty else { continue }
                let srcPrefix = String(src[..<srcStar])
                let srcSuffix = String(src[src.index(after: srcStar)...])
                resolvedSrc = srcPrefix + wildcard + srcSuffix
            } else if !dst.contains("*"), !src.contains("*") {
                resolvedSrc = (dst == fullTrackingRef) ? src : nil
            } else {
                resolvedSrc = nil
            }

            guard let matchedSrc = resolvedSrc, matchedSrc.hasPrefix("refs/heads/") else { continue }
            // Check if a negative refspec on this remote excludes the matched source or tracking destination.
            let negatives = negativeByRemote[mapping.remote] ?? []
            if negatives.contains(where: { matchesPattern(matchedSrc, pattern: $0) || matchesPattern(fullTrackingRef, pattern: $0) }) {
                continue
            }
            let branch = String(matchedSrc.dropFirst("refs/heads/".count))
            guard !branch.isEmpty else { continue }
            let dedupeKey = "\(mapping.remote)\0\(branch)"
            if seen.insert(dedupeKey).inserted {
                matches.append((mapping.remote, branch))
            }
        }

        if matches.isEmpty {
            throw GitError(
                command: "push --delete",
                status: 1,
                stderr: "Cannot delete '\(remoteBranch)': no configured remote fetch mapping matches '\(fullTrackingRef)'."
            )
        }
        if matches.count > 1 {
            let desc = matches
                .sorted { $0.remote == $1.remote ? $0.branch < $1.branch : $0.remote < $1.remote }
                .map { "\($0.remote) -> refs/heads/\($0.branch)" }
                .joined(separator: ", ")
            throw GitError(
                command: "push --delete",
                status: 1,
                stderr: "Cannot delete '\(remoteBranch)': ambiguous remote fetch mappings (\(desc))."
            )
        }
        return matches[0]
    }

    /// Deletes a branch on its remote (`remoteBranch` is the short ref name, e.g. `origin/feature/x`),
    /// resolving the destination strictly from configured `remote.<name>.fetch` mappings.
    func deleteRemoteBranch(_ remoteBranch: String) async throws {
        let mappings = try await remoteFetchMappings()
        let target = try Self.resolveRemoteBranchDeletion(remoteBranch, fetchMappings: mappings)
        try await git.run(["push", "--delete", "--", target.remote, "refs/heads/\(target.branch)"])
    }

    func createTag(_ name: String, at sha: String) async throws {
        try await git.run(["tag", "--end-of-options", name, sha])
    }

    func pushTag(_ name: String) async throws {
        let remote = try await defaultRemote(for: nil)
        try await git.run(["push", "--", remote, "refs/tags/\(name)"])
    }

    /// Deletes a tag locally and, optionally, on the remote (remote first, so a failure leaves the local tag intact).
    func deleteTag(_ name: String, alsoRemote: Bool) async throws {
        if alsoRemote {
            let remote = try await defaultRemote(for: nil)
            do {
                try await git.run(["push", "--delete", "--", remote, "refs/tags/\(name)"])
            } catch let e as GitError where e.stderr.contains("remote ref does not exist") {
                // Never pushed: nothing to delete remotely.
            }
        }
        try await git.run(["tag", "-d", "--end-of-options", name])
    }

    // MARK: Remote operations

    enum PullMode: String, CaseIterable, Identifiable, Sendable {
        case merge, rebase, fastForwardOnly
        var id: String { rawValue }
        var title: String {
            switch self {
            case .merge: "Merge"
            case .rebase: "Rebase"
            case .fastForwardOnly: "Fast-forward only"
            }
        }
        var flag: String {
            switch self {
            case .merge: "--no-rebase"
            case .rebase: "--rebase"
            case .fastForwardOnly: "--ff-only"
            }
        }
    }

    /// Without `prune` the flag is left off, so git's own `fetch.prune` setting decides.
    /// Like every foreground remote operation, cancelling the calling task stops git (`CancellationError`).
    func fetch(prune: Bool = true, progress: RemoteOpHandler? = nil) async throws {
        try await runRemote(["fetch", "--all"] + (prune ? ["--prune"] : []), progress: progress)
    }

    /// Non-interactive background fetch with a timeout; never prompts for credentials and cancels cleanly.
    func fetchSilent(prune: Bool = true, timeout: TimeInterval = 45) async throws {
        try await git.runCancellable(["fetch", "--all"] + (prune ? ["--prune"] : []), timeout: timeout)
    }

    func fetch(remote: String, prune: Bool = true, progress: RemoteOpHandler? = nil) async throws {
        try await runRemote(["fetch"] + (prune ? ["--prune"] : []) + ["--", remote], progress: progress)
    }

    func pull(mode: PullMode = .merge, progress: RemoteOpHandler? = nil) async throws {
        var args = ["pull", mode.flag]
        if mode == .merge { args.append("--no-edit") }
        try await runRemote(args, progress: progress)
    }

    /// Runs a command that talks to a remote. No timeout: the user cancels a hang. With a `progress` handler git
    /// is asked for `--progress`, and its output is streamed to it line by line, redacted.
    private func runRemote(_ args: [String], progress: RemoteOpHandler?) async throws {
        guard let progress, let command = args.first else {
            try await git.runCancellable(args)
            return
        }
        let parser = RemoteOutputParser(handler: progress)
        defer { parser.finish() }
        try await git.runCancellable([command, "--progress"] + args.dropFirst(),
                                     onErrorOutput: parser.stderr, onOutput: parser.stdout)
    }

    /// Absolute path of a file in this worktree's git directory, such as `FETCH_HEAD`.
    func gitPath(_ name: String) async -> URL? {
        guard let path = try? await git.run(["rev-parse", "--path-format=absolute", "--git-path", name])
            .trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else { return nil }
        return URL(fileURLWithPath: path)
    }

    /// Lock files under the common git directory that were created at or after `date`: those a stopped remote
    /// operation may have left behind (a killed git can't clean up). Doesn't look at `index.lock`: fetch and
    /// push never take it, and pull is only stopped before it merges.
    func remoteOperationLocks(since date: Date) async -> [URL] {
        guard let common = try? await git.run(["rev-parse", "--path-format=absolute", "--git-common-dir"])
            .trimmingCharacters(in: .whitespacesAndNewlines), !common.isEmpty else { return [] }
        let root = URL(fileURLWithPath: common, isDirectory: true)
        let fm = FileManager.default
        var candidates = ["packed-refs.lock", "shallow.lock", "FETCH_HEAD.lock", "config.lock"]
            .map { root.appendingPathComponent($0) }
        if let walker = fm.enumerator(at: root.appendingPathComponent("refs"), includingPropertiesForKeys: nil) {
            for case let file as URL in walker where file.pathExtension == "lock" { candidates.append(file) }
        }
        return candidates.filter { file in
            guard let modified = (try? fm.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date else { return false }
            return modified >= date.addingTimeInterval(-1)
        }
    }

    /// Upstream of a local branch as `remote/branch`, or nil when it has none.
    func upstream(of branch: String) async throws -> String? {
        let s = try await git.run(["rev-parse", "--abbrev-ref", "\(branch)@{upstream}"], allowedExitCodes: [0, 128])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    /// Remote used to publish a branch (or tags when `branch` is nil): the branch's push remote,
    /// `remote.pushDefault`, `origin`, the only remote, or the first one.
    func defaultRemote(for branch: String?) async throws -> String {
        func config(_ key: String) async throws -> String? {
            let v = try await git.run(["config", "--get", key], allowedExitCodes: [0, 1]).trimmingCharacters(in: .whitespacesAndNewlines)
            return v.isEmpty ? nil : v
        }
        let remotes = try await self.remotes()
        guard !remotes.isEmpty else {
            throw GitError(command: "push", status: 1, stderr: "No remote is configured. Add a remote from the Remotes section or Repository › Remotes › Add Remote.")
        }
        if let branch {
            if let r = try await config("branch.\(branch).pushRemote"), remotes.contains(r) { return r }
            if let r = try await config("branch.\(branch).remote"), remotes.contains(r) { return r }
        }
        if let r = try await config("remote.pushDefault"), remotes.contains(r) { return r }
        if remotes.contains("origin") { return "origin" }
        return remotes[0]
    }

    /// Pushes the current branch. Branches without an upstream are published with `--set-upstream`
    /// to their default remote. Returns the upstream that was newly configured, if any.
    @discardableResult
    func push(forceWithLease: Bool = false, progress: RemoteOpHandler? = nil) async throws -> String? {
        guard let branch = try await currentBranch() else {
            throw GitError(command: "push", status: 1, stderr: "HEAD is detached. Check out a branch before pushing.")
        }
        var args = ["push"]
        if forceWithLease { args.append("--force-with-lease") }
        if try await upstream(of: branch) != nil {
            try await runRemote(args, progress: progress)
            return nil
        }
        let remote = try await defaultRemote(for: branch)
        args += ["--set-upstream", "--", remote, branch]
        try await runRemote(args, progress: progress)
        return "\(remote)/\(branch)"
    }

    /// Pushes `branch` to `remote` and sets it as upstream (sidebar "Push (Set Upstream)").
    func push(setUpstream branch: String, progress: RemoteOpHandler? = nil) async throws {
        let remote = try await defaultRemote(for: branch)
        try await runRemote(["push", "--set-upstream", "--", remote, branch], progress: progress)
    }

    func rebase(onto ref: String) async throws {
        try await git.run(["rebase", "--end-of-options", ref])
    }

    /// `git rebase --onto <newBase> <upstream>`: replays the commits in `upstream..HEAD` on top of `newBase`.
    /// The current branch is rebased in place; passing `<branch>` would check it out first and break undo.
    func rebase(onto newBase: String, upstream: String) async throws {
        guard try await currentBranch() != nil else {
            throw GitError(command: "rebase", status: 1, stderr: "HEAD is detached. Check out a branch before rebasing.")
        }
        try await git.run(["rebase", "--onto", newBase, "--end-of-options", upstream])
    }

    func merge(_ ref: String) async throws {
        try await git.run(["merge", "--no-edit", "--end-of-options", ref])
    }

    /// `fastForwardOnly` refuses anything but a fast-forward; `noFastForward` always records a merge commit.
    func merge(_ ref: String, fastForwardOnly: Bool = false, noFastForward: Bool = false) async throws {
        var args = ["merge", "--no-edit"]
        if fastForwardOnly { args.append("--ff-only") }
        if noFastForward { args.append("--no-ff") }
        try await git.run(args + ["--end-of-options", ref])
    }

    /// Points a branch that isn't checked out at `sha`, only if it still points at `expected`: a branch that moved
    /// since the graph was drawn is left alone. Refuses the checked-out branch, which needs a reset.
    func moveBranch(_ name: String, to sha: String, expected: String) async throws {
        if try await currentBranch() == name {
            throw GitError(command: "update-ref", status: 1, stderr: "“\(name)” is checked out. Reset it instead.")
        }
        // `update-ref` doesn't refuse a branch another worktree has checked out; that worktree's HEAD would move
        // under its files.
        let worktrees = try await git.run(["worktree", "list", "--porcelain"])
        if worktrees.split(separator: "\n").contains(where: { $0 == "branch refs/heads/\(name)" }) {
            throw GitError(command: "update-ref", status: 1, stderr: "“\(name)” is checked out in another worktree.")
        }
        try await git.run(["update-ref", "-m", "graph: move \(name) to \(sha.prefix(12))",
                           "refs/heads/\(name)", sha, expected])
    }

    /// Pushes a local branch to `remote` under the same name. Sets the upstream when the branch has none.
    func push(branch: String, remote: String, progress: RemoteOpHandler? = nil) async throws {
        var args = ["push"]
        if try await upstream(of: branch) == nil { args.append("--set-upstream") }
        try await runRemote(args + ["--", remote, branch], progress: progress)
    }
    func mergeAbort() async throws { try await git.run(["merge", "--abort"]) }
    func cherryPick(_ sha: String) async throws { try await git.run(["cherry-pick", "--end-of-options", sha]) }
    func revert(_ sha: String) async throws { try await git.run(["revert", "--no-edit", "--end-of-options", sha]) }
    func reset(to sha: String, mode: String = "--mixed") async throws {
        let safeSHA = try await safeNonOptionRevision(sha, command: "reset")
        try await git.run(["reset", mode, safeSHA])
    }

    /// True when HEAD is already contained in some remote-tracking branch.
    func isHeadPublished() async throws -> Bool {
        guard try await headSHA() != nil else { return false }
        let out = try await git.run(["branch", "-r", "--contains", "HEAD"], allowedExitCodes: [0, 128])
        return out.split(separator: "\n").contains { !$0.contains("->") && !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// `git reset --soft HEAD~1`; returns the undone commit's message so it can be put back in the composer.
    /// Merge commits are refused so second-parent ancestry is never silently flattened into the index.
    func undoLastCommit() async throws -> String {
        guard try await headSHA() != nil else {
            throw GitError(command: "reset", status: 1, stderr: "There is no commit to undo.")
        }
        let revLine = try await git.run(["rev-list", "--parents", "-n", "1", "HEAD"])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let parentCount = max(0, revLine.split(separator: " ").count - 1)
        if parentCount > 1 {
            throw GitError(
                command: "reset",
                status: 1,
                stderr: "HEAD is a merge commit. Use Reset Current Branch from the Commit Graph to choose which parent to reset to."
            )
        }
        let message = try await git.run(["log", "-1", "--format=%B", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        if parentCount == 1 {
            try await git.run(["reset", "--soft", "HEAD~1"])
        } else if let branch = try await currentBranch() {
            // Root commit on a branch: delete the branch ref so HEAD returns to unborn while keeping the index staged.
            try await git.run(["update-ref", "-d", "refs/heads/\(branch)"])
        } else {
            throw GitError(command: "reset", status: 1, stderr: "Cannot undo an initial commit while HEAD is detached.")
        }
        return message
    }

    // MARK: Operations in progress

    /// Detects a paused merge / rebase / cherry-pick / revert / am (worktree-aware via `--git-path`).
    func currentOperation(knownGitDir: URL? = nil) async throws -> RepoOperation? {
        let fm = FileManager.default
        if let gitDir = knownGitDir ?? Self.fastGitDirectories(for: url)?.gitDir {
            func exists(_ name: String) -> Bool {
                fm.fileExists(atPath: gitDir.appendingPathComponent(name).path)
            }
            let isAm = fm.fileExists(atPath: gitDir.appendingPathComponent("rebase-apply/applying").path)
            if exists("rebase-merge") || (exists("rebase-apply") && !isAm) { return .rebase }
            if exists("rebase-apply") && isAm { return .am }
            if exists("MERGE_HEAD") { return .merge }
            if exists("CHERRY_PICK_HEAD") { return .cherryPick }
            if exists("REVERT_HEAD") { return .revert }
            return nil
        }

        let names = ["MERGE_HEAD", "rebase-merge", "rebase-apply", "CHERRY_PICK_HEAD", "REVERT_HEAD"]
        var args = ["rev-parse"]
        for n in names { args += ["--git-path", n] }
        let out = try await git.run(args)
        let paths = out.components(separatedBy: "\n")
        guard paths.count >= names.count else { return nil }
        func resolve(_ p: String) -> URL { p.hasPrefix("/") ? URL(fileURLWithPath: p) : url.appendingPathComponent(p) }
        func exists(_ i: Int) -> Bool { fm.fileExists(atPath: resolve(paths[i]).path) }
        // `rebase-apply/applying` marks `git am`, which is not a rebase.
        let isAm = fm.fileExists(atPath: resolve(paths[2]).appendingPathComponent("applying").path)
        if exists(1) || (exists(2) && !isAm) { return .rebase }
        if exists(2) && isAm { return .am }
        if exists(0) { return .merge }
        if exists(3) { return .cherryPick }
        if exists(4) { return .revert }
        return nil
    }

    func continueOperation(_ op: RepoOperation) async throws {
        try await git.run([op.command, "--continue"], environment: ["GIT_EDITOR": "true"])
        if op == .rebase, try await currentOperation() == nil {
            await cleanupInteractiveRebaseArtifacts()
        }
    }
    func skipOperation(_ op: RepoOperation) async throws {
        guard op.canSkip else { return }
        try await git.run([op.command, "--skip"], environment: ["GIT_EDITOR": "true"])
        if op == .rebase, try await currentOperation() == nil {
            await cleanupInteractiveRebaseArtifacts()
        }
    }
    func abortOperation(_ op: RepoOperation) async throws {
        try await git.run([op.command, "--abort"])
        if op == .rebase {
            await cleanupInteractiveRebaseArtifacts()
        }
    }

    // MARK: Interactive rebase

    /// True when `ancestor` is an ancestor of `descendant` (or equal to it).
    func isAncestor(_ ancestor: String, of descendant: String) async throws -> Bool {
        let count = try await git.run(["rev-list", "--count", "\(descendant)..\(ancestor)"], allowedExitCodes: [0, 128])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return count == "0"
    }

    /// Commits from `baseSHA` (exclusive) up to `HEAD` in oldest-first order. Pass `nil` for `--root`.
    func rebaseableCommits(onto baseSHA: String?) async throws -> [Commit] {
        var args = ["log", "--reverse", "--topo-order",
                    "--format=%H\u{1f}%P\u{1f}%an\u{1f}%ae\u{1f}%at\u{1f}%s\u{1f}%b\u{1e}"]
        if let baseSHA {
            args.append("\(baseSHA)..HEAD")
        } else {
            args.append("HEAD")
        }
        let out = try await git.run(args, allowedExitCodes: [0, 128])
        return Self.parseLog(out)
    }

    /// Subset of `shas` already contained in at least one remote-tracking branch.
    func publishedSHAs(among shas: [String]) async throws -> Set<String> {
        guard !shas.isEmpty else { return [] }
        let out = try await git.run(["rev-list", "--remotes"], allowedExitCodes: [0, 128])
        let remoteSet = Set(out.split(separator: "\n").map(String.init))
        return Set(shas.filter { remoteSet.contains($0) })
    }

    /// Executes an interactive rebase completely non-interactively using `GIT_SEQUENCE_EDITOR` and `GIT_EDITOR=true`.
    func runInteractiveRebase(_ plan: InteractiveRebasePlan) async throws {
        if let err = plan.validate() {
            throw GitError(command: "rebase -i", status: 1, stderr: err.description)
        }
        let dirs = try await gitDirectories()
        let msgDir = dirs.gitDir.appendingPathComponent("graph-rebase-msgs", isDirectory: true)
        try? FileManager.default.removeItem(at: msgDir)
        try FileManager.default.createDirectory(at: msgDir, withIntermediateDirectories: true)

        let built = plan.buildTodoAndMessages(messageDirectory: msgDir)
        for (fileURL, content) in built.messageFiles {
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
        }
        let todoURL = msgDir.appendingPathComponent("todo.txt")
        try built.todo.write(to: todoURL, atomically: true, encoding: .utf8)

        let seqScriptURL = msgDir.appendingPathComponent("sequence-editor.sh")
        let script = "#!/bin/sh\ncp \(InteractiveRebasePlan.shellQuote(todoURL.path)) \"$1\"\n"
        try script.write(to: seqScriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: seqScriptURL.path)

        var args = ["rebase", "-i"]
        if plan.autostash { args.append("--autostash") }
        if let onto = plan.onto {
            args.append(onto)
        } else {
            args.append("--root")
        }

        let env = [
            "GIT_SEQUENCE_EDITOR": seqScriptURL.path,
            "GIT_EDITOR": "true",
        ]

        do {
            try await git.run(args, environment: env)
            await cleanupInteractiveRebaseArtifacts()
        } catch {
            // Keep `graph-rebase-msgs` if git paused on conflicts so `--continue` can finish `exec` steps.
            if (try? await currentOperation()) != .rebase {
                await cleanupInteractiveRebaseArtifacts()
            }
            throw error
        }
    }

    func cleanupInteractiveRebaseArtifacts() async {
        guard let dirs = try? await gitDirectories() else { return }
        let msgDir = dirs.gitDir.appendingPathComponent("graph-rebase-msgs", isDirectory: true)
        try? FileManager.default.removeItem(at: msgDir)
    }

    // MARK: - Stash

    struct StashOptions: Equatable, Sendable {
        var message: String = ""
        var includeUntracked: Bool = true
        var keepIndex: Bool = false
        var stagedOnly: Bool = false
        var paths: [String] = []

        var arguments: [String] {
            var args = ["stash", "push"]
            if stagedOnly {
                args.append("--staged")
            } else {
                if includeUntracked { args.append("-u") }
                if keepIndex { args.append("--keep-index") }
            }
            let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                args += ["-m", trimmed]
            }
            var seen = Set<String>()
            let uniquePaths = paths.filter { !$0.isEmpty && seen.insert($0).inserted }
            if !uniquePaths.isEmpty {
                args.append("--")
                args.append(contentsOf: uniquePaths)
            }
            return args
        }
    }

    func stashPush(_ options: StashOptions) async throws {
        try await git.run(options.arguments)
    }

    func stashPush(message: String? = nil, includeUntracked: Bool = true) async throws {
        try await stashPush(StashOptions(message: message ?? "", includeUntracked: includeUntracked))
    }
    func stashPop(_ ref: String = "stash@{0}") async throws { try await git.run(["stash", "pop", ref]) }
    func stashApply(_ ref: String) async throws { try await git.run(["stash", "apply", ref]) }
    func stashDrop(_ ref: String) async throws { try await git.run(["stash", "drop", ref]) }

    // MARK: - Merge conflicts

    /// Info about the in-progress conflicted operation: (ours sha, theirs sha, operation message).
    func mergeHeads() async throws -> (ours: String?, theirs: String?, message: String?) {
        let ours = try await headSHA()
        var theirs: String? = nil
        for candidate in ["MERGE_HEAD", "REBASE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD"] {
            let resolved = try await git.run(["rev-parse", "-q", "--verify", candidate], allowedExitCodes: [0, 1, 128])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if Self.isHexOID(resolved) {
                theirs = resolved
                break
            }
        }
        let gd = (try? await gitDirectories().gitDir) ?? url.appendingPathComponent(".git")
        let msg = (try? String(contentsOf: gd.appendingPathComponent("MERGE_MSG"), encoding: .utf8))
            ?? (try? String(contentsOf: gd.appendingPathComponent("rebase-merge/message"), encoding: .utf8))
        return (ours, theirs, msg?.components(separatedBy: "\n").first)
    }

    /// Writes resolved content to the working tree and stages it.
    func resolveConflict(path: String, content: String, encoding: String.Encoding = .utf8) async throws {
        let data = content.data(using: encoding) ?? Data(content.utf8)
        try data.write(to: url.appendingPathComponent(path))
        try await git.run(["add", "--", path])
    }
}
