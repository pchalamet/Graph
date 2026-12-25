import XCTest
@testable import Graph

// MARK: - Helpers

/// Throwaway repositories (plus an optional bare remote) for exercising the real git CLI.
final class TempRepo {
    let root: URL
    let dir: URL
    let repo: GitRepository
    let git: GitRunner

    init(initialFiles: [String: String] = ["a.txt": "one\n"], objectFormat: String? = nil) async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("graph-tests-\(UUID().uuidString)")
        dir = root.appendingPathComponent("work")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        git = GitRunner(workingDirectory: dir)
        repo = GitRepository(url: dir)
        try await git.run(["init", "-q", "-b", "main"] + (objectFormat.map { ["--object-format=\($0)"] } ?? []))
        try await git.run(["config", "user.name", "Tester"])
        try await git.run(["config", "user.email", "tester@example.com"])
        try await git.run(["config", "commit.gpgsign", "false"])
        for (name, text) in initialFiles { try write(name, text) }
        if !initialFiles.isEmpty {
            try await git.run(["add", "-A"])
            try await git.run(["commit", "-q", "-m", "initial"])
        }
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    func write(_ name: String, _ text: String) throws {
        let url = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func read(_ name: String) throws -> String {
        try String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8)
    }

    @discardableResult
    func g(_ args: String...) async throws -> String { try await git.run(args) }

    func commitAll(_ message: String) async throws {
        try await g("add", "-A")
        try await g("commit", "-q", "-m", message)
    }

    /// Adds a bare repository as `origin` and pushes `main` to it.
    func addRemote(push: Bool = true) async throws -> GitRunner {
        let bare = root.appendingPathComponent("remote.git")
        try await GitRunner(workingDirectory: root).run(["init", "-q", "--bare", "-b", "main", bare.path])
        try await g("remote", "add", "origin", bare.path)
        if push { try await g("push", "-q", "-u", "origin", "main") }
        return GitRunner(workingDirectory: bare)
    }

    /// A second clone of the remote, for creating divergent history.
    func clone(named name: String) async throws -> TempClone {
        let url = root.appendingPathComponent(name)
        try await GitRunner(workingDirectory: root).run(["clone", "-q", root.appendingPathComponent("remote.git").path, url.path])
        let r = GitRunner(workingDirectory: url)
        try await r.run(["config", "user.name", "Other"])
        try await r.run(["config", "user.email", "other@example.com"])
        try await r.run(["config", "commit.gpgsign", "false"])
        return TempClone(url: url, git: r)
    }
}

struct TempClone {
    let url: URL
    let git: GitRunner
    func write(_ name: String, _ text: String) throws { try text.write(to: url.appendingPathComponent(name), atomically: true, encoding: .utf8) }
}

private func numbered(_ n: Int = 30) -> String { (1...n).map { "line \($0)" }.joined(separator: "\n") + "\n" }

// MARK: - Patch construction (pure)

final class HunkPatchTests: XCTestCase {
    private let sample = """
    diff --git a/f.txt b/f.txt
    index 1111111..2222222 100644
    --- a/f.txt
    +++ b/f.txt
    @@ -2,4 +2,4 @@ func a()
     two
    -three
    +THREE
     four
     five
    @@ -20,3 +20,4 @@
     twenty
    +inserted
     twentyone
     twentytwo
    \\ No newline at end of file

    """

    func testSplitHeaderAndHunks() {
        let p = HunkPatch.split(sample)
        XCTAssertEqual(p.header.count, 4)
        XCTAssertEqual(p.header.first, "diff --git a/f.txt b/f.txt")
        XCTAssertEqual(p.header.last, "+++ b/f.txt")
        XCTAssertEqual(p.hunks.count, 2)
        XCTAssertEqual(p.hunks[0].section, "func a()")
        XCTAssertEqual(p.hunks[0].oldStart, 2)
        XCTAssertEqual(p.hunks[0].lines, [" two", "-three", "+THREE", " four", " five"])
        XCTAssertEqual(p.hunks[1].additions, 1)
        XCTAssertEqual(p.hunks[1].lines.last, "\\ No newline at end of file")
        XCTAssertFalse(p.isBinary)
    }

    func testBodyLinesLookingLikeHeadersStayInTheHunk() {
        let diff = "diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1,2 +1,2 @@\n--- removed\n+++ added\n context\n"
        let p = HunkPatch.split(diff)
        XCTAssertEqual(p.hunks.count, 1)
        XCTAssertEqual(p.hunks[0].lines, ["--- removed", "+++ added", " context"])
    }

    func testForwardPatchOnlyContainsOneHunkWithRecountedHeader() {
        let p = HunkPatch.split(sample)
        let patch = HunkPatch.patch(header: p.header, hunk: p.hunks[1], reverse: false)
        XCTAssertTrue(patch.hasPrefix("diff --git a/f.txt b/f.txt\nindex 1111111..2222222 100644\n--- a/f.txt\n+++ b/f.txt\n"))
        XCTAssertTrue(patch.contains("@@ -20,3 +20,4 @@\n"))
        XCTAssertFalse(patch.contains("THREE"))
        XCTAssertTrue(patch.hasSuffix("\\ No newline at end of file\n"))
    }

    func testStartLineIsDerivedForTheSideNotBeingPatched() {
        // Hunk 2 sits at old 20 / new 20 only by coincidence of the first hunk being balanced; make it differ.
        let h = RawHunk(index: 1, oldStart: 20, oldCount: 3, newStart: 25, newCount: 4, section: "",
                        lines: [" a", "+b", " c", " d"])
        let forward = HunkPatch.patch(header: ["h"], hunk: h, reverse: false)
        XCTAssertTrue(forward.contains("@@ -20,3 +20,4 @@"), forward)
        let reverse = HunkPatch.patch(header: ["h"], hunk: h, reverse: true)
        XCTAssertTrue(reverse.contains("@@ -25,3 +25,4 @@"), reverse)
    }

    func testEmptyRangeCounterparts() {
        XCTAssertEqual(HunkPatch.counterpartStart(of: 5, count: 1, otherCount: 0), 4)   // deletion
        XCTAssertEqual(HunkPatch.counterpartStart(of: 4, count: 0, otherCount: 1), 5)   // insertion
        XCTAssertEqual(HunkPatch.counterpartStart(of: 4, count: 3, otherCount: 4), 4)
    }

    func testFirstChangeAndLocate() {
        let p = HunkPatch.split(sample)
        XCTAssertEqual(p.hunks[0].firstChange.old, 3)
        XCTAssertNil(p.hunks[0].firstChange.new)
        XCTAssertEqual(p.hunks[1].firstChange.new, 21)
        // Same content, shifted start line: still found.
        let moved = RawHunk(index: 0, oldStart: 40, oldCount: 3, newStart: 40, newCount: 4, section: "", lines: p.hunks[1].lines)
        XCTAssertEqual(HunkPatch.locate(p.hunks[1], in: [p.hunks[0], moved])?.oldStart, 40)
        XCTAssertNil(HunkPatch.locate(p.hunks[1], in: [p.hunks[0]]))
    }

    func testAnchorsMapHunksToBlocksInOrder() {
        let spans = [BlockSpan(old: 3...3, new: 3...3), BlockSpan(old: nil, new: 21...21), BlockSpan(old: 30...31, new: nil)]
        let p = HunkPatch.split(sample)
        XCTAssertEqual(HunkPatch.anchors(hunks: p.hunks, spans: spans), [0: 0, 1: 1])
        // No exact match: falls back to the nearest later block.
        let off = [BlockSpan(old: 50...50, new: 50...50)]
        XCTAssertEqual(HunkPatch.anchors(hunks: [p.hunks[0]], spans: off), [0: 0])
    }
}

// MARK: - Hunk staging against real repositories

final class HunkStagingTests: XCTestCase {
    /// 30 lines with three separate changes: replace line 3, insert after line 15, delete line 28.
    private func makeThreeHunks() async throws -> TempRepo {
        let t = try await TempRepo(initialFiles: ["f.txt": numbered()])
        var lines = numbered().split(separator: "\n").map(String.init)
        lines[2] = "line 3 CHANGED"
        lines.insert("inserted after 15", at: 15)
        lines.remove(at: 28)       // originally "line 28" (index shifted by the insert)
        try t.write("f.txt", lines.joined(separator: "\n") + "\n")
        return t
    }

    func testThreeSeparateHunksAreDetected() async throws {
        let t = try await makeThreeHunks()
        let p = try await t.repo.hunkDiff(path: "f.txt", staged: false)
        XCTAssertEqual(p.hunks.count, 3)
        XCTAssertEqual(p.hunks.map(\.additions), [1, 1, 0])
        XCTAssertEqual(p.hunks.map(\.deletions), [1, 0, 1])
    }

    func testStageMiddleHunkOnly() async throws {
        let t = try await makeThreeHunks()
        let p = try await t.repo.hunkDiff(path: "f.txt", staged: false)
        try await t.repo.applyHunk(.stage, path: "f.txt", hunk: p.hunks[1])

        let staged = try await t.repo.hunkDiff(path: "f.txt", staged: true)
        XCTAssertEqual(staged.hunks.count, 1)
        XCTAssertEqual(staged.hunks[0].lines.filter { $0.hasPrefix("+") }, ["+inserted after 15"])
        XCTAssertEqual(staged.hunks[0].deletions, 0)

        let rest = try await t.repo.hunkDiff(path: "f.txt", staged: false)
        XCTAssertEqual(rest.hunks.count, 2)
        // The worktree itself is untouched.
        XCTAssertTrue(try t.read("f.txt").contains("line 3 CHANGED"))
    }

