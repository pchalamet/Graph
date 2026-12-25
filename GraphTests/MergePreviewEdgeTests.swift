import XCTest
@testable import Graph

final class MergePreviewEdgeTests: XCTestCase {
    func testAddAddAndFileDirectoryConflictsRetainGitDiagnostics() async throws {
        let t = try await TempRepo()
        try await t.repo.createBranch("feature")
        try t.write("added.txt", "incoming\n"); try t.write("collision/child.txt", "child\n")
        try await t.commitAll("Incoming files")
        try await t.repo.checkout("main")
        try t.write("added.txt", "ours\n"); try t.write("collision", "regular file\n")
        try await t.commitAll("Current files")
        let before = try await PreviewRepoState.capture(t)
        let preview = try await t.repo.mergePreview(source: "feature")
        XCTAssertTrue(preview.result.hasConflicts)
        XCTAssertTrue(preview.result.diagnostics.contains { $0.kind.contains("file/directory") })
        XCTAssertTrue(preview.result.diagnostics.contains { $0.kind.contains("contents") })
        XCTAssertTrue(preview.result.stages.contains { $0.path == GitPath("added.txt") && $0.stage == 2 })
        XCTAssertTrue(preview.result.stages.contains { $0.path.display.hasPrefix("collision~") })
        let after = try await PreviewRepoState.capture(t)
        XCTAssertEqual(before, after)
    }

    func testRenameRenameKeepsAllRelatedPaths() async throws {
        let t = try await TempRepo()
        try await t.repo.createBranch("feature")
        try await t.g("mv", "a.txt", "incoming.txt"); try await t.commitAll("Incoming rename")
        try await t.repo.checkout("main")
        try await t.g("mv", "a.txt", "ours.txt"); try await t.commitAll("Current rename")
        let preview = try await t.repo.mergePreview(source: "feature")
        let diagnostic = try XCTUnwrap(preview.result.diagnostics.first { $0.kind.contains("rename/rename") })
        XCTAssertEqual(Set(diagnostic.paths), [GitPath("a.txt"), GitPath("incoming.txt"), GitPath("ours.txt")])
        XCTAssertEqual(Set(preview.result.stages.map(\.path)), [GitPath("a.txt"), GitPath("incoming.txt"), GitPath("ours.txt")])
    }

    func testSymlinkAndExecutableModeAreInspectedAsObjects() async throws {
        let t = try await TempRepo()
        try FileManager.default.createSymbolicLink(atPath: t.dir.appendingPathComponent("link").path, withDestinationPath: "private-target")
        try await t.commitAll("Base symlink")
        try await t.repo.createBranch("feature")
        try await t.g("rm", "link")
        try FileManager.default.createSymbolicLink(atPath: t.dir.appendingPathComponent("link").path, withDestinationPath: "incoming-target")
        try await t.g("add", "link")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: t.dir.appendingPathComponent("a.txt").path)
        try await t.g("update-index", "--chmod=+x", "a.txt")
        try await t.repo.commit(message: "Change link and executable mode")
        try await t.repo.checkout("main")
        let preview = try await t.repo.mergePreview(source: "feature")
        let link = try XCTUnwrap(preview.files.first { $0.path == GitPath("link") })
        let file = try await t.repo.mergePreviewFile(preview, file: link)
        XCTAssertEqual(file.result.mode, "120000")
        XCTAssertEqual(file.result.text, "incoming-target")
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: t.dir.appendingPathComponent("link").path), "private-target")
        XCTAssertTrue(preview.files.contains { $0.path == GitPath("a.txt") && $0.newMode == "100755" })
    }

    func testGitlinkConflictLoadsMetadataWithoutReadingCommitAsBlob() async throws {
        let t = try await TempRepo()
        let base = try await t.repo.resolveCommit("HEAD")
        let tree = try await t.g("rev-parse", "HEAD^{tree}").trimmingCharacters(in: .whitespacesAndNewlines)
        let left = try await t.g("commit-tree", tree, "-p", base.value, "-m", "Left link").trimmingCharacters(in: .whitespacesAndNewlines)
        let right = try await t.g("commit-tree", tree, "-p", base.value, "-m", "Right link").trimmingCharacters(in: .whitespacesAndNewlines)
        try await t.g("update-index", "--add", "--cacheinfo", "160000", base.value, "vendor/lib")
        try await t.repo.commit(message: "Base gitlink")
        try await t.repo.createBranch("feature")
        try await t.g("update-index", "--cacheinfo", "160000", right, "vendor/lib")
        try await t.repo.commit(message: "Incoming gitlink")
        try await t.repo.checkout("main")
        try await t.g("update-index", "--cacheinfo", "160000", left, "vendor/lib")
        try await t.repo.commit(message: "Current gitlink")
        let preview = try await t.repo.mergePreview(source: "feature")
        XCTAssertTrue(preview.result.hasConflicts)
        let change = try XCTUnwrap(preview.files.first { $0.path == GitPath("vendor/lib") })
        let file = try await t.repo.mergePreviewFile(preview, file: change)
        XCTAssertEqual(file.ours.mode, "160000"); XCTAssertEqual(file.theirs.mode, "160000")
        XCTAssertEqual(file.ours.object?.value, left); XCTAssertNil(file.ours.payload.data)
    }

    func testChangedConfigAndAttributesInvalidateApplyAndCustomStrategyIsRejected() async throws {
        let t = try await previewDivergence()
        let preview = try await t.repo.mergePreview(source: "feature")
        try await t.g("config", "merge.conflictStyle", "diff3")
        do { try await t.repo.mergeValidatedPreview(preview); XCTFail("Expected changed context") }
        catch GitInspectionError.stalePreview { }
        try await t.g("config", "pull.twohead", "resolve")
        let before = try await PreviewRepoState.capture(t)
        do { _ = try await t.repo.mergePreview(source: "feature"); XCTFail("Expected unsupported strategy") }
        catch GitInspectionError.unsupported { }
        let after = try await PreviewRepoState.capture(t)
        XCTAssertEqual(before, after)
        try await t.g("config", "--unset", "pull.twohead")
        try await t.g("config", "merge.keep-current.driver", "true")
        try t.write(".gitattributes", "greeting.txt merge=keep-current\n")
        try await t.commitAll("Custom driver attributes")
        let custom = try await t.repo.mergePreview(source: "feature")
        XCTAssertFalse(custom.result.hasConflicts)
        let marker = try await t.repo.snapshotTree(custom.result.tree, path: GitPath("greeting.txt"))
        let data = try await t.repo.snapshotBlob(marker.first?.object)
        XCTAssertEqual(data.data, Data("first\nmain\nlast\n".utf8))
    }

    func testDetachedAndUnrelatedRepositoriesNeverBecomeApplicablePreviews() async throws {
        let t = try await previewDivergence()
        try await t.g("checkout", "--detach")
        let detached = try await t.repo.mergePreview(source: "feature")
        XCTAssertNil(detached.identity.targetBranch); XCTAssertFalse(detached.canMerge)
        do { _ = try await t.repo.mergePreview(source: "missing-ref"); XCTFail("Expected invalid ref") }
        catch is GitError { }
        try await t.g("checkout", "--orphan", "unrelated")
        try await t.g("rm", "-rf", "."); try t.write("other.txt", "other\n"); try await t.commitAll("Unrelated root")
        do { _ = try await t.repo.mergePreview(source: "feature"); XCTFail("Expected unrelated history refusal") }
        catch is GitError { }
    }
}
