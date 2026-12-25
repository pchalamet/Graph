import Foundation

extension GitRepository {
    /// Returns reflog entries for `ref` (defaults to `"HEAD"`), newest first.
    func reflog(ref: String = "HEAD", limit: Int = 200) async throws -> [ReflogEntry] {
        let out = try await raw([
            "log", "-g", "-n", String(limit), "--date=unix",
            "--format=%H\u{1f}%gd\u{1f}%gs\u{1f}%an\u{1f}%s\u{1f}%ct\u{1e}",
            "--end-of-options", ref, "--",
        ], allowedExitCodes: [0, 128])
        return ReflogParser.parse(out, ref: ref)
    }

    /// The members of `shas` that no ref (branches, tags, remotes, stash, HEAD) can reach any more.
    /// Asks git rather than the loaded history, which is capped and may be filtered to one branch.
    func unreachableCommits(among shas: [String]) async throws -> Set<String> {
        let wanted = Set(shas)
        guard !wanted.isEmpty else { return [] }
        // Over stdin: a long reflog would not fit on a command line. `--not` after `--stdin` only negates `--all`.
        let out = try await raw(["rev-list", "--ignore-missing", "--stdin", "--not", "--all"],
                                stdin: wanted.joined(separator: "\n") + "\n")
        var result: Set<String> = []
        for line in out.split(separator: "\n") {
            let sha = String(line)
            if wanted.contains(sha) { result.insert(sha) }
        }
        return result
    }

    /// Restores a previously deleted branch pointing at `sha` (without checking it out).
    func restoreBranch(name: String, at sha: String) async throws {
        _ = try await raw(["branch", "--end-of-options", name, sha])
    }

    /// Re-attaches a previously dropped stash commit SHA back onto `refs/stash`.
    func restoreDroppedStash(sha: String, message: String) async throws {
        guard Self.isHexOID(sha) else {
            throw GitError(command: "stash store", status: 1, stderr: "Invalid stash commit SHA: \(sha)")
        }
        let label = message.trimmingCharacters(in: .whitespacesAndNewlines)
        var args = ["stash", "store"]
        if !label.isEmpty {
            args += ["-m", label]
        }
        args.append(sha)
        _ = try await raw(args)
    }
}