    func testStageLastThenFirstHunkKeepsLineNumbersConsistent() async throws {
        let t = try await makeThreeHunks()
        var p = try await t.repo.hunkDiff(path: "f.txt", staged: false)
        try await t.repo.applyHunk(.stage, path: "f.txt", hunk: p.hunks[2])     // pure deletion, last
        p = try await t.repo.hunkDiff(path: "f.txt", staged: false)
        XCTAssertEqual(p.hunks.count, 2)
        try await t.repo.applyHunk(.stage, path: "f.txt", hunk: p.hunks[0])     // replacement, first
        let staged = try await t.repo.hunkDiff(path: "f.txt", staged: true)
        XCTAssertEqual(staged.hunks.count, 2)
        let cached = try await t.g("show", ":f.txt")
        XCTAssertTrue(cached.contains("line 3 CHANGED"))
        XCTAssertFalse(cached.contains("inserted after 15"))
        XCTAssertFalse(cached.contains("line 28\n"))
    }

    func testStagingEveryHunkEqualsStagingTheFile() async throws {
        let t = try await makeThreeHunks()
        for _ in 0..<3 {
            let p = try await t.repo.hunkDiff(path: "f.txt", staged: false)
            guard let h = p.hunks.first else { break }
            try await t.repo.applyHunk(.stage, path: "f.txt", hunk: h)
        }
        let unstaged = try await t.repo.hunkDiff(path: "f.txt", staged: false)
        XCTAssertTrue(unstaged.hunks.isEmpty)
        let indexed = try await t.g("show", ":f.txt")
        XCTAssertEqual(indexed, try t.read("f.txt"))
    }

    func testUnstageOneOfSeveralStagedHunks() async throws {
        let t = try await makeThreeHunks()
        try await t.g("add", "f.txt")
        var staged = try await t.repo.hunkDiff(path: "f.txt", staged: true)
        XCTAssertEqual(staged.hunks.count, 3)
        try await t.repo.applyHunk(.unstage, path: "f.txt", hunk: staged.hunks[1])
        staged = try await t.repo.hunkDiff(path: "f.txt", staged: true)
        XCTAssertEqual(staged.hunks.count, 2)
        let unstaged = try await t.repo.hunkDiff(path: "f.txt", staged: false)
        XCTAssertEqual(unstaged.hunks.count, 1)
        XCTAssertEqual(unstaged.hunks[0].lines.filter { $0.hasPrefix("+") }, ["+inserted after 15"])
    }

    func testDiscardHunkRevertsOnlyThatHunkInTheWorktree() async throws {
        let t = try await makeThreeHunks()
        let p = try await t.repo.hunkDiff(path: "f.txt", staged: false)
        try await t.repo.applyHunk(.discard, path: "f.txt", hunk: p.hunks[0])
        let text = try t.read("f.txt")
        XCTAssertFalse(text.contains("CHANGED"))
        XCTAssertTrue(text.contains("line 3\n"))
        XCTAssertTrue(text.contains("inserted after 15"))
        let rest = try await t.repo.hunkDiff(path: "f.txt", staged: false)
        XCTAssertEqual(rest.hunks.count, 2)
        // Index was never touched.
        let cachedStat = try await t.g("diff", "--cached", "--stat")
        XCTAssertTrue(cachedStat.isEmpty)
    }

    func testDiscardDoesNotTouchStagedHunks() async throws {
        let t = try await makeThreeHunks()
        var p = try await t.repo.hunkDiff(path: "f.txt", staged: false)
        try await t.repo.applyHunk(.stage, path: "f.txt", hunk: p.hunks[0])
        p = try await t.repo.hunkDiff(path: "f.txt", staged: false)
        try await t.repo.applyHunk(.discard, path: "f.txt", hunk: p.hunks[0])      // the insert
        XCTAssertTrue(try t.read("f.txt").contains("line 3 CHANGED"))              // staged change survives on disk
        XCTAssertFalse(try t.read("f.txt").contains("inserted after 15"))
        let staged = try await t.repo.hunkDiff(path: "f.txt", staged: true)
        XCTAssertEqual(staged.hunks.count, 1)
    }

    func testHunkWithoutTrailingNewlineAtEndOfFile() async throws {
        let t = try await TempRepo(initialFiles: ["n.txt": "a\nb\nc"])
        try t.write("n.txt", "a\nb\nc changed")
        let p = try await t.repo.hunkDiff(path: "n.txt", staged: false)
        XCTAssertEqual(p.hunks.count, 1)
        XCTAssertTrue(p.hunks[0].lines.contains("\\ No newline at end of file"))
        try await t.repo.applyHunk(.stage, path: "n.txt", hunk: p.hunks[0])
        let idx = try await t.g("show", ":n.txt")
        XCTAssertEqual(idx, "a\nb\nc changed")
    }

    func testCRLFFileRoundTrips() async throws {
        let t = try await TempRepo(initialFiles: [:])
        try await t.g("config", "core.autocrlf", "false")
        try Data("a\r\nb\r\nc\r\n".utf8).write(to: t.dir.appendingPathComponent("w.txt"))
        try await t.commitAll("crlf")
        try Data("a\r\nB\r\nc\r\n".utf8).write(to: t.dir.appendingPathComponent("w.txt"))
        let p = try await t.repo.hunkDiff(path: "w.txt", staged: false)
        try await t.repo.applyHunk(.stage, path: "w.txt", hunk: p.hunks[0])
        let status = try await t.g("status", "--porcelain")
        XCTAssertEqual(status.trimmingCharacters(in: .whitespacesAndNewlines), "M  w.txt")
    }

    func testNonUTF8BytesSurviveStaging() async throws {
        let t = try await TempRepo(initialFiles: [:])
        var base = Data("keep\n".utf8); base.append(contentsOf: [0xE9, 0x0A])        // "é" in Latin-1
        try base.write(to: t.dir.appendingPathComponent("l.txt"))
        try await t.commitAll("latin1")
        var changed = Data("keep\nnew\n".utf8); changed.append(contentsOf: [0xE9, 0x0A])
        try changed.write(to: t.dir.appendingPathComponent("l.txt"))
        let p = try await t.repo.hunkDiff(path: "l.txt", staged: false)
        try await t.repo.applyHunk(.stage, path: "l.txt", hunk: p.hunks[0])
        let cached = try await t.git.runData(["show", ":l.txt"])
        XCTAssertEqual(cached, changed)
    }

    func testNewStagedFileCanBeUnstagedAndDeletedFileHunkStaged() async throws {
        let t = try await TempRepo(initialFiles: ["old.txt": "x\ny\n"])
        try t.write("new.txt", "hello\n")
        try await t.g("add", "new.txt")
        let staged = try await t.repo.hunkDiff(path: "new.txt", staged: true)
        XCTAssertEqual(staged.hunks.count, 1)
        try await t.repo.applyHunk(.unstage, path: "new.txt", hunk: staged.hunks[0])
        let cachedNames = try await t.g("diff", "--cached", "--name-only")
        XCTAssertTrue(cachedNames.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: t.dir.appendingPathComponent("new.txt").path))

        try FileManager.default.removeItem(at: t.dir.appendingPathComponent("old.txt"))
        let del = try await t.repo.hunkDiff(path: "old.txt", staged: false)
        XCTAssertEqual(del.hunks.count, 1)
        try await t.repo.applyHunk(.stage, path: "old.txt", hunk: del.hunks[0])
        let nameStatus = try await t.g("diff", "--cached", "--name-status")
        XCTAssertEqual(nameStatus.trimmingCharacters(in: .whitespacesAndNewlines), "D\told.txt")
    }

    func testUntrackedFileReportsNoHunks() async throws {
        let t = try await TempRepo()
        try t.write("fresh.txt", "x\n")
        let p = try await t.repo.hunkDiff(path: "fresh.txt", staged: false)
        XCTAssertTrue(p.isUntracked)
        XCTAssertTrue(p.hunks.isEmpty)
        try await t.repo.stage(["fresh.txt"])      // the UI stages the whole file in this case
        let names = try await t.g("diff", "--cached", "--name-only")
        XCTAssertTrue(names.contains("fresh.txt"))
    }

    func testStaleHunkIsRejectedInsteadOfPatchedBlindly() async throws {
        let t = try await makeThreeHunks()
        let p = try await t.repo.hunkDiff(path: "f.txt", staged: false)
        // The file changes after the diff was displayed.
        try t.write("f.txt", numbered())
        do {
            try await t.repo.applyHunk(.stage, path: "f.txt", hunk: p.hunks[0])
            XCTFail("expected failure")
        } catch let e as GitError {
            XCTAssertTrue(e.localizedDescription.contains("no longer matches"))
        }
        let cachedNames = try await t.g("diff", "--cached", "--name-only")
        XCTAssertTrue(cachedNames.isEmpty)
    }

    func testSpacesAndUnicodeInPath() async throws {
        let t = try await TempRepo(initialFiles: ["my dir/héllo world.txt": numbered(14)])
        var lines = numbered(14).split(separator: "\n").map(String.init)
        lines[1] = "two!"; lines[12] = "thirteen!"
        try t.write("my dir/héllo world.txt", lines.joined(separator: "\n") + "\n")
        // Ten unchanged lines between the edits: separate hunks with -U3.
        let p = try await t.repo.hunkDiff(path: "my dir/héllo world.txt", staged: false)
        XCTAssertEqual(p.hunks.count, 2)
        try await t.repo.applyHunk(.stage, path: "my dir/héllo world.txt", hunk: p.hunks[1])
        let cached = try await t.g("diff", "--cached", "-U0")
        XCTAssertTrue(cached.contains("+thirteen!"))
        XCTAssertFalse(cached.contains("two!"))
    }

    func testWorksInRepositoryWithoutCommits() async throws {
        let t = try await TempRepo(initialFiles: [:])
        try t.write("first.txt", "a\nb\n")
        try await t.g("add", "first.txt")
        let staged = try await t.repo.hunkDiff(path: "first.txt", staged: true)
        XCTAssertEqual(staged.hunks.count, 1)
        try await t.repo.applyHunk(.unstage, path: "first.txt", hunk: staged.hunks[0])
        let files = try await t.g("ls-files")
        XCTAssertTrue(files.isEmpty)
    }
}

