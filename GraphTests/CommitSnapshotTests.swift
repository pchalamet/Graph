import XCTest
@testable import Graph

final class CommitSnapshotTests: XCTestCase {
    @MainActor
    func testFilePreviewBlamesSelectedRevisionAcrossFiles() async throws {
        let t = try await TempRepo(initialFiles: ["a.swift": "let a = 1\n", "sub/b.txt": "one\ntwo\n"])
        let sha = try await t.g("rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        try t.write("a.swift", "let a = 42\n")
        try await t.commitAll("newer")
        try t.write("sub/b.txt", "working copy")
        let request = DiffWindowRequest.file(repoPath: t.dir.path, sha: sha, path: "a.swift")
        XCTAssertTrue(request.showsFile)
        XCTAssertEqual(try JSONDecoder().decode(DiffWindowRequest.self, from: JSONEncoder().encode(request)), request)
        let model = DiffViewModel(repo: t.repo, source: request.source)
        for (path, expected) in [("a.swift", ["let a = 1"]), ("sub/b.txt", ["one", "two"])] {
            let blob = try await t.repo.fileBlob(path: path, revision: sha)
            let preview = try await DiffDocument.filePreview(XCTUnwrap(blob.data), path: path, tabWidth: 4, highlight: true)
            let doc = try XCTUnwrap(preview)
            model.displayFile(doc, sha: sha, path: path)
            XCTAssertTrue(doc.blocks.isEmpty)
            XCTAssertEqual(doc.unified.rows.compactMap { $0.right?.text }, expected)
            XCTAssertNil(model.blameDocument)
            model.showBlame = true
            for _ in 0..<300 where model.isLoadingBlame { try await Task.sleep(for: .milliseconds(10)) }
            let blame = try XCTUnwrap(model.blameDocument)
            XCTAssertEqual(blame.path, path)
            XCTAssertEqual(blame.revision, sha)
            XCTAssertEqual(blame.lineCount, expected.count)
            XCTAssertEqual(blame.line(at: 1)?.commitSHA, sha)
        }
    }

    func testSnapshotUsesCommitEvenAfterCheckoutChanges() async throws {
        let t = try await TempRepo(initialFiles: ["src/a b.txt": "old", ".config": "fixed"])
        let sha = try await t.g("rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        try t.write("src/a b.txt", "new")
        try t.write("extra", "later")
        try await t.commitAll("new version")
        try t.write("src/a b.txt", "working copy")
        let snapshot = try await t.repo.snapshot(sha)
        XCTAssertEqual(Set(snapshot.files.map(\.path)), ["src/a b.txt", ".config"])
        let rows = CommitFileDisplayRow.build(from: snapshot.files, mode: .tree)
        XCTAssertEqual(rows.first, .folder(name: "src", fullPath: "src", depth: 0))
        let blob = try await t.repo.fileBlob(path: "src/a b.txt", revision: sha)
        XCTAssertEqual(blob.data, Data("old".utf8))
        XCTAssertEqual(try t.read("src/a b.txt"), "working copy")
    }

    func testCommitComparisonHandlesRootRenameAndDeletion() async throws {
        let t = try await TempRepo(initialFiles: ["a": "original", "b": "deleted"])
        let root = await DiffLoader.CommitComparison.load("HEAD", repo: t.repo)
        XCTAssertEqual(root.sides(path: "a").0.revision, .empty)
        try await t.g("mv", "a", "new")
        try await t.g("rm", "b")
        try await t.commitAll("rename and delete")
        let changes = await DiffLoader.CommitComparison.load("HEAD", repo: t.repo)
        XCTAssertEqual(Set(changes.files.map(\.path)), ["new", "b"])
        XCTAssertEqual(changes.sides(path: "new").0, DiffSide(revision: .commit(root.sha), path: "a"))
        XCTAssertEqual(changes.sides(path: "b").1, DiffSide(revision: .commit(changes.sha), path: "b"))
    }
}
