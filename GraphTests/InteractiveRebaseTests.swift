import XCTest
@testable import Graph

final class InteractiveRebaseTests: XCTestCase {
    func testPlanValidationRules() {
        let e1 = RebaseEntry(id: "aaaa1111", shortSHA: "aaaa1111", authorName: "A", originalSubject: "first")
        let e2 = RebaseEntry(id: "bbbb2222", shortSHA: "bbbb2222", authorName: "A", originalSubject: "second")

        XCTAssertEqual(InteractiveRebasePlan(onto: "base", entries: []).validate(), .empty)

        var allDrop = InteractiveRebasePlan(onto: "base", entries: [e1, e2])
        allDrop.entries[0].action = .drop
        allDrop.entries[1].action = .drop
        XCTAssertEqual(allDrop.validate(), .allDropped)

        var firstSquash = InteractiveRebasePlan(onto: "base", entries: [e1, e2])
        firstSquash.entries[0].action = .squash
        XCTAssertEqual(firstSquash.validate(), .firstActiveCannotSquash(shortSHA: "aaaa1111"))

        var droppedThenFixup = InteractiveRebasePlan(onto: "base", entries: [e1, e2])
        droppedThenFixup.entries[0].action = .drop
        droppedThenFixup.entries[1].action = .fixup
        XCTAssertEqual(droppedThenFixup.validate(), .firstActiveCannotSquash(shortSHA: "bbbb2222"))

        var valid = InteractiveRebasePlan(onto: "base", entries: [e1, e2])
        valid.entries[1].action = .squash
        XCTAssertNil(valid.validate())
        XCTAssertEqual(valid.resultingCommitCount, 1)

        let merge = RebaseEntry(id: "cccc3333", shortSHA: "cccc3333", authorName: "A", originalSubject: "merge", isMerge: true)
        XCTAssertEqual(
            InteractiveRebasePlan(onto: "base", entries: [e1, merge]).validate(),
            .containsMergeCommit(shortSHA: "cccc3333")
        )
    }