// MARK: - Remote operations (bare repository as origin)

final class GitRemoteTests: XCTestCase {
    func testPushPublishesBranchWithoutUpstreamAndSetsTracking() async throws {
        let t = try await TempRepo()
        let remote = try await t.addRemote(push: false)
        let before = try await t.repo.upstream(of: "main")
        XCTAssertNil(before)
        let newUpstream = try await t.repo.push()
        XCTAssertEqual(newUpstream, "origin/main")
        let after = try await t.repo.upstream(of: "main")
        XCTAssertEqual(after, "origin/main")
        let remoteHead = try await remote.run(["rev-parse", "main"])
        let localHead = try await t.g("rev-parse", "main")
        XCTAssertEqual(remoteHead, localHead)

        // With an upstream, push is a plain push and reports nothing new.
        try t.write("a.txt", "two\n")
        try await t.commitAll("second")
        let again = try await t.repo.push()
        XCTAssertNil(again)
    }

    func testPushWithNoRemoteExplainsWhy() async throws {
        let t = try await TempRepo()
        do {
            try await t.repo.push()
            XCTFail("expected failure")
        } catch let e as GitError {
            XCTAssertEqual(e.failure, .noRemote)
            XCTAssertTrue(e.localizedDescription.contains("No usable remote"))
        }
    }

    func testPushOnDetachedHeadIsRefused() async throws {
        let t = try await TempRepo()
        _ = try await t.addRemote()
        try await t.g("checkout", "-q", "--detach")
        do { try await t.repo.push(); XCTFail("expected failure") }
        catch let e as GitError { XCTAssertTrue(e.localizedDescription.contains("detached")) }
    }

    func testNonFastForwardPushIsClassifiedWithPullSuggestion() async throws {
        let t = try await TempRepo()
        _ = try await t.addRemote()
        let other = try await t.clone(named: "other")
        try other.write("b.txt", "from other\n")
        try await other.git.run(["add", "-A"])
        try await other.git.run(["commit", "-q", "-m", "other work"])
        try await other.git.run(["push", "-q"])

        try t.write("a.txt", "local change\n")
        try await t.commitAll("local work")
        do {
            try await t.repo.push()
            XCTFail("expected rejection")
        } catch let e as GitError {
            XCTAssertEqual(e.failure, .nonFastForward)
            XCTAssertTrue(e.localizedDescription.contains("Pull first"))
        }
    }

    func testForceWithLeaseIsRefusedWhenStaleThenAllowedAfterFetch() async throws {
        let t = try await TempRepo()
        let remote = try await t.addRemote()
        let other = try await t.clone(named: "other")
        try other.write("b.txt", "from other\n")
        try await other.git.run(["add", "-A"])
        try await other.git.run(["commit", "-q", "-m", "other work"])
        try await other.git.run(["push", "-q"])

        try await t.g("commit", "-q", "--amend", "-m", "rewritten initial")
        do {
            try await t.repo.push(forceWithLease: true)
            XCTFail("lease should be stale")
        } catch let e as GitError {
            XCTAssertEqual(e.failure, .staleLease, e.rawMessage)
            XCTAssertTrue(e.localizedDescription.contains("Fetch"))
        }
        try await t.repo.fetch()
        try await t.repo.push(forceWithLease: true)
        let remoteHead = try await remote.run(["rev-parse", "main"])
        let localHead = try await t.g("rev-parse", "main")
        XCTAssertEqual(remoteHead, localHead)
    }

    func testPullModes() async throws {
        let t = try await TempRepo()
        _ = try await t.addRemote()
        let other = try await t.clone(named: "other")
        try other.write("b.txt", "remote file\n")
        try await other.git.run(["add", "-A"])
        try await other.git.run(["commit", "-q", "-m", "remote commit"])
        try await other.git.run(["push", "-q"])
        try t.write("c.txt", "local file\n")
        try await t.commitAll("local commit")
        try await t.repo.fetch()

        // Diverged: fast-forward only must refuse.
        do { try await t.repo.pull(mode: .fastForwardOnly); XCTFail("expected refusal") } catch is GitError {}
        let ref = try await t.g("rev-list", "--count", "HEAD..origin/main")
        XCTAssertEqual(ref.trimmingCharacters(in: .whitespacesAndNewlines), "1")

        // Rebase keeps history linear.
        try await t.repo.pull(mode: .rebase)
        let merges = try await t.g("rev-list", "--merges", "--count", "HEAD")
        XCTAssertEqual(merges.trimmingCharacters(in: .whitespacesAndNewlines), "0")
        XCTAssertTrue(FileManager.default.fileExists(atPath: t.dir.appendingPathComponent("b.txt").path))
        let log = try await t.g("log", "--format=%s")
        XCTAssertEqual(log.split(separator: "\n").first, "local commit")
    }

    func testPullMergeCreatesMergeCommitWithoutOpeningAnEditor() async throws {
        let t = try await TempRepo()
        _ = try await t.addRemote()
        let other = try await t.clone(named: "other")
        try other.write("b.txt", "remote file\n")
        try await other.git.run(["add", "-A"])
        try await other.git.run(["commit", "-q", "-m", "remote commit"])
        try await other.git.run(["push", "-q"])
        try t.write("c.txt", "local file\n")
        try await t.commitAll("local commit")
        try await t.repo.fetch()
        try await t.repo.pull(mode: .merge)
        let merges = try await t.g("rev-list", "--merges", "--count", "HEAD")
        XCTAssertEqual(merges.trimmingCharacters(in: .whitespacesAndNewlines), "1")
    }

    func testPullFastForward() async throws {
        let t = try await TempRepo()
        _ = try await t.addRemote()
        let other = try await t.clone(named: "other")
        try other.write("b.txt", "remote file\n")
        try await other.git.run(["add", "-A"])
        try await other.git.run(["commit", "-q", "-m", "remote commit"])
        try await other.git.run(["push", "-q"])
        try await t.repo.pull(mode: .fastForwardOnly)
        XCTAssertTrue(FileManager.default.fileExists(atPath: t.dir.appendingPathComponent("b.txt").path))
    }

    func testDeleteRemoteBranch() async throws {
        let t = try await TempRepo()
        let remote = try await t.addRemote()
        try await t.g("checkout", "-q", "-b", "feature/x")
        try await t.g("push", "-q", "-u", "origin", "feature/x")
        var heads = try await remote.run(["branch", "--list"])
        XCTAssertTrue(heads.contains("feature/x"))
        try await t.repo.deleteRemoteBranch("origin/feature/x")
        heads = try await remote.run(["branch", "--list"])
        XCTAssertFalse(heads.contains("feature/x"))
        let tracking = try await t.g("branch", "-r")
        XCTAssertFalse(tracking.contains("feature/x"))
    }

    func testPushAndDeleteTagLocallyAndRemotely() async throws {
        let t = try await TempRepo()
        let remote = try await t.addRemote()
        let head = try await t.repo.headSHA()!
        try await t.repo.createTag("v1", at: head)
        try await t.repo.pushTag("v1")
        var tags = try await remote.run(["tag", "--list"])
        XCTAssertTrue(tags.contains("v1"))

        try await t.repo.deleteTag("v1", alsoRemote: true)
        tags = try await remote.run(["tag", "--list"])
        XCTAssertFalse(tags.contains("v1"))
        let local = try await t.g("tag", "--list")
        XCTAssertFalse(local.contains("v1"))

        // A tag that was never pushed can still be deleted "everywhere".
        try await t.repo.createTag("v2", at: head)
        try await t.repo.deleteTag("v2", alsoRemote: true)
        let local2 = try await t.g("tag", "--list")
        XCTAssertFalse(local2.contains("v2"))
    }

