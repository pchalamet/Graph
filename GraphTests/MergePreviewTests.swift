import XCTest
@testable import Graph

struct PreviewRepoState: Equatable {
    let head: String
    let refs: Data
    let index: Data
    let files: [String: Data]
    let markers: [String: Data]

    static func capture(_ t: TempRepo) async throws -> Self {
        var files: [String: Data] = [:]
        // atPath supplies relative names. URL enumeration on macOS can expand /var to /private/var
        // for children even when resolvingSymlinksInPath leaves the root spelling unchanged.
        let enumerator = FileManager.default.enumerator(atPath: t.dir.path)!
        for case let path as String in enumerator {
            if path == ".git" { enumerator.skipDescendants(); continue }
            let file = t.dir.appendingPathComponent(path)
            if (try file.resourceValues(forKeys: [.isRegularFileKey])).isRegularFile == true {
                files[path] = try Data(contentsOf: file)
            }
        }
        var markers: [String: Data] = [:]
        for name in ["MERGE_HEAD", "AUTO_MERGE", "CHERRY_PICK_HEAD", "REVERT_HEAD", "MERGE_MSG"] {
            if let bytes = try? Data(contentsOf: t.dir.appendingPathComponent(".git/" + name)) { markers[name] = bytes }
        }
        return Self(head: try await t.g("rev-parse", "HEAD"), refs: try await t.git.runData(["show-ref"]),
                    index: try Data(contentsOf: t.dir.appendingPathComponent(".git/index")), files: files, markers: markers)
    }
}

func previewDivergence(path: String = "greeting.txt", objectFormat: String? = nil) async throws -> TempRepo {
    let t = try await TempRepo(initialFiles: [path: "first\nbase\nlast\n"], objectFormat: objectFormat)
    try await t.repo.createBranch("feature")
    try t.write(path, "first\nfeature\nlast\n")
    try await t.commitAll("Feature greeting")
    try await t.repo.checkout("main")
    try t.write(path, "first\nmain\nlast\n")
    try await t.commitAll("Main greeting")
    return t
}

final class MergePreviewTests: XCTestCase {
    func testPreviewPreservesDirtyCheckoutAndLoadsGitResultStages() async throws {
        let t = try await previewDivergence(path: "hello \nworld.txt")
        try t.write("local.txt", "staged\n")
        try await t.g("add", "local.txt")
        try t.write("local.txt", "unstaged\n")
        try t.write("untracked.txt", "keep\n")
        let before = try await PreviewRepoState.capture(t)
        XCTAssertEqual(Set(before.files.keys), ["hello \nworld.txt", "local.txt", "untracked.txt"])
        let preview = try await t.repo.mergePreview(source: "feature")
        let after = try await PreviewRepoState.capture(t)
        XCTAssertEqual(before, after)
        XCTAssertTrue(preview.result.hasConflicts)
        XCTAssertEqual(preview.topology, .mergeCommit)
        XCTAssertEqual(Set(preview.result.stages.map(\.stage)), [1, 2, 3])
        let file = try XCTUnwrap(preview.files.first { $0.path == GitPath("hello \nworld.txt") })
        let loaded = try await t.repo.mergePreviewFile(preview, file: file)
        XCTAssertEqual(loaded.ours.text, "first\nmain\nlast\n")
        XCTAssertEqual(loaded.theirs.text, "first\nfeature\nlast\n")
        XCTAssertEqual(loaded.base?.text, "first\nbase\nlast\n")
        XCTAssertTrue(try XCTUnwrap(loaded.result.text).contains("<<<<<<<"))
    }

