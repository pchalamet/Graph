import Foundation

extension GitRepository {
    /// Runs a cancellable server-side `git log` search supporting `--grep`, `-S`, `-G`, `--author`, date ranges,
    /// and pathspecs across the full repository history.
    func searchLog(
        _ query: HistorySearchQuery,
        ref: String? = nil,
        includeRemotes: Bool = true
    ) async throws -> [Commit] {
        guard query.isActive else { return [] }

        let hasHead = (try? await headSHA()) != nil

        // In Quick full-history mode with text, combine `--grep`, `--author`, and optional SHA prefix matches.
        if query.mode == .quick && !query.trimmedText.isEmpty {
            return try await searchQuickFullHistory(query, ref: ref, includeRemotes: includeRemotes, includeHead: hasHead)
        }

        let args = query.gitLogArguments(ref: ref, includeRemotes: includeRemotes, includeHead: hasHead)
        do {
            let out = try await rawCancellable(args, timeout: 60)
            return Self.parseLog(out)
        } catch let error as GitError where error.status == 128 && isEmptyHistoryError(error) {
            return []
        }
    }

    private func searchQuickFullHistory(
        _ query: HistorySearchQuery,
        ref: String?,
        includeRemotes: Bool,
        includeHead: Bool
    ) async throws -> [Commit] {
        let grepArgs = query.gitLogArguments(ref: ref, includeRemotes: includeRemotes, includeHead: includeHead, quickOverrideFlag: "--grep")
        let authorArgs = query.trimmedAuthor.isEmpty
            ? query.gitLogArguments(ref: ref, includeRemotes: includeRemotes, includeHead: includeHead, quickOverrideFlag: "--author")
            : nil

        async let grepTask: [Commit] = runSearchPass(grepArgs)
        async let authorTask: [Commit] = authorArgs != nil ? runSearchPass(authorArgs!) : []
        async let shaTask: Commit? = query.looksLikeCommitSHA ? lookupCommitPrefix(query.trimmedText) : nil

        let (byMessage, byAuthor, bySHA) = try await (grepTask, authorTask, shaTask)

        var merged: [Commit] = []
        var seen = Set<String>()

        if let bySHA, matchesDateFilter(bySHA, query: query), seen.insert(bySHA.id).inserted {
            merged.append(bySHA)
        }
        for commit in byMessage where seen.insert(commit.id).inserted {
            merged.append(commit)
        }
        for commit in byAuthor where seen.insert(commit.id).inserted {
            merged.append(commit)
        }

        // Keep chronological newest-first ordering across merged passes.
        if !byAuthor.isEmpty {
            merged.sort { $0.date > $1.date }
        }
        if merged.count > query.limit {
            merged = Array(merged.prefix(query.limit))
        }
        return merged
    }

    private func runSearchPass(_ args: [String]) async throws -> [Commit] {
        do {
            let out = try await rawCancellable(args, timeout: 60)
            return Self.parseLog(out)
        } catch let error as GitError where error.status == 128 && isEmptyHistoryError(error) {
            return []
        }
    }

    private func lookupCommitPrefix(_ prefix: String) async -> Commit? {
        guard let resolved = try? await raw(["rev-parse", "--verify", "--quiet", "\(prefix)^{commit}"], allowedExitCodes: [0, 1, 128])
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !resolved.isEmpty else { return nil }
        return try? await commit(resolved)
    }

    private func matchesDateFilter(_ commit: Commit, query: HistorySearchQuery) -> Bool {
        if let since = query.sinceDate, commit.date < since { return false }
        if let until = query.untilDate, commit.date > until { return false }
        return true
    }

    private func isEmptyHistoryError(_ error: GitError) -> Bool {
        let lower = error.stderr.lowercased()
        return lower.contains("does not have any commits yet")
            || lower.contains("bad default revision")
            || lower.contains("unknown revision or path not in the working tree")
    }
}