    func testUndoLastCommitAndPublishedDetection() async throws {
        let t = try await TempRepo()
        _ = try await t.addRemote()
        let published = try await t.repo.isHeadPublished()
        XCTAssertTrue(published)

        try t.write("a.txt", "two\n")
        try await t.commitAll("second commit\n\nwith a body")
        let publishedAfterNewCommit = try await t.repo.isHeadPublished()
        XCTAssertFalse(publishedAfterNewCommit)

        let message = try await t.repo.undoLastCommit()
        XCTAssertEqual(message, "second commit\n\nwith a body")
        let log = try await t.g("log", "--format=%s")
        XCTAssertEqual(log.trimmingCharacters(in: .whitespacesAndNewlines), "initial")
        let staged = try await t.g("diff", "--cached", "--name-only")
        XCTAssertEqual(staged.trimmingCharacters(in: .whitespacesAndNewlines), "a.txt")
        XCTAssertEqual(try t.read("a.txt"), "two\n")
    }

    func testUndoRootCommitKeepsIndex() async throws {
        let t = try await TempRepo()
        let message = try await t.repo.undoLastCommit()
        XCTAssertEqual(message, "initial")
        let head = try await t.repo.headSHA()
        XCTAssertNil(head)
        let staged = try await t.g("diff", "--cached", "--name-only")
        XCTAssertEqual(staged.trimmingCharacters(in: .whitespacesAndNewlines), "a.txt")
        do { _ = try await t.repo.undoLastCommit(); XCTFail("nothing to undo") } catch is GitError {}
    }

    func testRenameBranchAndRebaseOnto() async throws {
        let t = try await TempRepo()
        try await t.g("checkout", "-q", "-b", "topic")
        try t.write("topic.txt", "t\n")
        try await t.commitAll("topic work")
        try await t.g("checkout", "-q", "main")
        try t.write("main.txt", "m\n")
        try await t.commitAll("main work")
        try await t.g("checkout", "-q", "topic")
        try await t.repo.rebase(onto: "main")
        let log = try await t.g("log", "--format=%s")
        XCTAssertEqual(log.split(separator: "\n").map(String.init), ["topic work", "main work", "initial"])

        try await t.repo.renameBranch("topic", to: "feature")
        let branch = try await t.repo.currentBranch()
        XCTAssertEqual(branch, "feature")
    }

    func testCheckoutDetached() async throws {
        let t = try await TempRepo()
        let first = try await t.repo.headSHA()!
        try t.write("a.txt", "two\n")
        try await t.commitAll("second")
        try await t.repo.checkoutDetached(first)
        let branch = try await t.repo.currentBranch()
        XCTAssertNil(branch)
        let head = try await t.repo.headSHA()
        XCTAssertEqual(head, first)
    }

    func testErrorClassification() {
        func f(_ s: String) -> GitError.Failure { GitError(command: "x", status: 1, stderr: s).failure }
        XCTAssertEqual(f("fatal: could not read Username for 'https://github.com': terminal prompts disabled"), .signInRequired)
        XCTAssertEqual(f("git@github.com: Permission denied (publickey).\nfatal: Could not read from remote repository."), .sshKeyRejected)
        XCTAssertEqual(f("remote: Invalid username or password.\nfatal: Authentication failed for 'https://x/y.git/'"), .authentication)
        XCTAssertEqual(f("fatal: unable to access 'https://x/y.git/': The requested URL returned error: 403"), .accessDenied)
        XCTAssertEqual(f(" ! [rejected]        main -> main (fetch first)\nerror: failed to push some refs"), .nonFastForward)
        XCTAssertEqual(f(" ! [rejected]        main -> main (non-fast-forward)"), .nonFastForward)
        XCTAssertEqual(f(" ! [rejected]        main -> main (stale info)"), .staleLease)
        XCTAssertEqual(f(" ! [remote rejected] main -> main (pre-receive hook declined)\nerror: failed to push some refs"), .other)
        XCTAssertEqual(f("There is no tracking information for the current branch."), .noUpstream)
        XCTAssertEqual(f("fatal: unable to access 'https://x/': Could not resolve host: x"), .network)
        XCTAssertEqual(f("error: Your local changes to the following files would be overwritten by checkout:\n\ta.txt"), .localChangesOverwritten)
        XCTAssertEqual(f("something odd"), .other)
    }
}

// MARK: - Checkout with local changes (store level)

@MainActor
final class CheckoutStoreTests: XCTestCase {
    private func makeDirtyConflict() async throws -> TempRepo {
        let t = try await TempRepo()
        try await t.g("checkout", "-q", "-b", "other")
        try t.write("a.txt", "other branch\n")
        try await t.commitAll("other change")
        try await t.g("checkout", "-q", "main")
        try t.write("a.txt", "uncommitted on main\n")
        return t
    }

    func testBlockedCheckoutAsksToStashAndStashAndCheckoutSucceeds() async throws {
        let t = try await makeDirtyConflict()
        let store = RepositoryStore(repo: t.repo)
        await store.checkout(.local("other"))
        XCTAssertEqual(store.pendingStashCheckout, .local("other"))
        let branchBefore = try await t.repo.currentBranch()
        XCTAssertEqual(branchBefore, "main")
        XCTAssertEqual(try t.read("a.txt"), "uncommitted on main\n")

        await store.stashAndCheckout(.local("other"))
        XCTAssertNil(store.pendingStashCheckout)
        let branchAfter = try await t.repo.currentBranch()
        XCTAssertEqual(branchAfter, "other")
        XCTAssertEqual(try t.read("a.txt"), "other branch\n")
        let stashes = try await t.repo.stashes()
        XCTAssertEqual(stashes.count, 1)
        XCTAssertTrue(stashes[0].message.contains("Auto-stash before checkout of other"))
    }

    func testCancelledCheckoutLeavesEverythingAlone() async throws {
        let t = try await makeDirtyConflict()
        let store = RepositoryStore(repo: t.repo)
        await store.checkout(.local("other"))
        store.pendingStashCheckout = nil            // user pressed Cancel
        let branch = try await t.repo.currentBranch()
        XCTAssertEqual(branch, "main")
        let stashes = try await t.repo.stashes()
        XCTAssertTrue(stashes.isEmpty)
    }

    func testPlainCheckoutOfCleanTreeJustWorks() async throws {
        let t = try await TempRepo()
        try await t.g("branch", "other")
        let store = RepositoryStore(repo: t.repo)
        await store.checkout(.local("other"))
        XCTAssertNil(store.pendingStashCheckout)
        XCTAssertEqual(store.toast?.kind, .success)
        let branch = try await t.repo.currentBranch()
        XCTAssertEqual(branch, "other")
    }

    func testUndoLastCommitWarnsWhenPublishedAndRestoresMessage() async throws {
        let t = try await TempRepo()
        _ = try await t.addRemote()
        let store = RepositoryStore(repo: t.repo)
        await store.reload()
        await store.undoLastCommit()
        XCTAssertTrue(store.confirmUndoPublishedCommit)          // pushed → warn, do nothing yet
        let stillThere = try await t.repo.headSHA()
        XCTAssertNotNil(stillThere)
        await store.undoLastCommit(confirmed: true)
        XCTAssertEqual(store.restoredCommitMessage, "initial")
    }

    func testStoreSurfacesConflictStopAsInfoNotError() async throws {
        let t = try await TempRepo()
        try await t.g("checkout", "-q", "-b", "topic")
        try t.write("a.txt", "topic\n")
        try await t.commitAll("topic")
        try await t.g("checkout", "-q", "main")
        try t.write("a.txt", "main\n")
        try await t.commitAll("main")
        let store = RepositoryStore(repo: t.repo)
        await store.perform("Merging…") { try await $0.merge("topic") }
        XCTAssertEqual(store.status.operation, .merge)
        XCTAssertEqual(store.toast?.kind, .info)
        await store.advanceOperation(.abort)
        XCTAssertNil(store.status.operation)
    }
}

// MARK: - Operations in progress

final class OperationStateTests: XCTestCase {
    /// `topic` and `main` both edit a.txt; HEAD ends on main.
    private func makeConflict() async throws -> TempRepo {
        let t = try await TempRepo()
        try await t.g("checkout", "-q", "-b", "topic")
        try t.write("a.txt", "topic\n")
        try await t.commitAll("topic edit")
        try await t.g("checkout", "-q", "main")
        try t.write("a.txt", "main\n")
        try await t.commitAll("main edit")
        return t
    }

    func testNoOperationInCleanRepo() async throws {
        let t = try await TempRepo()
        let op = try await t.repo.currentOperation()
        XCTAssertNil(op)
    }

    func testMergeContinue() async throws {
        let t = try await makeConflict()
        do { try await t.repo.merge("topic"); XCTFail("expected conflict") } catch is GitError {}
        let op = try await t.repo.currentOperation()
        XCTAssertEqual(op, .merge)
        let status = try await t.repo.status()
        XCTAssertEqual(status.operation, .merge)
        XCTAssertTrue(status.mergeInProgress)
        XCTAssertEqual(status.conflicted.map(\.path), ["a.txt"])

        try await t.repo.resolveConflict(path: "a.txt", content: "resolved\n")
        try await t.repo.continueOperation(.merge)
        let after = try await t.repo.currentOperation()
        XCTAssertNil(after)
        let parents = try await t.g("rev-list", "--parents", "-n", "1", "HEAD")
        XCTAssertEqual(parents.split(separator: " ").count, 3)
    }

