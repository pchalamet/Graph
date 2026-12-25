import XCTest
@testable import Graph

final class SnapshotInspectionTests: XCTestCase {
    func testTypedObjectsIgnoreWorkingFilesAndRoundTripWindowRequests() async throws {
        let t = try await TempRepo(initialFiles: ["hello \nworld.txt": "before\n"])
        let oldTree = try await t.g("rev-parse", "HEAD^{tree}").trimmingCharacters(in: .whitespacesAndNewlines)
        let oldBlob = try await t.g("rev-parse", "HEAD:hello \nworld.txt").trimmingCharacters(in: .whitespacesAndNewlines)
        try t.write("hello \nworld.txt", "after\n"); try await t.commitAll("After")
        let newBlob = try await t.g("rev-parse", "HEAD:hello \nworld.txt").trimmingCharacters(in: .whitespacesAndNewlines)
        try t.write("hello \nworld.txt", "LOCAL MUST NEVER APPEAR\n")
        let a = DiffSide(revision: .tree(oldTree), path: "hello \nworld.txt")
        let b = DiffSide(revision: .blob(newBlob), path: "hello \nworld.txt")
        let blob = try await DiffLoader.blob(a, repo: t.repo)
        XCTAssertEqual(blob.data, Data("before\n".utf8))
        let direct = try await DiffLoader.blob(DiffSide(revision: .blob(oldBlob), path: "unrelated"), repo: t.repo)
        XCTAssertEqual(direct.data, blob.data)
        let patch = try await t.repo.diff(.snapshots(a: a, b: b), context: 3)
        XCTAssertTrue(patch.contains("-before")); XCTAssertTrue(patch.contains("+after"))
        XCTAssertFalse(patch.contains("LOCAL MUST NEVER APPEAR"))
        for source: DiffSource in [.workingTree(path: "x"), .staged(path: "x"), .commit(sha: "HEAD", path: "x"),
                                   .snapshots(a: a, b: b)] {
            let data = try JSONEncoder().encode(source)
            XCTAssertEqual(try JSONDecoder().decode(DiffSource.self, from: data), source)
        }
        XCTAssertNil(a.revision.commitID)
        let limited = try await t.repo.snapshotBlob(GitObjectID(oldBlob), maxBytes: 1)
        XCTAssertTrue(limited.isTooLargeForPreview); XCTAssertNil(limited.data)
    }

    func testAlignedRowsPreserveEverySideAndUseActualGitMarkers() async throws {
        let t = try await previewDivergence()
        let snapshot = try await t.repo.mergePreview(source: "feature")
        let file = try await t.repo.mergePreviewFile(snapshot, file: XCTUnwrap(snapshot.files.first))
        let document = InspectionDocument.merge(file)
        for (index, text) in [file.ours.text!, file.result.text!, file.theirs.text!].enumerated() {
            let cells = document.rows.map { $0.cells[index] }.filter { $0.number != nil }
            XCTAssertEqual(cells.map(\.text), InspectionDocument.lines(text))
            XCTAssertEqual(cells.compactMap(\.number), Array(1...cells.count))
        }
        XCTAssertFalse(document.changeRows.isEmpty)
        XCTAssertTrue(document.rows.contains { $0.cells[1].kind == .conflict })
        let base = InspectionDocument.merge(file, showBase: true)
        XCTAssertEqual(base.rows.map { $0.cells[0] }.filter { $0.number != nil }.map(\.text), ["first", "base", "last"])
    }

    func testLargeDisplayLimitsAreExplicitWithoutChangingSource() {
        let long = String(repeating: "界", count: 50_000)
        let document = InspectionDocument.patch(long + "\n" + String(repeating: "+line\n", count: 21_000))
        XCTAssertEqual(document.rows.count, InspectionDocument.maximumRows)
        XCTAssertLessThan(document.rows[0].cells[0].text.count, 4_200)
        XCTAssertTrue(document.notice?.contains("shortened") == true)
        XCTAssertTrue(document.notice?.contains("first") == true)
        XCTAssertEqual(long.count, 50_000)
    }

