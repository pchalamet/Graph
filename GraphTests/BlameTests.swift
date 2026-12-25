import XCTest
@testable import Graph

final class BlameTests: XCTestCase {
    private func temporaryRepo() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("blame-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func git(_ args: [String], in dir: URL) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-c", "user.name=Alice", "-c", "user.email=alice@example.com", "-c", "commit.gpgsign=false"] + args
        p.currentDirectoryURL = dir
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "git \(args.joined(separator: " ")) failed")
    }

    func testPorcelainParserHandlesRepeatedCommitsPreviousAndUncommitted() {
        let sha1 = String(repeating: "a", count: 40)
        let sha2 = String(repeating: "b", count: 40)
        let zero = BlameCommit.uncommittedSHA

        let raw = """
        \(sha1) 1 1 2
        author Alice Smith
        author-mail <alice@example.com>
        author-time 1700000000
        author-tz +0000
        committer Alice Smith
        committer-mail <alice@example.com>
        committer-time 1700000000
        committer-tz +0000
        summary Initial commit
        boundary
        filename old.swift
        \tlet a = 1
        \(sha1) 2 2
        filename old.swift
        \tlet b = 2
        \(sha2) 3 3 1
        author Bob Jones
        author-mail <bob@example.com>
        author-time 1700100000
        author-tz +0000
        committer Bob Jones
        committer-mail <bob@example.com>
        committer-time 1700100000
        committer-tz +0000
        summary Refactor line 3
        previous \(sha1) old.swift
        filename new.swift
        \tlet c = 3
        \(zero) 4 4 1
        author Not Committed Yet
        author-mail <not.committed.yet>
        author-time 1700200000
        author-tz +0000
        summary Version of new.swift from working tree
        filename new.swift
        \tlet d = 4
        """

        let doc = BlameParser.parse(raw, path: "new.swift", revision: nil)
        XCTAssertEqual(doc.lineCount, 4)
        XCTAssertEqual(doc.commits.count, 3)

        let c1 = doc.commit(forLine: 1)
        XCTAssertEqual(c1?.authorName, "Alice Smith")
        XCTAssertEqual(c1?.compactAuthor, "Alice S.")
        XCTAssertEqual(c1?.authorEmail, "alice@example.com")
        XCTAssertEqual(c1?.summary, "Initial commit")
        XCTAssertTrue(c1?.isBoundary == true)
        XCTAssertEqual(doc.commit(forLine: 2)?.sha, sha1)

        let c2 = doc.commit(forLine: 3)
        XCTAssertEqual(c2?.authorName, "Bob Jones")
        XCTAssertEqual(c2?.previousSHA, sha1)
        XCTAssertEqual(c2?.previousFilename, "old.swift")
        XCTAssertEqual(doc.line(at: 3)?.filename, "new.swift")

        let cUncommitted = doc.commit(forLine: 4)
        XCTAssertTrue(cUncommitted?.isUncommitted == true)
        XCTAssertEqual(cUncommitted?.compactAuthor, "Uncommitted")

        // Age ratios: oldest = 0, newest = 1, uncommitted = 1.
        XCTAssertEqual(doc.ageRatio(for: sha1), 0.0, accuracy: 0.001)
        XCTAssertEqual(doc.ageRatio(for: sha2), 1.0, accuracy: 0.001)
        XCTAssertEqual(doc.ageRatio(for: zero), 1.0, accuracy: 0.001)
    }

    func testBlameCacheEvictsOldestEntries() async {
        let cache = BlameCache(limit: 2)
        let k1 = BlameCache.Key(repoPath: "/r", path: "a.swift", revisionKey: "1", ignoreWhitespace: true)
        let k2 = BlameCache.Key(repoPath: "/r", path: "b.swift", revisionKey: "1", ignoreWhitespace: true)
        let k3 = BlameCache.Key(repoPath: "/r", path: "c.swift", revisionKey: "1", ignoreWhitespace: true)

        await cache.store(BlameDocument(path: "a.swift", revision: "1", commits: [:], lines: []), for: k1)
        await cache.store(BlameDocument(path: "b.swift", revision: "1", commits: [:], lines: []), for: k2)
        // Touch k1 so k2 becomes the LRU entry.
        _ = await cache.document(for: k1)
        await cache.store(BlameDocument(path: "c.swift", revision: "1", commits: [:], lines: []), for: k3)

        let d1 = await cache.document(for: k1)
        let d2 = await cache.document(for: k2)
        let d3 = await cache.document(for: k3)
        XCTAssertNotNil(d1)
        XCTAssertNil(d2)
        XCTAssertNotNil(d3)
    }

    func testGitBlameEndToEnd() async throws {
        let dir = try temporaryRepo()
        try git(["init", "-q", "-b", "main"], in: dir)

        let file = dir.appendingPathComponent("hello.txt")
        try "line 1\nline 2\n".write(to: file, atomically: true, encoding: .utf8)
        try git(["add", "hello.txt"], in: dir)
        try git(["commit", "-q", "-m", "Add hello"], in: dir)

        try "line 1\nline 2\nline 3\n".write(to: file, atomically: true, encoding: .utf8)
        try git(["add", "hello.txt"], in: dir)
        try git(["commit", "-q", "-m", "Add third line"], in: dir)

        // Add an uncommitted fourth line.
        try "line 1\nline 2\nline 3\nline 4\n".write(to: file, atomically: true, encoding: .utf8)

        let repo = GitRepository(url: dir)
        let doc = try await repo.blame(path: "hello.txt", revision: nil)
        XCTAssertEqual(doc.lineCount, 4)
        XCTAssertEqual(doc.commit(forLine: 1)?.summary, "Add hello")
        XCTAssertEqual(doc.commit(forLine: 3)?.summary, "Add third line")
        XCTAssertTrue(doc.commit(forLine: 4)?.isUncommitted == true)

        // Blaming HEAD excludes the uncommitted fourth line.
        let headDoc = try await repo.blame(path: "hello.txt", revision: "HEAD")
        XCTAssertEqual(headDoc.lineCount, 3)
        XCTAssertEqual(headDoc.commit(forLine: 3)?.summary, "Add third line")
    }

    func testPorcelainParserSupportsSHA256AndCQuotedFilenames() {
        let sha256 = String(repeating: "e", count: 64)
        let raw = """
        \(sha256) 1 1 1
        author SingleName
        author-mail <s@example.com>
        author-time 1700000000
        summary SHA256 commit
        previous \(String(repeating: "d", count: 64)) "dir/old\\tname.swift"
        filename "dir/new\\"name.swift"
        \tlet x = 1
        """
        let doc = BlameParser.parse(raw, path: "dir/new\"name.swift", revision: nil)
        XCTAssertEqual(doc.lineCount, 1)
        let commit = doc.commit(forLine: 1)
        XCTAssertEqual(commit?.sha, sha256)
        XCTAssertEqual(commit?.compactAuthor, "SingleName")
        XCTAssertEqual(commit?.previousFilename, "dir/old\tname.swift")
        XCTAssertEqual(doc.line(at: 1)?.filename, "dir/new\"name.swift")
    }
}
