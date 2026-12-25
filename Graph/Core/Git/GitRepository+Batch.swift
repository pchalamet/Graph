import Foundation

/// Git commands behind the sidebar's batch actions. Local work runs item by item so one failure (an unmerged branch,
/// a dirty worktree) doesn't stop the rest; work on a remote runs as one push per remote so it asks to sign in once.
extension GitRepository {
    /// `git branch -d|-D` per branch.
    func deleteBranches(_ names: [String], force: Bool) async -> BatchOutcome<String> {
        var outcome = BatchOutcome<String>()
        for name in names {
            do {
                try await deleteBranch(name, force: force)
                outcome.succeeded.append(name)
            } catch {
                outcome.failed.append((name, Self.batchMessage(error)))
            }
        }
        return outcome
    }

    /// `git worktree remove` per folder.
    func removeWorktrees(_ paths: [String], force: Bool) async -> BatchOutcome<String> {
        var outcome = BatchOutcome<String>()
        for path in paths {
            do {
                try await removeWorktree(at: path, force: force)
                outcome.succeeded.append(path)
            } catch {
                outcome.failed.append((path, Self.batchMessage(error)))
            }
        }
        return outcome
    }

    /// Drops stashes from the highest index down, so dropping one doesn't renumber the ones still to go, and checks
    /// each still holds the commit it held when it was picked.
    func dropStashes(_ stashes: [Stash]) async -> BatchOutcome<Stash> {
        var outcome = BatchOutcome<Stash>()
        for stash in Self.stashDropOrder(stashes) {
            do {
                let current = try await raw(["rev-parse", "--verify", "-q", stash.ref], allowedExitCodes: [0, 1])
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard current == stash.sha else {
                    outcome.failed.append((stash, "\(stash.ref) changed since it was selected"))
                    continue
                }
                try await stashDrop(stash.ref)
                outcome.succeeded.append(stash)
            } catch {
                outcome.failed.append((stash, Self.batchMessage(error)))
            }
        }
        return outcome
    }

    /// Deletes remote branches (`origin/feature/x`) with one `git push --delete -- <remote> …` per remote.
    /// Resolves every branch strictly from configured `remote.<name>.fetch` mappings before pushing,
    /// stopping with a clear error when any branch is unmapped or matches multiple remotes ambiguously.
    func deleteRemoteBranches(_ remoteBranches: [String]) async throws {
        guard !remoteBranches.isEmpty else { return }
        let mappings = try await remoteFetchMappings()
        let grouped = try Self.groupRemoteDeletions(remoteBranches, fetchMappings: mappings)
        var firstError: Error?
        for (remote, branches) in grouped {
            do {
                _ = try await raw(["push", "--delete", "--", remote] + branches.map { "refs/heads/\($0)" })
            } catch {
                firstError = firstError ?? error
            }
        }
        if let firstError { throw firstError }
    }

    /// Resolves and groups remote branch deletions by destination remote using configured fetch mappings.
    static func groupRemoteDeletions(
        _ remoteBranches: [String],
        fetchMappings: [RemoteFetchMapping]
    ) throws -> [(remote: String, branches: [String])] {
        var groups: [String: [String]] = [:]
        for name in remoteBranches {
            let target = try resolveRemoteBranchDeletion(name, fetchMappings: fetchMappings)
            groups[target.remote, default: []].append(target.branch)
        }
        return groups.keys.sorted().map { ($0, groups[$0] ?? []) }
    }

    /// `git tag -d --end-of-options a b c`, after one `git push --delete -- <remote>` for them all when `alsoRemote`.
    /// Tags that were never pushed are fine: the push still deletes the others.
    func deleteTags(_ names: [String], alsoRemote: Bool) async throws {
        guard !names.isEmpty else { return }
        if alsoRemote {
            let remote = try await defaultRemote(for: nil)
            do {
                _ = try await raw(["push", "--delete", "--", remote] + names.map { "refs/tags/\($0)" })
            } catch let e as GitError where Self.onlyMissingRemoteRefs(e.stderr) {
                // Some were never pushed: nothing to delete there.
            }
        }
        _ = try await raw(["tag", "-d", "--end-of-options"] + names)
    }

    /// One `git push -- <remote> refs/tags/a refs/tags/b …`.
    func pushTags(_ names: [String]) async throws {
        guard !names.isEmpty else { return }
        let remote = try await defaultRemote(for: nil)
        _ = try await raw(["push", "--", remote] + names.map { "refs/tags/\($0)" })
    }

    /// Recreates branches deleted together. Restores every one it can, then throws the first failure.
    func restoreBranches(_ branches: [UndoableAction.DeletedBranch]) async throws {
        var firstError: Error?
        for branch in branches {
            do { try await restoreBranch(name: branch.name, at: branch.sha) } catch { firstError = firstError ?? error }
        }
        if let firstError { throw firstError }
    }

    /// Local branches whose tip is reachable from `target`, so `git branch -d` deletes them without losing commits.
    func mergedLocalBranches(into target: String = "HEAD") async throws -> Set<String> {
        let out = try await raw(["branch", "--format=%(refname:short)", "--merged", target])
        return Set(out.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty })
    }

    /// Branches that a merged-branch clean-up must never offer: the usual long-lived names plus whatever each
    /// remote's HEAD points at. On a feature branch, `main` is "merged into HEAD" too.
    func protectedBranchNames() async -> Set<String> {
        var names = Self.conventionalLongLivedBranches
        let knownRemotes = (try? await remotes()) ?? []
        let out = (try? await raw(["for-each-ref", "--format=%(symref:short)", "refs/remotes"])) ?? ""
        for target in out.split(separator: "\n") {
            if let split = Self.splitRemoteBranch(String(target), knownRemotes: knownRemotes) {
                names.insert(split.branch)
            }
        }
        return names
    }

    static let conventionalLongLivedBranches: Set<String> = ["main", "master", "develop", "development", "trunk"]

    // MARK: - Helpers

    static func stashIndex(_ ref: String) -> Int? {
        guard let open = ref.firstIndex(of: "{"), let close = ref.lastIndex(of: "}"), open < close else { return nil }
        return Int(ref[ref.index(after: open)..<close])
    }

    static func stashDropOrder(_ stashes: [Stash]) -> [Stash] {
        stashes.sorted { (stashIndex($0.ref) ?? .max) > (stashIndex($1.ref) ?? .max) }
    }

    /// `["origin/a", "origin/b/c", "fork/a"]` → `[("fork", ["a"]), ("origin", ["a", "b/c"])]`.
    static func groupByRemote(_ remoteBranches: [String], knownRemotes: [String] = []) -> [(remote: String, branches: [String])] {
        var groups: [String: [String]] = [:]
        for name in remoteBranches {
            guard let split = splitRemoteBranch(name, knownRemotes: knownRemotes) else { continue }
            groups[split.remote, default: []].append(split.branch)
        }
        return groups.keys.sorted().map { ($0, groups[$0] ?? []) }
    }

    static func onlyMissingRemoteRefs(_ stderr: String) -> Bool {
        let errors = stderr.split(separator: "\n").filter { $0.contains("error:") && !$0.contains("failed to push some refs") }
        return !errors.isEmpty && errors.allSatisfy { $0.contains("remote ref does not exist") }
    }

    static func batchMessage(_ error: Error) -> String {
        let text = (error as? GitError)?.stderr ?? error.localizedDescription
        let line = text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("hint:") } ?? text
        return line.hasPrefix("error: ") ? String(line.dropFirst(7)) : line
    }
}