    func testMergeAbort() async throws {
        let t = try await makeConflict()
        do { try await t.repo.merge("topic") } catch is GitError {}
        try await t.repo.abortOperation(.merge)
        let after = try await t.repo.currentOperation()
        XCTAssertNil(after)
        XCTAssertEqual(try t.read("a.txt"), "main\n")
    }

    func testRebaseSkipContinueAbort() async throws {
        let t = try await makeConflict()
        try await t.g("checkout", "-q", "topic")
        do { try await t.repo.rebase(onto: "main"); XCTFail("expected conflict") } catch is GitError {}
        var op = try await t.repo.currentOperation()
        XCTAssertEqual(op, .rebase)
        let status = try await t.repo.status()
        XCTAssertTrue(status.rebaseInProgress)
        XCTAssertFalse(status.mergeInProgress)

        // Abort restores the branch.
        try await t.repo.abortOperation(.rebase)
        op = try await t.repo.currentOperation()
        XCTAssertNil(op)
        XCTAssertEqual(try t.read("a.txt"), "topic\n")

        // Skip drops the conflicting commit.
        do { try await t.repo.rebase(onto: "main") } catch is GitError {}
        try await t.repo.skipOperation(.rebase)
        op = try await t.repo.currentOperation()
        XCTAssertNil(op)
        XCTAssertEqual(try t.read("a.txt"), "main\n")

        // Resolve + continue (GIT_EDITOR=true semantics: no editor is spawned).
        try await t.g("reset", "-q", "--hard", "topic@{1}")
        do { try await t.repo.rebase(onto: "main") } catch is GitError {}
        try await t.repo.resolveConflict(path: "a.txt", content: "both\n")
        try await t.repo.continueOperation(.rebase)
        op = try await t.repo.currentOperation()
        XCTAssertNil(op)
        XCTAssertEqual(try t.read("a.txt"), "both\n")
        let subject = try await t.g("log", "-1", "--format=%s")
        XCTAssertEqual(subject.trimmingCharacters(in: .whitespacesAndNewlines), "topic edit")
    }

    func testCherryPickContinueSkipAbort() async throws {
        let t = try await makeConflict()
        let pick = try await t.g("rev-parse", "topic").trimmingCharacters(in: .whitespacesAndNewlines)
        do { try await t.repo.cherryPick(pick); XCTFail("expected conflict") } catch is GitError {}
        var op = try await t.repo.currentOperation()
        XCTAssertEqual(op, .cherryPick)

        try await t.repo.abortOperation(.cherryPick)
        op = try await t.repo.currentOperation()
        XCTAssertNil(op)

        do { try await t.repo.cherryPick(pick) } catch is GitError {}
        try await t.repo.skipOperation(.cherryPick)
        op = try await t.repo.currentOperation()
        XCTAssertNil(op)

        do { try await t.repo.cherryPick(pick) } catch is GitError {}
        try await t.repo.resolveConflict(path: "a.txt", content: "picked\n")
        try await t.repo.continueOperation(.cherryPick)
        op = try await t.repo.currentOperation()
        XCTAssertNil(op)
        let subject = try await t.g("log", "-1", "--format=%s")
        XCTAssertEqual(subject.trimmingCharacters(in: .whitespacesAndNewlines), "topic edit")
    }

    func testRevertContinueAndAbort() async throws {
        let t = try await TempRepo()
        let base = try await t.repo.headSHA()!
        try t.write("a.txt", "two\n")
        try await t.commitAll("two")
        let two = try await t.repo.headSHA()!
        try t.write("a.txt", "three\n")
        try await t.commitAll("three")
        _ = base
        do { try await t.repo.revert(two); XCTFail("expected conflict") } catch is GitError {}
        var op = try await t.repo.currentOperation()
        XCTAssertEqual(op, .revert)
        try await t.repo.abortOperation(.revert)
        op = try await t.repo.currentOperation()
        XCTAssertNil(op)

        do { try await t.repo.revert(two) } catch is GitError {}
        try await t.repo.resolveConflict(path: "a.txt", content: "reverted\n")
        try await t.repo.continueOperation(.revert)
        op = try await t.repo.currentOperation()
        XCTAssertNil(op)
        let subject = try await t.g("log", "-1", "--format=%s")
        XCTAssertTrue(subject.hasPrefix("Revert"))
    }

    func testDetectionWorksInLinkedWorktree() async throws {
        let t = try await makeConflict()
        let wt = t.root.appendingPathComponent("linked")
        try await t.g("worktree", "add", "-q", wt.path, "topic")
        let linked = GitRepository(url: wt)
        try await GitRunner(workingDirectory: wt).run(["config", "user.email", "t@example.com"])
        let none = try await linked.currentOperation()
        XCTAssertNil(none)
        do { try await linked.merge("main"); XCTFail("expected conflict") } catch is GitError {}
        let op = try await linked.currentOperation()
        XCTAssertEqual(op, .merge)
        let mainOp = try await t.repo.currentOperation()
        XCTAssertNil(mainOp)      // the primary worktree is unaffected
        try await linked.abortOperation(.merge)
        let after = try await linked.currentOperation()
        XCTAssertNil(after)
    }

    func testOperationMetadata() {
        XCTAssertTrue(RepoOperation.rebase.canSkip)
        XCTAssertFalse(RepoOperation.merge.canSkip)
        XCTAssertEqual(RepoOperation.cherryPick.command, "cherry-pick")
    }
}

// MARK: - Diff view anchoring (document blocks <-> git hunks)

final class HunkAnchoringTests: XCTestCase {
    private func document(_ t: TempRepo, _ source: DiffSource) async throws -> DiffDocument {
        let (a, b) = await DiffLoader.sides(for: source, repo: t.repo)
        guard case .document(let doc, _, _) = await DiffLoader.load(repo: t.repo, a: a, b: b, ignoreWhitespace: false) else {
            throw XCTSkip("no document")
        }
        return doc
    }

    func testEachSeparateHunkGetsItsOwnBlockInOrder() async throws {
        let t = try await TempRepo(initialFiles: ["f.txt": numbered()])
        var lines = numbered().split(separator: "\n").map(String.init)
        lines[2] = "changed"; lines.insert("inserted", at: 15); lines.remove(at: 28)
        try t.write("f.txt", lines.joined(separator: "\n") + "\n")
        let doc = try await document(t, .workingTree(path: "f.txt"))
        XCTAssertEqual(doc.blocks.count, 3)
        let entries = await DiffLoader.hunkEntries(source: .workingTree(path: "f.txt"), repo: t.repo, document: doc)
        XCTAssertEqual(entries.keys.sorted(), [0, 1, 2])
        XCTAssertEqual(entries.keys.sorted().map { entries[$0]!.hunk!.index }, [0, 1, 2])
        // Block 1 is the pure insertion.
        XCTAssertEqual(doc.blocks[1].kind, .added)
        XCTAssertEqual(entries[1]!.hunk!.additions, 1)
        XCTAssertEqual(entries[2]!.hunk!.deletions, 1)
    }

    func testNearbyBlocksShareOneHunkAnchoredAtTheFirst() async throws {
        let t = try await TempRepo(initialFiles: ["f.txt": numbered(20)])
        var lines = numbered(20).split(separator: "\n").map(String.init)
        lines[4] = "five!"; lines[8] = "nine!"          // 3 unchanged lines between: one git hunk, two blocks
        try t.write("f.txt", lines.joined(separator: "\n") + "\n")
        let doc = try await document(t, .workingTree(path: "f.txt"))
        XCTAssertEqual(doc.blocks.count, 2)
        let entries = await DiffLoader.hunkEntries(source: .workingTree(path: "f.txt"), repo: t.repo, document: doc)
        XCTAssertEqual(entries.count, 1)
        XCTAssertNotNil(entries[0])
        XCTAssertEqual(entries[0]?.hunk?.additions, 2)
    }

    func testStagedSourceAndUntrackedFile() async throws {
        let t = try await TempRepo(initialFiles: ["f.txt": numbered(10)])
        var lines = numbered(10).split(separator: "\n").map(String.init)
        lines[1] = "two!"
        try t.write("f.txt", lines.joined(separator: "\n") + "\n")
        try await t.g("add", "f.txt")
        let stagedDoc = try await document(t, .staged(path: "f.txt"))
        let staged = await DiffLoader.hunkEntries(source: .staged(path: "f.txt"), repo: t.repo, document: stagedDoc)
        XCTAssertEqual(staged.count, 1)
        XCTAssertEqual(staged[0]?.hunk?.additions, 1)

        try t.write("brand-new.txt", "x\ny\n")
        let newDoc = try await document(t, .workingTree(path: "brand-new.txt"))
        let untracked = await DiffLoader.hunkEntries(source: .workingTree(path: "brand-new.txt"), repo: t.repo, document: newDoc)
        XCTAssertEqual(untracked.count, 1)
        XCTAssertNil(untracked[0]?.hunk)          // whole-file entry
    }

