import XCTest
@testable import Graph

final class LocalGitReaderTests: XCTestCase {
    func testFreshHeadAndCommitMatchGit() async throws {
        let t = try await TempRepo(initialFiles: [:])
        let reader = LocalGitReader(directory: t.dir)
        XCTAssertNil(reader.headSHA())
        try t.write("a.txt", "a")
        try await t.commitAll("First paragraph\ncontinued\n\nBody\n\nMore")
        let sha = try await t.g("rev-parse", "HEAD").trimmingCharacters(in: .newlines)
        XCTAssertEqual(reader.headSHA(), sha)
        let first = try await t.repo.log(limit: 1, all: false).first
        XCTAssertEqual(reader.commit(sha), first)

        try t.write("a.txt", "b")
        try await t.commitAll("Second")
        let second = try await t.repo.log(limit: 1, all: false).first
        XCTAssertEqual(reader.commit("HEAD"), second)
        try await t.g("checkout", "--detach", sha)
        XCTAssertEqual(reader.headSHA(), sha)
        XCTAssertNil(reader.commit("HEAD~1"))
    }

    func testIndexAndPackedCommitBlobs() async throws {
        let path = "dir/a : 😀.bin"
        let t = try await TempRepo(initialFiles: [path: "old", "empty": ""])
        let reader = LocalGitReader(directory: t.dir)
        let sha = try XCTUnwrap(reader.headSHA())
        try await t.g("gc", "--quiet")
        let bytes = Data([0, 255, 13, 10])
        try bytes.write(to: t.dir.appendingPathComponent(path))
        try await t.g("add", "--", path)
        try t.write(path, "unstaged")
        XCTAssertEqual(reader.blob(path: path, revision: sha, maxBytes: 3), .bytes(Data("old".utf8)))
        XCTAssertEqual(reader.blob(path: "empty", revision: "HEAD", maxBytes: 0), .bytes(Data()))
        let index = try await t.repo.fileBlob(path: path, revision: ":", maxBytes: 4)
        XCTAssertEqual(index.data, bytes)
        XCTAssertEqual(index.sha256, BinarySideData.sha256Hex(of: bytes))
        XCTAssertEqual(reader.blob(path: path, revision: ":", maxBytes: 3), .tooLarge(4))
        let limited = try await t.repo.fileBlob(path: path, revision: ":", maxBytes: 3)
        XCTAssertTrue(limited.isTooLargeForPreview)
        XCTAssertEqual(limited.byteSize, 4)
        XCTAssertNil(limited.data)
        XCTAssertNil(limited.sha256)
        try await t.g("add", "--", path)
        XCTAssertEqual(reader.blob(path: path, revision: ":", maxBytes: 100), .bytes(Data("unstaged".utf8)))
        let missing = try await t.repo.fileBlob(path: "missing", revision: sha)
        XCTAssertEqual(missing, .missing)
    }

    func testFallbackForRevisionsAndReplacedObjects() async throws {
        let t = try await TempRepo()
        let reader = LocalGitReader(directory: t.dir)
        let first = try XCTUnwrap(reader.headSHA())
        try t.write("a.txt", "two")
        try await t.commitAll("second")
        let previous = try await t.repo.fileBlob(path: "a.txt", revision: "HEAD~1")
        XCTAssertEqual(previous.data, Data("one\n".utf8))
        try await t.g("replace", first, "HEAD")
        XCTAssertNil(reader.commit(first))
        XCTAssertNil(reader.blob(path: "a.txt", revision: first, maxBytes: 100))
        let replaced = try await t.repo.fileBlob(path: "a.txt", revision: first)
        XCTAssertEqual(replaced.data, Data("two".utf8))
    }

    func testLinkedWorktreeAndConflictStages() async throws {
        let t = try await TempRepo()
        let other = t.root.appendingPathComponent("other")
        try await t.g("worktree", "add", "-b", "other", other.path)
        let linked = LocalGitReader(directory: other)
        try t.write("a.txt", "ours")
        try await t.commitAll("ours")
        let git = GitRunner(workingDirectory: other)
        try "theirs".write(to: other.appendingPathComponent("a.txt"), atomically: true, encoding: .utf8)
        try await git.run(["commit", "-am", "theirs"])
        let theirs = try await git.run(["rev-parse", "HEAD"]).trimmingCharacters(in: .newlines)
        XCTAssertEqual(linked.headSHA(), theirs)
        XCTAssertEqual(linked.blob(path: "a.txt", revision: ":", maxBytes: 100), .bytes(Data("theirs".utf8)))
        try await t.git.run(["merge", "other"], allowedExitCodes: [1])
        let reader = LocalGitReader(directory: t.dir)
        for (stage, text) in [(":1:", "one\n"), (":2:", "ours"), (":3:", "theirs")] {
            XCTAssertEqual(reader.blob(path: "a.txt", revision: stage, maxBytes: 100), .bytes(Data(text.utf8)))
            let contents = try await t.repo.fileContents(path: "a.txt", revision: stage)
            XCTAssertEqual(contents, text)
        }
        try t.write("a.txt", "resolved")
        try await t.commitAll("merge")
        let expected = try await t.repo.log(limit: 1, all: false).first
        XCTAssertEqual(reader.commit("HEAD"), expected)
        XCTAssertEqual(expected?.parents.count, 2)
    }

    func testLocalReadTimings() async throws {
        guard ProcessInfo.processInfo.environment["GRAPH_GIT_PERF"] == "1" else {
            throw XCTSkip("Set TEST_RUNNER_GRAPH_GIT_PERF=1 to compare warm local reads")
        }
        let t = try await TempRepo(initialFiles: ["a.txt": String(repeating: "abc\n", count: 16384)])
        let sha = try XCTUnwrap(LocalGitReader(directory: t.dir).headSHA())
        let spec = sha + ":a.txt"
        func median(_ work: () async throws -> Void) async throws -> Double {
            try await work()
            var times = [Double]()
            for _ in 0..<31 {
                let start = DispatchTime.now().uptimeNanoseconds
                try await work()
                times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
            }
            return times.sorted()[15]
        }
        let cli = try await median {
            try await t.g("rev-parse", "HEAD")
            _ = try await t.repo.log(limit: 1, all: false, ref: sha)
            try await t.git.run(["cat-file", "--batch-check=%(objecttype) %(objectsize)"], stdin: spec + "\n")
            let bytes = try await t.git.runData(["show", spec])
            _ = BinarySideData.sha256Hex(of: bytes)
        }
        let local = try await median {
            _ = try await t.repo.headSHA()
            _ = try await t.repo.commit(sha)
            _ = try await t.repo.fileBlob(path: "a.txt", revision: sha)
        }
        print("Local Git median (ms): CLI \(cli), libgit2 \(local)")
    }
}
