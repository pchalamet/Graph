import Foundation

/// How a patch's text is shaped, which decides how it can be applied.
enum PatchFormat: Equatable, Sendable {
    /// `git format-patch` output (mail headers + diff): applied with `git am`, which recreates the commit.
    case mailbox
    /// A bare diff (`git diff` / `git show --format=`): applied to the working tree and index with `git apply`.
    case diff
    /// Neither: nothing git could apply.
    case unknown

    /// Sniffs the start of a patch. A mailbox opens with `From <sha> <date>` or mail headers before any diff.
    static func detect(_ data: Data) -> PatchFormat {
        let text = GitRepository.decodePatch(data.prefix(64 * 1024))
        var sawHeader = false
        for line in text.split(separator: "\n", omittingEmptySubsequences: false).prefix(400) {
            if line.hasPrefix("diff --git ") || line.hasPrefix("--- ") || line.hasPrefix("Index: ") {
                return sawHeader ? .mailbox : .diff
            }
            if line.hasPrefix("From ") || line.hasPrefix("From: ") || line.hasPrefix("Subject: ") {
                sawHeader = true
            }
        }
        return sawHeader ? .mailbox : .unknown
    }
}

extension GitRepository {
    /// Patch bytes as text: UTF-8 when valid, otherwise Latin-1 so no byte is lost or replaced.
    static func decodePatch<D: DataProtocol>(_ data: D) -> String {
        let bytes = Data(data)
        return String(data: bytes, encoding: .utf8) ?? String(data: bytes, encoding: .isoLatin1) ?? ""
    }

    /// `git format-patch` for one commit, ready for `git am`. Merge commits have no single patch and are refused.
    func formatPatch(_ sha: String) async throws -> Data {
        try await refuseMerge(sha, command: "format-patch")
        let data = try await rawData(["format-patch", "-1", "--stdout", "--binary", "--no-signature", "--end-of-options", sha, "--"])
        guard !data.isEmpty else {
            throw GitError(command: "format-patch", status: 1, stderr: "This commit has no changes to export.")
        }
        return data
    }

    /// The commit's changes as a plain diff (no headers), for `git apply` or pasting into a review.
    func diffPatch(_ sha: String) async throws -> Data {
        try await refuseMerge(sha, command: "show")
        // `git show` handles a root commit, which `diff-tree` needs `--root` for.
        let data = try await rawData(["show", "--format=", "--patch", "--binary", "--no-color", "--no-ext-diff", "--end-of-options", sha, "--"])
        guard !data.isEmpty else {
            throw GitError(command: "show", status: 1, stderr: "This commit has no changes to export.")
        }
        return data
    }

    /// Writes one `.patch` file per commit selected by `revisions` (e.g. `["-1", sha]` or `["base..HEAD"]`) into `directory`.
    /// Returns the files written, oldest first.
    @discardableResult
    func formatPatches(_ revisions: [String], to directory: URL) async throws -> [URL] {
        var flags: [String] = []
        var revArgs: [String] = []
        var i = 0
        while i < revisions.count {
            if revisions[i] == "-1" || revisions[i].hasPrefix("-") && Int(revisions[i].dropFirst()) != nil {
                flags.append(revisions[i])
            } else {
                revArgs.append(revisions[i])
            }
            i += 1
        }
        let out = try await raw(["format-patch", "--binary", "--no-signature", "-o", directory.path] + flags + ["--end-of-options"] + revArgs + ["--"])
        return out.split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
    }

    /// Applies a patch, choosing the command from its shape:
    /// a mailbox goes through `git am --3way` (new commits; conflicts pause as `.am`),
    /// a plain diff through `git apply --3way --index` (staged changes, no commit).
    @discardableResult
    func applyPatch(_ data: Data) async throws -> PatchFormat {
        switch PatchFormat.detect(data) {
        case .mailbox:
            try await refuseIfOperationInProgress()
            // With no file argument `am` reads the mailbox from stdin.
            try await rawData(["am", "--3way", "--keep-cr"], stdin: data)
            return .mailbox
        case .diff:
            try await rawData(["apply", "--3way", "--index", "--whitespace=nowarn", "-"], stdin: data)
            return .diff
        case .unknown:
            throw GitError(command: "apply", status: 1,
                           stderr: "This doesn’t look like a patch. Expected `git format-patch` output or a diff.")
        }
    }

    /// Applies patch files in order. Each one is sniffed: all mailboxes go to one `git am`, otherwise each diff
    /// is applied on its own.
    @discardableResult
    func applyPatchFiles(_ urls: [URL]) async throws -> PatchFormat {
        let contents = try urls.map { try Data(contentsOf: $0) }
        let formats = contents.map(PatchFormat.detect)
        if let bad = formats.firstIndex(of: .unknown) {
            throw GitError(command: "apply", status: 1,
                           stderr: "“\(urls[bad].lastPathComponent)” doesn’t look like a patch.")
        }
        if formats.allSatisfy({ $0 == .mailbox }) {
            try await refuseIfOperationInProgress()
            try await raw(["am", "--3way", "--keep-cr", "--"] + urls.map(\.path))
            return .mailbox
        }
        guard formats.allSatisfy({ $0 == .diff }) else {
            throw GitError(command: "apply", status: 1,
                           stderr: "Mixing format-patch files and plain diffs isn’t supported. Apply them separately.")
        }
        for data in contents { try await applyPatch(data) }
        return .diff
    }

    private func refuseMerge(_ sha: String, command: String) async throws {
        let parents = try await raw(["rev-list", "--parents", "-n", "1", "--end-of-options", sha, "--"])
            .split(separator: " ").count - 1
        if parents > 1 {
            throw GitError(command: command, status: 1, stderr: "A merge commit can’t be exported as a single patch.")
        }
    }

    private func refuseIfOperationInProgress() async throws {
        if let op = try await currentOperation() {
            throw GitError(command: "am", status: 1,
                           stderr: "\(op.inProgressTitle). Continue or abort it before applying a patch.")
        }
    }
}