    func testCommitSourcesGetNoButtons() async throws {
        let t = try await TempRepo()
        let head = try await t.repo.headSHA()!
        let doc = try await document(t, .commit(sha: head, path: "a.txt"))
        let entries = await DiffLoader.hunkEntries(source: .commit(sha: head, path: "a.txt"), repo: t.repo, document: doc)
        XCTAssertTrue(entries.isEmpty)
    }
}

// MARK: - Shortcut & layout state coordination

@MainActor
final class RepositoryStoreShortcutTests: XCTestCase {
    private func makeCommit(_ id: String) -> Commit {
        Commit(id: id, parents: [], authorName: "Tester", authorEmail: "t@example.com",
               date: Date(timeIntervalSince1970: 0), subject: "msg", body: "", refs: [])
    }

    func testToggleRightInspectorSelectsHeadAndPreservesSelectionOnClose() async throws {
        let t = try await TempRepo()
        let store = RepositoryStore(repo: t.repo)
        let c1 = makeCommit("1111111111111111111111111111111111111111")
        let c2 = makeCommit("2222222222222222222222222222222222222222")
        store.commits = [c1, c2]
        store.headSHA = c2.id

        // Opens inspector and picks HEAD when nothing is selected.
        store.toggleRightInspector()
        XCTAssertEqual(store.selectedCommitID, c2.id)
        XCTAssertTrue(store.showCommitInspector)

        // Closing inspector keeps selectedCommitID so re-opening restores it.
        store.toggleRightInspector()
        XCTAssertFalse(store.showCommitInspector)
        XCTAssertEqual(store.selectedCommitID, c2.id)

        store.toggleRightInspector()
        XCTAssertTrue(store.showCommitInspector)
    }

    func testFocusAndJumpTokensSwitchSectionsAppropriately() async throws {
        let t = try await TempRepo()
        let store = RepositoryStore(repo: t.repo)
        store.headSHA = "1111111111111111111111111111111111111111"

        store.focusSidebarFilter()
        XCTAssertEqual(store.focusSidebarFilterToken, 1)

        store.sidebarSelection = .changes
        store.focusHistorySearch()
        XCTAssertEqual(store.sidebarSelection, .history)
        XCTAssertEqual(store.focusSearchToken, 1)

        store.focusCommitSummary()
        XCTAssertEqual(store.sidebarSelection, .changes)
        XCTAssertEqual(store.focusCommitSummaryToken, 1)

        store.jumpToHead()
        XCTAssertEqual(store.sidebarSelection, .history)
        XCTAssertEqual(store.jumpToHeadToken, 1)
    }

    func testInferredRepositoryNameFromRemoteURL() {
        XCTAssertEqual(GitRepository.inferredRepositoryName(from: "https://github.com/swiftlang/swift.git"), "swift")
        XCTAssertEqual(GitRepository.inferredRepositoryName(from: "https://github.com/swiftlang/swift/"), "swift")
        XCTAssertEqual(GitRepository.inferredRepositoryName(from: "git@github.com:facebook/react.git"), "react")
        XCTAssertEqual(GitRepository.inferredRepositoryName(from: "git@github.com:facebook/react"), "react")
        XCTAssertEqual(GitRepository.inferredRepositoryName(from: "   "), "")
    }

    func testCreateRepositoryWithAndWithoutReadme() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("graph-create-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let emptyDir = root.appendingPathComponent("empty-repo")
        let emptyRepo = try await GitRepository.create(at: emptyDir, initialBranch: "trunk", createReadme: false)
        let openedEmpty = try await GitRepository.open(emptyRepo.url)
        XCTAssertEqual(openedEmpty.name, "empty-repo")
        let emptyHead = try await openedEmpty.raw(["symbolic-ref", "--short", "HEAD"]).trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(emptyHead, "trunk")
        let emptyCommits = try await openedEmpty.log(limit: 10)
        XCTAssertTrue(emptyCommits.isEmpty)

        let readmeDir = root.appendingPathComponent("readme-repo")
        let readmeRepo = try await GitRepository.create(at: readmeDir, initialBranch: "main", createReadme: true)
        let openedReadme = try await GitRepository.open(readmeRepo.url)
        XCTAssertTrue(FileManager.default.fileExists(atPath: readmeDir.appendingPathComponent("README.md").path))
        let readmeCommits = try await openedReadme.log(limit: 10)
        XCTAssertEqual(readmeCommits.count, 1)
        XCTAssertEqual(readmeCommits.first?.subject, "Initial commit")
    }

    func testCloneLocalBareRepository() async throws {
        let t = try await TempRepo(initialFiles: ["hello.txt": "world\n"])
        _ = try await t.addRemote(push: true)
        let bareURL = t.root.appendingPathComponent("remote.git")
        let cloneDest = t.root.appendingPathComponent("cloned-work")

        let cloned = try await GitRepository.clone(remoteURL: bareURL.path, to: cloneDest)
        let opened = try await GitRepository.open(cloned.url)
        let commits = try await opened.log(limit: 10)
        XCTAssertEqual(commits.count, 1)
        XCTAssertEqual(commits.first?.subject, "initial")
        XCTAssertTrue(FileManager.default.fileExists(atPath: cloneDest.appendingPathComponent("hello.txt").path))
    }

    func testParseRemotesHandlesFetchPushAndSpaces() {
        XCTAssertTrue(GitRepository.parseRemotes("").isEmpty)

        let raw = """
        upstream\thttps://github.com/org/repo.git (fetch)
        upstream\tgit@github.com:org/repo.git (push)
        origin\t/Users/dev/My Repos/app.git (fetch)
        origin\t/Users/dev/My Repos/app.git (push)
        """
        let remotes = GitRepository.parseRemotes(raw)
        XCTAssertEqual(remotes.map(\.name), ["origin", "upstream"])
        XCTAssertEqual(remotes[0], GitRemote(name: "origin", fetchURL: "/Users/dev/My Repos/app.git", pushURL: "/Users/dev/My Repos/app.git"))
        XCTAssertFalse(remotes[0].hasDistinctPushURL)
        XCTAssertEqual(remotes[1], GitRemote(name: "upstream", fetchURL: "https://github.com/org/repo.git", pushURL: "git@github.com:org/repo.git"))
        XCTAssertTrue(remotes[1].hasDistinctPushURL)
    }

    func testRemoteCRUDAndFetchRemote() async throws {
        let t = try await TempRepo(initialFiles: ["a.txt": "one\n"])
        let bareA = t.root.appendingPathComponent("bare-a.git")
        let bareB = t.root.appendingPathComponent("bare-b.git")
        try await GitRunner(workingDirectory: t.root).run(["init", "-q", "--bare", "-b", "main", bareA.path])
        try await GitRunner(workingDirectory: t.root).run(["init", "-q", "--bare", "-b", "main", bareB.path])

        // Add remote
        try await t.repo.addRemote(name: "origin", url: bareA.path)
        var infos = try await t.repo.remoteInfos()
        XCTAssertEqual(infos, [GitRemote(name: "origin", fetchURL: bareA.path, pushURL: bareA.path)])

        // Push a branch so fetching later brings in remote-tracking refs
        try await t.g("push", "-q", "-u", "origin", "main")

        // Update fetch URL + distinct push URL
        try await t.repo.setRemoteURL(name: "origin", fetchURL: bareA.path, pushURL: bareB.path)
        infos = try await t.repo.remoteInfos()
        XCTAssertEqual(infos, [GitRemote(name: "origin", fetchURL: bareA.path, pushURL: bareB.path)])
        XCTAssertTrue(infos[0].hasDistinctPushURL)

        // Clear distinct push URL and switch fetch URL to bareB
        try await t.repo.setRemoteURL(name: "origin", fetchURL: bareB.path, pushURL: nil)
        infos = try await t.repo.remoteInfos()
        XCTAssertEqual(infos, [GitRemote(name: "origin", fetchURL: bareB.path, pushURL: bareB.path)])
        XCTAssertFalse(infos[0].hasDistinctPushURL)

        // Rename remote and fetch it
        try await t.repo.renameRemote("origin", to: "upstream")
        try await t.repo.fetch(remote: "upstream")
        infos = try await t.repo.remoteInfos()
        XCTAssertEqual(infos.map(\.name), ["upstream"])

        // Remove remote
        try await t.repo.removeRemote("upstream")
        infos = try await t.repo.remoteInfos()
        XCTAssertTrue(infos.isEmpty)
    }

    @MainActor
    func testPushWithoutRemotesOpensAddRemoteSheet() async throws {
        let t = try await TempRepo(initialFiles: ["a.txt": "one\n"])
        let store = RepositoryStore(repo: t.repo)
        await store.reload()

        XCTAssertTrue(store.remotes.isEmpty)
        XCTAssertNil(store.remoteEditor)

        await store.push()

        XCTAssertEqual(store.remoteEditor, .add(suggestedName: "origin"))
        XCTAssertEqual(store.toast?.kind, .info)
    }
}

// MARK: - Commit files

