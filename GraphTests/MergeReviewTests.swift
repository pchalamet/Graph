import XCTest
@testable import Graph

final class MergeReviewTests: XCTestCase {
    func testManualResolutionMatchesGitAndDoesNotChangeCheckout() async throws {
        let t = try await previewDivergence()
        _ = try await t.git.runResult(["merge", "--no-edit", "feature"])
        try t.write("greeting.txt", "first\ncombined resolution\nlast\n")
        try await t.commitAll("Resolve greeting")
        try t.write("local.txt", "keep\n")
        let before = try await PreviewRepoState.capture(t)
        let review = try await t.repo.mergeResolutionDiff(.commit("HEAD"))
        let oracle = try await t.git.runData(["-c", "diff.mnemonicPrefix=false", "show", "--remerge-diff", "--format=", "--no-color",
                                             "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/", "HEAD", "--"])
        XCTAssertEqual(review.raw, oracle)
        XCTAssertNil(review.fallbackReason)
        XCTAssertEqual(review.sections.count, 1)
        XCTAssertEqual(review.sections.first?.title, "greeting.txt")
        XCTAssertTrue(review.sections[0].document.rows.contains { $0.cells[0].text == "+combined resolution" && $0.cells[0].number == 2 })
        XCTAssertTrue(review.text.contains("remerge CONFLICT"))
        let after = try await PreviewRepoState.capture(t)
        XCTAssertEqual(before, after)
    }

    func testCleanAutomaticMergeHasNoResolutionDiffDespiteFirstParentChanges() async throws {
        let t = try await TempRepo()
        try await t.repo.createBranch("feature")
        try t.write("feature.txt", "feature\n"); try await t.commitAll("Feature")
        try await t.repo.checkout("main")
        try t.write("main.txt", "main\n"); try await t.commitAll("Main")
        try await t.g("merge", "--no-edit", "feature")
        let review = try await t.repo.mergeResolutionDiff(.commit("HEAD"))
        XCTAssertTrue(review.isEmpty)
        XCTAssertTrue(review.sections.isEmpty)
        let firstParent = try await t.repo.commitFiles("HEAD")
        XCTAssertFalse(firstParent.isEmpty)
        try t.write("extra.txt", "additional merge edit\n")
        try await t.g("add", "-A"); try await t.g("commit", "--amend", "--no-edit")
        let extra = try await t.repo.mergeResolutionDiff(.commit("HEAD"))
        XCTAssertTrue(extra.text.contains("+additional merge edit"))
    }

    func testRootAndOctopusAreRejectedExplicitly() async throws {
        let t = try await TempRepo()
        for ref in ["HEAD"] {
            do { _ = try await t.repo.mergeResolutionDiff(.commit(ref)); XCTFail("Expected two-parent validation") }
            catch is GitInspectionError { }
        }
        let tree = try await t.g("rev-parse", "HEAD^{tree}").trimmingCharacters(in: .whitespacesAndNewlines)
        let head = try await t.repo.headSHA()
        let root = try XCTUnwrap(head)
        let left = try await t.g("commit-tree", tree, "-p", root, "-m", "Left").trimmingCharacters(in: .whitespacesAndNewlines)
        let right = try await t.g("commit-tree", tree, "-p", root, "-m", "Right").trimmingCharacters(in: .whitespacesAndNewlines)
        let octopus = try await t.g("commit-tree", tree, "-p", root, "-p", left, "-p", right, "-m", "Octopus")
        do { _ = try await t.repo.mergeResolutionDiff(.commit(octopus.trimmingCharacters(in: .whitespacesAndNewlines))); XCTFail("Expected octopus refusal") }
        catch is GitInspectionError { }
    }

    func testAutoMergeIsLocalToLinkedWorktreeAndExpiresAfterAbort() async throws {
        let t = try await previewDivergence()
        let path = t.root.appendingPathComponent("linked")
        try await t.repo.addWorktree(at: path.path, source: .detached("main"))
        let linked = GitRepository(url: path), git = GitRunner(workingDirectory: path)
        _ = try await git.runResult(["merge", "--no-edit", "feature"])
        try "first\nresolved in linked worktree\nlast\n".write(to: path.appendingPathComponent("greeting.txt"), atomically: true, encoding: .utf8)
        let indexBefore = try await git.runData(["ls-files", "--stage", "-z"])
        let changes = try await linked.mergeResolutionDiff(.resolutionChanges)
        XCTAssertTrue(changes.text.contains("+resolved in linked worktree"))
        let indexAfter = try await git.runData(["ls-files", "--stage", "-z"])
        XCTAssertEqual(indexBefore, indexAfter)
        do { _ = try await t.repo.mergeResolutionDiff(.resolutionChanges); XCTFail("Must not read another worktree's AUTO_MERGE") }
        catch is GitInspectionError { }
        try await git.run(["merge", "--abort"])
        do { _ = try await linked.mergeResolutionDiff(.resolutionChanges); XCTFail("Expired AUTO_MERGE") }
        catch is GitInspectionError { }
    }

    func testParserNeverDropsUnknownMetadataOrMalformedHunks() {
        let header = "diff --git a/f b/f\nindex 111..222 100644\n--- a/f\n+++ b/f\n"
        for suffix in ["future merge metadata\n", "@@ -1,2 +1 @@\n-a\n+b\n", "@@ -1 +1 @@\n?unknown\n"] {
            let data = Data((header + suffix).utf8), parsed = RemergeDiffParser.parse(Data((header + suffix).utf8))
            XCTAssertEqual(parsed.raw, data); XCTAssertNotNil(parsed.fallbackReason); XCTAssertTrue(parsed.sections.isEmpty)
        }
        for data in [Data("diff --git \"a/line\\nname\" \"b/line\\nname\"\n".utf8), Data([0xff, 0, 0x80])] {
            let parsed = RemergeDiffParser.parse(data)
            XCTAssertEqual(parsed.raw, data); XCTAssertNotNil(parsed.fallbackReason)
        }
        let binary = RemergeDiffParser.parse(Data((header + "Binary files a/f and b/f differ\n").utf8))
        XCTAssertNil(binary.fallbackReason)
        XCTAssertTrue(binary.sections[0].document.rows.last?.cells[0].text.hasPrefix("Binary files") == true)
    }
}
