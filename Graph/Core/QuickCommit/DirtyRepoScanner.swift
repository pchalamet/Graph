import Foundation

/// Lightweight snapshot of a repository's working-tree dirtiness for Quick Commit and Menu Bar.
struct DirtyRepoSummary: Identifiable, Hashable, Sendable {
    var id: String { canonicalPath }
    let canonicalPath: String
    let url: URL
    let name: String
    let branch: String?
    let stagedCount: Int
    let unstagedCount: Int
    let conflictedCount: Int
    let ahead: Int
    let behind: Int
    /// Unique changed paths across staged, unstaged, and conflicted lists.
    let changedFileCount: Int
    /// Most recent modification timestamp observed among changed files (or git index).
    let lastModified: Date

    var isDirty: Bool { changedFileCount > 0 }
    var hasConflicts: Bool { conflictedCount > 0 }
    var hasRemoteDelta: Bool { ahead > 0 || behind > 0 }
}

/// Scans candidate repositories concurrently to find dirty working trees and rank the most recently
/// edited repository first (matching the repo an external agent or editor just touched).
enum DirtyRepoScanner {
    private static let maxSampledFilesForMTime = 30

    static func scan(candidates: [URL], maxConcurrent: Int = 4) async -> [DirtyRepoSummary] {
        let unique = deduplicate(candidates)
        guard !unique.isEmpty else { return [] }

        let limit = max(1, maxConcurrent)
        var indexed: [(index: Int, summary: DirtyRepoSummary)] = []

        await withTaskGroup(of: (Int, DirtyRepoSummary?).self) { group in
            var next = 0
            while next < min(limit, unique.count) {
                let i = next
                let url = unique[i]
                group.addTask { (i, await probe(url: url)) }
                next += 1
            }

            while let (i, summary) = await group.next() {
                if let summary {
                    indexed.append((i, summary))
                }
                if next < unique.count {
                    let nextIdx = next
                    let url = unique[nextIdx]
                    group.addTask { (nextIdx, await probe(url: url)) }
                    next += 1
                }
            }
        }

        // Dirty repositories come first, ordered by most recently modified file; clean repositories follow
        // in their original candidate order (open tabs first, then recents).
        indexed.sort { lhs, rhs in
            if lhs.summary.isDirty != rhs.summary.isDirty {
                return lhs.summary.isDirty
            }
            if lhs.summary.isDirty && lhs.summary.lastModified != rhs.summary.lastModified {
                return lhs.summary.lastModified > rhs.summary.lastModified
            }
            return lhs.index < rhs.index
        }

        return indexed.map(\.summary)
    }

    static func probe(url: URL) async -> DirtyRepoSummary? {
        let standardized = url.standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: standardized.path, isDirectory: &isDir),
              isDir.boolValue else { return nil }

        guard let repo = try? await GitRepository.open(standardized) else { return nil }
        guard let out = try? await repo.raw(["status", "--porcelain=v2", "--branch", "-z", "--untracked-files=all"]) else {
            return nil
        }

        let status = GitRepository.parseStatus(out)
        var uniquePaths = Set<String>()
        for f in status.staged { uniquePaths.insert(f.path) }
        for f in status.unstaged { uniquePaths.insert(f.path) }
        for f in status.conflicted { uniquePaths.insert(f.path) }

        let latest = latestModificationDate(repoRoot: repo.url, status: status, uniquePaths: uniquePaths)
        let canonical = GitRepository.canonicalPath(repo.url.path)

        return DirtyRepoSummary(
            canonicalPath: canonical,
            url: repo.url,
            name: repo.name,
            branch: status.branch,
            stagedCount: status.staged.count,
            unstagedCount: status.unstaged.count,
            conflictedCount: status.conflicted.count,
            ahead: status.ahead,
            behind: status.behind,
            changedFileCount: uniquePaths.count,
            lastModified: latest
        )
    }

    private static func deduplicate(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for url in urls {
            let standardized = url.standardizedFileURL
            let canonical = GitRepository.canonicalPath(standardized.path)
            if seen.insert(canonical).inserted {
                result.append(standardized)
            }
        }
        return result
    }

    private static func latestModificationDate(
        repoRoot: URL,
        status: WorkingTreeStatus,
        uniquePaths: Set<String>
    ) -> Date {
        var newest = Date.distantPast
        let keys: Set<URLResourceKey> = [.contentModificationDateKey]

        // Sample modified/untracked files first.
        for path in uniquePaths.prefix(maxSampledFilesForMTime) {
            let fileURL = repoRoot.appendingPathComponent(path)
            if let date = (try? fileURL.resourceValues(forKeys: keys))?.contentModificationDate, date > newest {
                newest = date
            }
        }

        // Deletions or staged-only edits update `<gitDir>/index` even when the deleted file is gone from disk
        // (supports linked worktrees and submodules whose `.git` entry is a `gitdir:` file).
        let gitDir = GitRepository.fastGitDirectories(for: repoRoot)?.gitDir ?? repoRoot.appendingPathComponent(".git")
        let indexURL = gitDir.appendingPathComponent("index")
        if let indexDate = (try? indexURL.resourceValues(forKeys: keys))?.contentModificationDate,
           (!status.staged.isEmpty || newest == .distantPast),
           indexDate > newest {
            newest = indexDate
        }

        if newest == .distantPast,
           let dirDate = (try? repoRoot.resourceValues(forKeys: keys))?.contentModificationDate {
            newest = dirDate
        }
        return newest
    }
}