    func testReorderRewordSquashFixupAndDropInRealRepo() async throws {
        let t = try await TempRepo(initialFiles: ["base.txt": "base\n"])
        let rawBase = try await t.repo.headSHA()
        let base = try XCTUnwrap(rawBase)

        try t.write("f1.txt", "1\n"); try await t.commitAll("first")
        try t.write("f2.txt", "2\n"); try await t.commitAll("second")
        try t.write("f3.txt", "3\n"); try await t.commitAll("third")
        try t.write("f4.txt", "4\n"); try await t.commitAll("fourth")
        try t.write("f5.txt", "5\n"); try await t.commitAll("fifth")

        let commits = try await t.repo.rebaseableCommits(onto: base)
        XCTAssertEqual(commits.map(\.subject), ["first", "second", "third", "fourth", "fifth"])

        var entries = commits.map { RebaseEntry(commit: $0) }
        // Reword first
        entries[0].action = .reword
        entries[0].editedMessage = "first (reworded)\n\nDetailed body."
        // Squash second into first
        entries[1].action = .squash
        // Fixup third into first
        entries[2].action = .fixup
        // Drop fourth
        entries[3].action = .drop
        // Keep fifth as pick

        let plan = InteractiveRebasePlan(onto: base, entries: entries)
        XCTAssertNil(plan.validate())
        try await t.repo.runInteractiveRebase(plan)

        let after = try await t.repo.rebaseableCommits(onto: base)
        XCTAssertEqual(after.count, 2)
        XCTAssertEqual(after[0].subject, "first (reworded)")
        XCTAssertTrue(after[0].body.contains("Detailed body."))
        XCTAssertTrue(after[0].body.contains("second"))
        XCTAssertFalse(after[0].body.contains("third"))
        XCTAssertEqual(after[1].subject, "fifth")

        // Files from first, second, third, fifth exist; fourth was dropped.
        XCTAssertTrue(FileManager.default.fileExists(atPath: t.dir.appendingPathComponent("f1.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: t.dir.appendingPathComponent("f2.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: t.dir.appendingPathComponent("f3.txt").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: t.dir.appendingPathComponent("f4.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: t.dir.appendingPathComponent("f5.txt").path))

        // Artifacts cleaned up
        let dirs = try await t.repo.gitDirectories()
        XCTAssertFalse(FileManager.default.fileExists(atPath: dirs.gitDir.appendingPathComponent("graph-rebase-msgs").path))
    }

    func testReorderSwapsTwoIndependentCommits() async throws {
        let t = try await TempRepo(initialFiles: ["base.txt": "0\n"])
        let rawBase = try await t.repo.headSHA()
        let base = try XCTUnwrap(rawBase)

        try t.write("a.txt", "A\n"); try await t.commitAll("add A")
        try t.write("b.txt", "B\n"); try await t.commitAll("add B")

        let commits = try await t.repo.rebaseableCommits(onto: base)
        var entries = commits.map { RebaseEntry(commit: $0) }
        entries.swapAt(0, 1)

        try await t.repo.runInteractiveRebase(InteractiveRebasePlan(onto: base, entries: entries))

        let after = try await t.repo.rebaseableCommits(onto: base)
        XCTAssertEqual(after.map(\.subject), ["add B", "add A"])
    }

    func testConflictDuringInteractiveRebaseContinuesAndCleansUp() async throws {
        let t = try await TempRepo(initialFiles: ["shared.txt": "v0\n"])
        let rawBase = try await t.repo.headSHA()
        let base = try XCTUnwrap(rawBase)

        try t.write("shared.txt", "v1\n"); try await t.commitAll("c1")
        try t.write("shared.txt", "v2\n"); try await t.commitAll("c2")

        // Swapping c2 before c1 causes a conflict on shared.txt, while rewording c2.
        let commits = try await t.repo.rebaseableCommits(onto: base)
        var entries = commits.map { RebaseEntry(commit: $0) }
        entries.swapAt(0, 1)
        entries[0].action = .reword
        entries[0].editedMessage = "c2 reworded after conflict"

        do {
            try await t.repo.runInteractiveRebase(InteractiveRebasePlan(onto: base, entries: entries))
            XCTFail("Expected conflict during rebase")
        } catch {
            // Expected conflict stop
        }

        let op1 = try await t.repo.currentOperation()
        XCTAssertEqual(op1, .rebase)

        // Resolve first conflict and continue.
        try await t.repo.resolveConflict(path: "shared.txt", content: "resolved-1\n")
        do {
            try await t.repo.continueOperation(.rebase)
        } catch {
            // Second commit (c1) may also conflict on shared.txt; resolve and continue again.
            try await t.repo.resolveConflict(path: "shared.txt", content: "resolved-2\n")
            try await t.repo.continueOperation(.rebase)
        }

        let opAfter = try await t.repo.currentOperation()
        XCTAssertNil(opAfter)
        let after = try await t.repo.rebaseableCommits(onto: base)
        XCTAssertEqual(after.first?.subject, "c2 reworded after conflict")

        // Ensure temp artifacts were cleaned up after `--continue` finished.
        let dirs = try await t.repo.gitDirectories()
        XCTAssertFalse(FileManager.default.fileExists(atPath: dirs.gitDir.appendingPathComponent("graph-rebase-msgs").path))
    }

    func testSkippingConflictedRewordDoesNotOverwriteOntoCommit() async throws {
        let t = try await TempRepo(initialFiles: ["shared.txt": "onto-line\n"])
        let rawOnto = try await t.repo.headSHA()
        let ontoSHA = try XCTUnwrap(rawOnto)
        let rawOntoSubject = try await t.repo.commit(ontoSHA)?.subject
        let ontoSubject = try XCTUnwrap(rawOntoSubject)

        try t.write("shared.txt", "c1-line\n"); try await t.commitAll("c1")
        try t.write("shared.txt", "c2-line\n"); try await t.commitAll("c2")
        try t.write("clean.txt", "ok\n"); try await t.commitAll("c3")

        let commits = try await t.repo.rebaseableCommits(onto: ontoSHA)
        var entries = commits.map { RebaseEntry(commit: $0) }
        // Put c2 first (conflicts against onto-line) and mark it `.reword`; drop c1; keep c3.
        entries = [entries[1], entries[0], entries[2]]
        entries[0].action = .reword
        entries[0].editedMessage = "SHOULD NOT OVERWRITE ONTO"
        entries[1].action = .drop

        do {
            try await t.repo.runInteractiveRebase(InteractiveRebasePlan(onto: ontoSHA, entries: entries))
            XCTFail("Expected conflict on c2")
        } catch {}

        let currentOp1 = try await t.repo.currentOperation()
        XCTAssertEqual(currentOp1, .rebase)
        // User clicks Skip on the conflicted reword commit.
        try await t.repo.skipOperation(.rebase)
        let currentOp2 = try await t.repo.currentOperation()
        XCTAssertNil(currentOp2)

        // `onto` commit must retain its exact SHA and message, and `c3` must sit cleanly on top of `onto`.
        let rawOntoAfter = try await t.repo.commit(ontoSHA)
        let ontoAfter = try XCTUnwrap(rawOntoAfter)
        XCTAssertEqual(ontoAfter.subject, ontoSubject)
        let rebased = try await t.repo.rebaseableCommits(onto: ontoSHA)
        XCTAssertEqual(rebased.map(\.subject), ["c3"])
    }

    func testRewordAndSquashSurfaceAmendFailureInsteadOfReportingSuccess() async throws {
        for action in [RebaseAction.reword, RebaseAction.squash] {
            let t = try await TempRepo(initialFiles: ["a.txt": "base\n"])
            let rawBase = try await t.repo.headSHA()
            let base = try XCTUnwrap(rawBase)
            try t.write("a.txt", "c1\n"); try await t.commitAll("first commit")
            try t.write("a.txt", "c2\n"); try await t.commitAll("second commit")

            // Install a prepare-commit-msg hook that fails (not skipped by `--no-verify`).
            let dirs = try await t.repo.gitDirectories()
            let hooksDir = dirs.gitDir.appendingPathComponent("hooks", isDirectory: true)
            try FileManager.default.createDirectory(at: hooksDir, withIntermediateDirectories: true)
            let hook = hooksDir.appendingPathComponent("prepare-commit-msg")
            try "#!/bin/sh\necho 'rejected by hook' >&2\nexit 1\n".write(to: hook, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)

            let commits = try await t.repo.rebaseableCommits(onto: base)
            var entries = commits.map { RebaseEntry(commit: $0) }
            if action == .reword {
                entries[0].action = .reword
                entries[0].editedMessage = "updated first message"
            } else {
                entries[1].action = .squash
                entries[1].editedMessage = "squashed message"
            }

            do {
                try await t.repo.runInteractiveRebase(InteractiveRebasePlan(onto: base, entries: entries))
                XCTFail("Expected interactive rebase \(action) to fail when amend is rejected by hook")
            } catch is GitError {
                // Expected failure surfaced to Git and caller.
            }

            let op = try await t.repo.currentOperation()
            XCTAssertEqual(op, .rebase, "Rebase should remain paused on failed \(action) amend instead of succeeding silently")
            try await t.repo.abortOperation(.rebase)
        }
    }
}