final class CommitFilesTests: XCTestCase {
    func testReportsStatusesAndLineCountsFromOneRun() async throws {
        let t = try await TempRepo(initialFiles: ["keep.txt": "one\n", "gone.txt": "bye\n",
                                                  "dir/old name.txt": "a\nb\nc\nd\ne\n"])
        let root = try await t.repo.commitFiles("HEAD")
        XCTAssertEqual(root.map(\.status), [.added, .added, .added])

        try t.write("keep.txt", "one\ntwo\n")
        try t.write("new.txt", "x\ny\n")
        try await t.g("rm", "-q", "gone.txt")
        try await t.g("mv", "dir/old name.txt", "dir/new name.txt")
        try await t.commitAll("change")

        let files = try await t.repo.commitFiles("HEAD")
        let byPath = Dictionary(uniqueKeysWithValues: files.map { ($0.path, $0) })
        XCTAssertEqual(byPath.count, 4)
        XCTAssertEqual(byPath["keep.txt"]?.status, .modified)
        XCTAssertEqual(byPath["keep.txt"]?.additions, 1)
        XCTAssertEqual(byPath["new.txt"]?.status, .added)
        XCTAssertEqual(byPath["new.txt"]?.additions, 2)
        XCTAssertEqual(byPath["gone.txt"]?.status, .deleted)
        XCTAssertEqual(byPath["gone.txt"]?.deletions, 1)
        XCTAssertEqual(byPath["dir/new name.txt"]?.status, .renamed)
        XCTAssertEqual(byPath["dir/new name.txt"]?.oldPath, "dir/old name.txt")
    }

    func testMergeCommitListsChangesAgainstItsFirstParent() async throws {
        let t = try await TempRepo()
        try await t.g("checkout", "-q", "-b", "side")
        try t.write("side.txt", "s\n")
        try await t.commitAll("side")
        try await t.g("checkout", "-q", "main")
        try t.write("main.txt", "m\n")
        try await t.commitAll("main")
        try await t.g("merge", "-q", "--no-ff", "--no-edit", "side")

        let files = try await t.repo.commitFiles("HEAD")
        XCTAssertEqual(files.map(\.path), ["side.txt"])
        XCTAssertEqual(files.first?.additions, 1)
    }

    @MainActor
    func testSkimmingCommitsStillLoadsTheOneItStopsOn() async throws {
        let t = try await TempRepo()
        for i in 0..<20 {
            try t.write("file\(i).txt", "\(i)\n")
            try await t.commitAll("commit \(i)")
        }
        let shas = try await t.g("rev-list", "HEAD").split(separator: "\n").map(String.init)
        let store = RepositoryStore(repo: t.repo)

        var tasks: [Task<[CommitFile], Error>] = []
        for sha in shas {
            tasks.last?.cancel()
            tasks.append(Task { try await store.loadCommitFiles(for: sha) })
            try await Task.sleep(for: .milliseconds(10))
        }

        let files = try await XCTUnwrap(tasks.last).value
        XCTAssertEqual(files.map(\.path), ["a.txt"])
        XCTAssertNil(store.cachedCommitFiles(for: shas[shas.count / 2]), "skimmed commits should not start git")
    }

