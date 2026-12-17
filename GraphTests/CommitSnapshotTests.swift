import XCTest
@testable import Graph

final class CommitSnapshotTests: XCTestCase {
    @MainActor
    func testCommitPreviewReusesDiffAndPreservesRename() async throws {
        let temp = try await TempRepo(initialFiles: ["first": "a\nb\nc\n", "second": "before"])
        try await temp.g("mv", "first", "renamed")
        try temp.write("renamed", "a\nb\nc\nd\n")
        try temp.write("second", "after")
        try await temp.commitAll("rename and edit")
        let comparison = await DiffLoader.CommitComparison.load("HEAD", repo: temp.repo)
        let first = DiffSource.commit(sha: comparison.sha, path: "renamed")
        let model = DiffViewModel(repo: temp.repo, source: first, comparison: comparison)
        func waitForDiff() async throws {
            for _ in 0..<300 where model.isLoading { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(model.isLoading)
        }
        model.start()
        try await waitForDiff()
        let id = try XCTUnwrap(model.document?.id)
        XCTAssertEqual(model.sideA.path, "first")
        model.setSource(.commit(sha: comparison.sha, path: "second"))
        try await waitForDiff()
        XCTAssertNotEqual(model.document?.id, id)
        model.setSource(first)
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.document?.id, id)
        XCTAssertEqual(model.sideA.path, "first")
        XCTAssertEqual(model.sideB.path, "renamed")
        model.ignoreWhitespace.toggle()
        try await waitForDiff()
        XCTAssertNotEqual(model.document?.id, id)
    }

    @MainActor
    func testFilePreviewPublishesPlainTextOnceAndIgnoresStaleColors() async throws {
        let data = Data("\tlet n = 123 // \(UUID())\n".utf8)
        var early: DiffDocument?
        let result = try await DiffDocument.filePreview(data, path: "a.swift", tabWidth: 4, highlight: true) {
            early = $0
        }
        let plain = try XCTUnwrap(early)
        let colored = try XCTUnwrap(result)
        XCTAssertNil(plain.unified.rows.first?.right?.syntax)
        XCTAssertFalse(colored.unified.rows.first?.right?.syntax?.isEmpty ?? true)
        XCTAssertEqual(plain.unified.rows.first?.right?.text, colored.unified.rows.first?.right?.text)
        let cached = try await DiffDocument.filePreview(data, path: "a.swift", tabWidth: 2, highlight: true) { _ in
            XCTFail("Already highlighted files should display in one pass")
        }
        XCTAssertEqual(cached?.unified.rows.first?.right?.syntax?.first?.start, 2)
        let temp = try await TempRepo()
        let model = DiffViewModel(repo: temp.repo, source: .commit(sha: "abc", path: "a.swift"))
        model.displayFile(plain, sha: "abc", path: "a.swift")
        model.horizontalOffset = 18
        model.applyFileSyntax(colored, replacing: plain.id)
        XCTAssertEqual(model.document?.id, colored.id)
        XCTAssertEqual(model.horizontalOffset, 18)
        let next = try XCTUnwrap(cached)
        model.displayFile(next, sha: "abc", path: "b.swift")
        model.applyFileSyntax(colored, replacing: plain.id)
        XCTAssertEqual(model.document?.id, next.id)
    }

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
        let rows = CommitFileDisplayRow.build(from: snapshot.files)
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