    func testMissingPromisorObjectNeverRunsRemoteHelper() async throws {
        let t = try await TempRepo()
        let oid = try await t.g("hash-object", "-w", "--stdin")
        let object = try XCTUnwrap(GitObjectID(oid.trimmingCharacters(in: .whitespacesAndNewlines)))
        let path = t.dir.appendingPathComponent(".git/objects/\(object.value.prefix(2))/\(object.value.dropFirst(2))")
        try FileManager.default.removeItem(at: path)
        try await t.g("config", "remote.origin.promisor", "true")
        let marker = t.root.appendingPathComponent("FETCH_ATTEMPTED")
        try await t.g("config", "remote.origin.url", "ext::/usr/bin/touch \(marker.path)")
        try await t.g("config", "protocol.ext.allow", "always")
        do { _ = try await t.repo.snapshotBlob(object); XCTFail("Expected missing local object") }
        catch is GitError { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: marker.path))
        _ = try await t.git.runResult(["cat-file", "blob", object.value], environment: ["GIT_NO_LAZY_FETCH": "0"], timeout: 5)
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path), "The control must demonstrate an attempted fetch without the guard")
    }

    func testLargeObjectDiffFailureDoesNotFallBackToExpensiveLineMatching() async throws {
        let t = try await TempRepo()
        let old = try await t.git.runData(["hash-object", "-w", "--stdin"], stdin: Data(String(repeating: "before\n", count: 21_000).utf8))
        let new = try await t.git.runData(["hash-object", "-w", "--stdin"], stdin: Data(String(repeating: "after\n", count: 21_000).utf8))
        let executable = t.root.appendingPathComponent("git-failing-diff")
        let script = """
        #!/bin/sh
        for arg in "$@"; do
            if [ "$arg" = --no-index ]; then
                echo 'intentional snapshot diff failure' >&2
                exit 128
            fi
        done
        exec /usr/bin/git "$@"

        """
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let repo = GitRepository(url: t.dir, gitExecutable: executable.path)
        func side(_ data: Data) -> DiffSide {
            DiffSide(revision: .blob(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)), path: "a.txt")
        }
        let result = await DiffLoader.load(repo: repo, a: side(old), b: side(new), ignoreWhitespace: false)
        guard case .failed(let error) = result else { return XCTFail("Expected explicit Git failure") }
        XCTAssertTrue(error.contains("intentional snapshot diff failure"))
    }
}

@MainActor
final class MergePreviewLifecycleTests: XCTestCase {
    func testNewInputAndCancellationCannotPublishOldPreview() async throws {
        let t = try await previewDivergence()
        let model = MergePreviewViewModel(repo: t.repo, sourceRef: "missing")
        model.reload()
        model.sourceRef = "feature"; model.reload()
        try await waitUntil { !model.isLoading && !model.isLoadingFile }
        XCTAssertEqual(model.snapshot?.identity.sourceRef, "feature")
        XCTAssertNotNil(model.document)
        model.sourceRef = "HEAD" // Editing the field invalidates Merge before a refresh.
        XCTAssertFalse(model.inputMatches)
        model.reload(); model.cancel()
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertNil(model.snapshot)
    }

    func testObjectDiffCannotEnableHunkWritesOrBlame() async throws {
        let t = try await TempRepo()
        let tree = try await t.g("rev-parse", "HEAD^{tree}").trimmingCharacters(in: .whitespacesAndNewlines)
        let side = DiffSide(revision: .tree(tree), path: "a.txt")
        let model = DiffViewModel(repo: t.repo, source: .snapshots(a: side, b: side), hunkEditing: true, showBlame: true)
        XCTAssertFalse(model.hunkEditing); XCTAssertFalse(model.showBlame)
        XCTAssertTrue(model.source.isObjectSnapshot)
    }

    func testApplyUsesOriginatingStoreAndRejectsDoubleSubmit() async throws {
        let first = try await TempRepo(), second = try await TempRepo()
        try await first.repo.createBranch("feature")
        try first.write("incoming.txt", "incoming\n"); try await first.commitAll("Incoming")
        try await first.repo.checkout("main")
        let snapshot = try await first.repo.mergePreview(source: "feature")
        let store = RepositoryStore(repo: first.repo)
        store.status = try await first.repo.status(); store.headSHA = snapshot.identity.target.value
        let otherHead = try await second.repo.headSHA()
        let apply = Task { await store.applyMergePreview(snapshot) }
        await Task.yield()
        let duplicate = await store.applyMergePreview(snapshot)
        XCTAssertFalse(duplicate)
        let success = await apply.value
        XCTAssertTrue(success)
        let newHead = try await first.repo.headSHA(), unchanged = try await second.repo.headSHA()
        XCTAssertEqual(newHead, snapshot.identity.source.value)
        XCTAssertEqual(unchanged, otherHead)
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(5)
        while !predicate(), Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(predicate(), "Timed out waiting for the inspection model")
    }
}
