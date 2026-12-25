import XCTest
@testable import Graph

final class MergePreviewConflictTests: XCTestCase {
    func testSHA256RepositoryAndNewlinePaths() async throws {
        let t = try await previewDivergence(path: "space \nand newline.txt", objectFormat: "sha256")
        let preview = try await t.repo.mergePreview(source: "feature")
        XCTAssertEqual(preview.result.tree.value.count, 64)
        XCTAssertTrue(preview.result.hasConflicts)
        XCTAssertEqual(preview.files[0].path, GitPath("space \nand newline.txt"))
        let file = try await t.repo.mergePreviewFile(preview, file: preview.files[0])
        XCTAssertNotNil(file.base?.text)
    }

    func testBinaryConflictAndModifyDeleteNeedNoTextMarkers() async throws {
        let t = try await TempRepo(initialFiles: [:])
        try Data([0, 1, 2]).write(to: t.dir.appendingPathComponent("image.bin"))
        try await t.commitAll("Binary base")
        try await t.repo.createBranch("feature")
        try Data([0, 3, 4]).write(to: t.dir.appendingPathComponent("image.bin"))
        try await t.commitAll("Feature binary")
        try await t.repo.checkout("main")
        try Data([0, 5, 6]).write(to: t.dir.appendingPathComponent("image.bin"))
        try await t.commitAll("Main binary")
        let binary = try await t.repo.mergePreview(source: "feature")
        XCTAssertTrue(binary.result.hasConflicts)
        XCTAssertTrue(binary.result.diagnostics.contains { $0.kind.contains("binary") })
        let file = try await t.repo.mergePreviewFile(binary, file: binary.files[0])
        XCTAssertNil(file.ours.text)
        XCTAssertEqual(file.ours.payload.data, Data([0, 5, 6]))
        try await t.g("rm", "image.bin"); try await t.repo.commit(message: "Delete binary")
        let deleted = try await t.repo.mergePreview(source: "feature")
        let loaded = try await t.repo.mergePreviewFile(deleted, file: deleted.files[0])
        XCTAssertFalse(loaded.ours.payload.exists)
        XCTAssertTrue(loaded.theirs.payload.exists)
    }

    func testRenameDeleteRetainsBothRelatedPaths() async throws {
        let t = try await TempRepo(initialFiles: ["original.txt": "unchanged content\n"])
        try await t.repo.createBranch("feature")
        try await t.g("mv", "original.txt", "renamed.txt"); try await t.commitAll("Rename")
        try await t.repo.checkout("main")
        try await t.g("rm", "original.txt"); try await t.repo.commit(message: "Delete")
        let preview = try await t.repo.mergePreview(source: "feature")
        XCTAssertTrue(preview.result.hasConflicts)
        let diagnostic = try XCTUnwrap(preview.result.diagnostics.first { $0.kind.contains("rename/delete") })
        XCTAssertEqual(Set(diagnostic.paths), [GitPath("original.txt"), GitPath("renamed.txt")])
        XCTAssertTrue(preview.files.contains { $0.path == GitPath("renamed.txt") })
    }

    func testMultipleMergeBasesAreNotForcedIntoOneAncestor() async throws {
        let t = try await TempRepo()
        try await t.repo.createBranch("left")
        try t.write("left.txt", "left\n"); try await t.commitAll("Left")
        let left = try await t.repo.resolveCommit("HEAD")
        try await t.repo.checkout("main")
        try await t.repo.createBranch("feature")
        try t.write("right.txt", "right\n"); try await t.commitAll("Right")
        let right = try await t.repo.resolveCommit("HEAD")
        try await t.repo.checkout("left")
        try await t.g("merge", "--no-edit", "feature")
        let merged = try await t.repo.resolveCommit("HEAD")
        let tree = try await t.g("rev-parse", "HEAD^{tree}").trimmingCharacters(in: .whitespacesAndNewlines)
        let reversed = try await t.g("commit-tree", tree, "-p", right.value, "-p", left.value, "-m", "Reverse parents")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        try await t.g("branch", "-f", "main", merged.value)
        try await t.g("branch", "-f", "feature", reversed)
        try await t.repo.checkout("main")
        let preview = try await t.repo.mergePreview(source: "feature")
        XCTAssertEqual(Set(preview.mergeBases), [left, right])
        XCTAssertFalse(preview.result.hasConflicts)
    }

    func testUnsupportedBranchOptionsFailWithoutChangingCheckout() async throws {
        let t = try await previewDivergence()
        try await t.g("config", "branch.main.mergeOptions", "-s ours")
        let before = try await PreviewRepoState.capture(t)
        do { _ = try await t.repo.mergePreview(source: "feature"); XCTFail("Expected unsupported strategy") }
        catch GitInspectionError.unsupported { }
        let after = try await PreviewRepoState.capture(t)
        XCTAssertEqual(before, after)
    }
}