    func testCleanMergePreviewAndApplyUseGitMergeIncludingHook() async throws {
        let t = try await TempRepo()
        try await t.repo.createBranch("feature")
        try t.write("incoming.txt", "feature\n"); try await t.commitAll("Incoming")
        try await t.repo.checkout("main")
        try t.write("main.txt", "main\n"); try await t.commitAll("Main")
        let before = try await PreviewRepoState.capture(t)
        let preview = try await t.repo.mergePreview(source: "feature")
        XCTAssertFalse(preview.result.hasConflicts)
        XCTAssertEqual(preview.topology, .mergeCommit)
        XCTAssertEqual(preview.files.map(\.path), [GitPath("incoming.txt")])
        let afterPreview = try await PreviewRepoState.capture(t)
        XCTAssertEqual(before, afterPreview)
        let hook = t.dir.appendingPathComponent(".git/hooks/pre-merge-commit")
        try "#!/bin/sh\nprintf yes > .git/preview-hook-ran\n".write(to: hook, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
        try await t.repo.mergeValidatedPreview(preview)
        XCTAssertEqual(try t.read("incoming.txt"), "feature\n")
        XCTAssertEqual(try String(contentsOf: t.dir.appendingPathComponent(".git/preview-hook-ran"), encoding: .utf8), "yes")
        let commit = try await t.repo.commit("HEAD")
        XCTAssertEqual(commit?.parents, [preview.identity.target.value, preview.identity.source.value])
    }

    func testTopologyRespectsRepositoryModeAndBranchOverrides() async throws {
        let t = try await TempRepo()
        try await t.repo.createBranch("feature")
        try t.write("incoming.txt", "incoming\n"); try await t.commitAll("Incoming")
        try await t.repo.checkout("main")
        let automatic = try await t.repo.mergePreview(source: "feature")
        XCTAssertEqual(automatic.topology, .fastForward)
        let noFF = try await t.repo.mergePreview(source: "feature", intent: .noFastForward)
        XCTAssertEqual(noFF.topology, .mergeCommit)
        try await t.g("config", "merge.ff", "false")
        let configured = try await t.repo.mergePreview(source: "feature")
        XCTAssertEqual(configured.topology, .mergeCommit)
        try await t.g("config", "branch.main.mergeOptions", "--ff")
        let branchOverride = try await t.repo.mergePreview(source: "feature")
        XCTAssertEqual(branchOverride.topology, .fastForward)
        try t.write("main.txt", "main\n"); try await t.commitAll("Diverge")
        let blocked = try await t.repo.mergePreview(source: "feature", intent: .fastForwardOnly)
        XCTAssertEqual(blocked.topology, .fastForwardBlocked)
        XCTAssertFalse(blocked.canMerge)
        let same = try await t.repo.mergePreview(source: "HEAD")
        XCTAssertEqual(same.topology, .upToDate)
    }

    func testApplyRejectsStaleSourceAndDirtyWorkingTree() async throws {
        let t = try await previewDivergence()
        let preview = try await t.repo.mergePreview(source: "feature")
        try await t.g("branch", "-f", "feature", "HEAD")
        let before = try await PreviewRepoState.capture(t)
        do { try await t.repo.mergeValidatedPreview(preview); XCTFail("Expected stale preview") }
        catch GitInspectionError.stalePreview { }
        let after = try await PreviewRepoState.capture(t)
        XCTAssertEqual(before, after)
        let current = try await t.repo.mergePreview(source: "HEAD~1")
        try t.write("greeting.txt", "local edits\n")
        do { try await t.repo.mergeValidatedPreview(current); XCTFail("Expected refusal") }
        catch is GitInspectionError { }
        XCTAssertEqual(try t.read("greeting.txt"), "local edits\n")
    }

    func testActualConflictedMergeHandsOffToExistingOperationModel() async throws {
        let t = try await previewDivergence()
        let preview = try await t.repo.mergePreview(source: "feature")
        do { try await t.repo.mergeValidatedPreview(preview); XCTFail("Git must pause on conflicts") }
        catch let error as GitError { XCTAssertEqual(error.status, 1) }
        let operation = try await t.repo.currentOperation()
        XCTAssertEqual(operation, .merge)
        let status = try await t.repo.status()
        XCTAssertEqual(status.conflicted.map(\.path), ["greeting.txt"])
    }
}