    func testSHA256RepoUnstageDoesNotDeleteTrackedFiles() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("graph-sha256-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let runner = GitRunner(workingDirectory: dir)
        _ = try await runner.run(["init", "--object-format=sha256", "--initial-branch=main"])
        _ = try await runner.run(["config", "user.name", "Tester"])
        _ = try await runner.run(["config", "user.email", "tester@example.com"])
        _ = try await runner.run(["config", "commit.gpgsign", "false"])

        try "v1\n".write(to: dir.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        let repo = GitRepository(url: dir)
        try await repo.stage(["tracked.txt"])
        try await repo.commit(message: "Initial SHA-256 commit")

        let rawHead = try await repo.headSHA()
        let head = try XCTUnwrap(rawHead)
        XCTAssertEqual(head.count, 64)

        try "v2\n".write(to: dir.appendingPathComponent("tracked.txt"), atomically: true, encoding: .utf8)
        try await repo.stage(["tracked.txt"])
        try await repo.unstage(["tracked.txt"])

        let st = try await repo.status()
        XCTAssertTrue(st.staged.isEmpty, "unstage in SHA-256 repo must not stage a deletion via git rm --cached")
        XCTAssertEqual(st.unstaged.map(\.path), ["tracked.txt"])
        XCTAssertEqual(st.unstaged.first?.status, .modified)
    }

    func testBranchSharingNameWithRootFileAndSlashRemoteAndOptionSafety() async throws {
        let t = try await TempRepo(initialFiles: ["docs": "root file named docs\n"])
        try await t.repo.createBranch("docs", checkout: false)
        try await t.repo.checkout("docs")
        let current = try await t.repo.currentBranch()
        XCTAssertEqual(current, "docs")

        let commits = try await t.repo.log(limit: 10, all: false, ref: "docs")
        XCTAssertEqual(commits.count, 1)
        let reflogEntries = try await t.repo.reflog(ref: "docs")
        XCTAssertFalse(reflogEntries.isEmpty)

        // Slash-containing remote name: refs, checkoutRemote, deleteRemoteBranch.
        let bareURL = t.root.appendingPathComponent("slash-remote.git")
        _ = try await GitRunner(workingDirectory: t.root).run(["init", "--bare", bareURL.path])
        try await t.repo.addRemote(name: "upstream/team", url: bareURL.path)
        try await t.repo.push(branch: "docs", remote: "upstream/team")

        let allRefs = try await t.repo.refs()
        let remoteRef = try XCTUnwrap(allRefs.first { $0.kind == .remoteBranch && $0.name == "upstream/team/docs" })
        XCTAssertEqual(remoteRef.remoteName, "upstream/team")

        try await t.repo.checkout("main")
        try await t.repo.deleteBranch("docs", force: true)
        try await t.repo.checkoutRemote("upstream/team/docs")
        let checkedOut = try await t.repo.currentBranch()
        XCTAssertEqual(checkedOut, "docs")
        try await t.repo.deleteRemoteBranch("upstream/team/docs")

        // Option-injection remote name: addRemote rejects leading '-', and even if present in .git/config,
        // push treats it as a positional remote after `--` rather than executing `--receive-pack`.
        let marker = t.root.appendingPathComponent("injected-marker")
        let evilScript = t.root.appendingPathComponent("evil.sh")
        try "#!/bin/sh\ntouch '\(marker.path)'\nexit 1\n".write(to: evilScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: evilScript.path)
        let injectedName = "--receive-pack=\(evilScript.path)"
        do {
            try await t.repo.addRemote(name: injectedName, url: bareURL.path)
            XCTFail("Expected addRemote to reject remote name starting with '-'")
        } catch {}
        let configURL = t.dir.appendingPathComponent(".git/config")
        let existingConfig = try String(contentsOf: configURL, encoding: .utf8)
        let poisonedConfig = existingConfig + "\n[remote \"\(injectedName)\"]\n\turl = \(bareURL.path)\n"
        try poisonedConfig.write(to: configURL, atomically: true, encoding: .utf8)
        _ = try? await t.repo.push(branch: "main", remote: injectedName)
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
    }

    func testUndoLastCommitRefusesMergeAndHandlesRootCommit() async throws {
        let rootRepo = try await TempRepo(initialFiles: ["first.txt": "hello\n"])
        let msg = try await rootRepo.repo.undoLastCommit()
        XCTAssertEqual(msg, "initial")
        let headAfterRootUndo = try await rootRepo.repo.headSHA()
        XCTAssertNil(headAfterRootUndo)
        let rootStatus = try await rootRepo.repo.status()
        XCTAssertEqual(rootStatus.staged.map(\.path), ["first.txt"])

        // Merge commit must be refused by undoLastCommit.
        let m = try await TempRepo(initialFiles: ["a.txt": "base\n"])
        try await m.repo.createBranch("side", checkout: true)
        try m.write("side.txt", "side\n"); try await m.commitAll("side commit")
        try await m.repo.checkout("main")
        try m.write("main.txt", "main\n"); try await m.commitAll("main commit")
        try await m.repo.merge("side", noFastForward: true)

        do {
            _ = try await m.repo.undoLastCommit()
            XCTFail("Expected merge commit to be refused by undoLastCommit")
        } catch let err as GitError {
            XCTAssertTrue(err.stderr.contains("merge commit"))
        }
    }

    func testCheckoutAndResetRejectDashOptionsWhileSupportingOrdinaryRefs() async throws {
        let t = try await TempRepo(initialFiles: ["docs": "file content\n"])
        let rawFirst = try await t.repo.headSHA()
        let firstSHA = try XCTUnwrap(rawFirst)

        try await t.repo.createBranch("docs", from: firstSHA, checkout: true)
        try t.write("docs", "branch content\n")
        try await t.commitAll("edit docs on docs branch")
        let rawSecond = try await t.repo.headSHA()
        let secondSHA = try XCTUnwrap(rawSecond)

        // Ordinary checkout (including branch sharing name with a file) and reset work without `--end-of-options`.
        try await t.repo.checkout("main")
        let branchOnMain = try await t.repo.currentBranch()
        XCTAssertEqual(branchOnMain, "main")

        try await t.repo.checkout("docs")
        let branchOnDocs = try await t.repo.currentBranch()
        XCTAssertEqual(branchOnDocs, "docs")

        try await t.repo.checkoutDetached(firstSHA)
        let detachedHead = try await t.repo.headSHA()
        XCTAssertEqual(detachedHead, firstSHA)

        try await t.repo.checkout("docs")
        try await t.repo.reset(to: firstSHA, mode: "--hard")
        let resetHead = try await t.repo.headSHA()
        XCTAssertEqual(resetHead, firstSHA)
        try await t.repo.reset(to: secondSHA, mode: "--hard")
        let restoredHead = try await t.repo.headSHA()
        XCTAssertEqual(restoredHead, secondSHA)

        // Dash-prefixed non-revision strings must be rejected rather than parsed as CLI flags.
        do {
            try await t.repo.checkout("--orphan")
            XCTFail("Expected checkout to reject dash-prefixed option")
        } catch is GitError {}

        do {
            try await t.repo.reset(to: "--hard", mode: "--mixed")
            XCTFail("Expected reset to reject dash-prefixed option")
        } catch is GitError {}

        do {
            try await t.repo.createBranch("--evil", checkout: true)
            XCTFail("Expected createBranch to reject dash-prefixed branch name")
        } catch is GitError {}
    }

    func testOverlappingRemoteFetchMappingsBlockAmbiguousDeleteAndAllowUniqueMatch() async throws {
        // Pure resolution test: overlapping `origin` and `origin/team` both matching `origin/team/topic`.
        let overlapping = [
            GitRepository.RemoteFetchMapping(remote: "origin", refspec: "+refs/heads/*:refs/remotes/origin/*"),
            GitRepository.RemoteFetchMapping(remote: "origin/team", refspec: "+refs/heads/*:refs/remotes/origin/team/*"),
        ]
        XCTAssertThrowsError(try GitRepository.resolveRemoteBranchDeletion("origin/team/topic", fetchMappings: overlapping)) { err in
            guard let gitErr = err as? GitError else { return XCTFail("Expected GitError") }
            XCTAssertTrue(gitErr.stderr.contains("ambiguous"))
        }
        XCTAssertThrowsError(try GitRepository.groupRemoteDeletions(["origin/team/topic"], fetchMappings: overlapping))

        // Narrow fetch mapping on `origin/team` that does NOT map `origin/team/topic` leaves a unique match on `origin`.
        let disambiguated = [
            GitRepository.RemoteFetchMapping(remote: "origin", refspec: "+refs/heads/*:refs/remotes/origin/*"),
            GitRepository.RemoteFetchMapping(remote: "origin/team", refspec: "+refs/heads/release/*:refs/remotes/origin/team/release/*"),
        ]
        let unique = try GitRepository.resolveRemoteBranchDeletion("origin/team/topic", fetchMappings: disambiguated)
        XCTAssertEqual(unique.remote, "origin")
        XCTAssertEqual(unique.branch, "team/topic")

        // Disambiguated `remotes/` short ref prefix and negative refspec exclusion (`^refs/heads/topic`).
        let negativeExcluded = [
            GitRepository.RemoteFetchMapping(remote: "origin", refspec: "+refs/heads/*:refs/remotes/origin/*"),
            GitRepository.RemoteFetchMapping(remote: "origin/team", refspec: "+refs/heads/*:refs/remotes/origin/team/*"),
            GitRepository.RemoteFetchMapping(remote: "origin/team", refspec: "^refs/heads/topic"),
        ]
        let viaDisambiguatedPrefix = try GitRepository.resolveRemoteBranchDeletion("remotes/origin/team/topic", fetchMappings: negativeExcluded)
        XCTAssertEqual(viaDisambiguatedPrefix.remote, "origin")
        XCTAssertEqual(viaDisambiguatedPrefix.branch, "team/topic")

        // End-to-end test with an existing config defining both `origin` and `origin/team`.
        let t = try await TempRepo(initialFiles: ["a.txt": "base\n"])
        let originBare = t.root.appendingPathComponent("origin.git")
        let teamBare = t.root.appendingPathComponent("team.git")
        try FileManager.default.createDirectory(at: originBare, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: teamBare, withIntermediateDirectories: true)
        _ = try await GitRunner(workingDirectory: originBare).run(["init", "--bare", "-q"])
        _ = try await GitRunner(workingDirectory: teamBare).run(["init", "--bare", "-q"])
        try await t.g("remote", "add", "origin", originBare.path)
        // Configure overlapping `origin/team` directly in `.git/config` (existing config case).
        try await t.g("config", "remote.origin/team.url", teamBare.path)
        try await t.g("config", "remote.origin/team.fetch", "+refs/heads/*:refs/remotes/origin/team/*")
        try await t.g("push", "origin", "main")
        try await t.g("push", "origin/team", "main")

        try await t.repo.createBranch("team/topic", checkout: true)
        try t.write("a.txt", "origin team/topic\n"); try await t.commitAll("team/topic on origin")
        try await t.g("push", "origin", "team/topic")

        try await t.repo.createBranch("topic", checkout: true)
        try t.write("a.txt", "team remote topic\n"); try await t.commitAll("topic on origin/team")
        try await t.g("push", "origin/team", "topic")

        try await t.g("fetch", "origin")
        try await t.g("fetch", "origin/team")

        // Single delete must refuse to guess between `origin -> refs/heads/team/topic` and `origin/team -> refs/heads/topic`.
        do {
            try await t.repo.deleteRemoteBranch("origin/team/topic")
            XCTFail("Expected ambiguous remote deletion to fail")
        } catch let err as GitError {
            XCTAssertTrue(err.stderr.contains("ambiguous"))
        }

        // Batch delete must also fail cleanly without deleting from either remote.
        do {
            try await t.repo.deleteRemoteBranches(["origin/team/topic"])
            XCTFail("Expected ambiguous batch remote deletion to fail")
        } catch let err as GitError {
            XCTAssertTrue(err.stderr.contains("ambiguous"))
        }

        // Verify neither remote lost its branch.
        let originHeads = try await GitRunner(workingDirectory: originBare).run(["for-each-ref", "--format=%(refname)", "refs/heads"])
        let teamHeads = try await GitRunner(workingDirectory: teamBare).run(["for-each-ref", "--format=%(refname)", "refs/heads"])
        XCTAssertTrue(originHeads.contains("refs/heads/team/topic"))
        XCTAssertTrue(teamHeads.contains("refs/heads/topic"))
    }

    func testDiscardHandlesStagedAddedAndRenamedFilesWithExistingHead() async throws {
        let t = try await TempRepo(initialFiles: ["a.txt": "original a\n", "b.txt": "original b\n"])
        try t.write("a.txt", "modified a\n")
        try t.write("new.txt", "brand new\n")
        try await t.repo.stage(["a.txt", "new.txt"])
        try await t.g("mv", "b.txt", "b_renamed.txt")

        let before = try await t.repo.status()
        XCTAssertEqual(before.staged.count, 3)

        try await t.repo.discard(before.staged)

        let after = try await t.repo.status()
        XCTAssertTrue(after.staged.isEmpty)
        XCTAssertTrue(after.unstaged.isEmpty)

        let fm = FileManager.default
        XCTAssertFalse(fm.fileExists(atPath: t.dir.appendingPathComponent("new.txt").path))
        XCTAssertFalse(fm.fileExists(atPath: t.dir.appendingPathComponent("b_renamed.txt").path))
        XCTAssertEqual(try String(contentsOf: t.dir.appendingPathComponent("a.txt"), encoding: .utf8), "original a\n")
        XCTAssertEqual(try String(contentsOf: t.dir.appendingPathComponent("b.txt"), encoding: .utf8), "original b\n")
    }
}

// MARK: - Process runner concurrency

/// Holding an arrow key over the commit graph starts one `git show` per row. Both runners used to drain their
/// pipes on the same GCD pool whose threads were blocked waiting for that drain, so a large enough burst
/// deadlocked every git call in the app for good.
final class GitRunnerConcurrencyTests: XCTestCase {
    private static let burst = 200

    func testBurstOfRunsDoesNotStarveTheDispatchPool() async throws {
        let t = try await TempRepo()
        let git = t.git
        await assertBurstCompletes { _ = try await git.run(["rev-parse", "HEAD"]) }
    }

    func testLargeInputAndOutputDoNotBlockTheRun() async throws {
        let t = try await TempRepo()
        let text = String(repeating: "0123456789abcdef\n", count: 100_000)
        let echoed = try await t.git.run(["stripspace"], stdin: text)
        XCTAssertEqual(echoed.count, text.count)
        let cancellable = try await t.git.runCancellable(["stripspace"], stdin: text)
        XCTAssertEqual(cancellable.count, text.count)
    }

    func testBurstOfCancellableRunsDoesNotStarveTheDispatchPool() async throws {
        let t = try await TempRepo()
        let git = t.git
        await assertBurstCompletes { _ = try await git.runCancellable(["rev-parse", "HEAD"]) }
    }

    private func assertBurstCompletes(_ operation: @escaping @Sendable () async throws -> Void) async {
        let done = expectation(description: "every run returns")
        Task.detached {
            await withTaskGroup(of: Void.self) { group in
                for _ in 0..<Self.burst {
                    group.addTask {
                        do { try await operation() } catch { XCTFail("\(error)") }
                    }
                }
            }
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: 60)
    }
}
