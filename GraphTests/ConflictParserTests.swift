import XCTest
@testable import Graph

final class ConflictParserTests: XCTestCase {
    func testParsesDefaultMarkers() {
        let text = "a\n<<<<<<< HEAD\nours1\nours2\n=======\ntheirs1\n>>>>>>> feature\nz\n"
        let p = ConflictParser.parse(text)
        XCTAssertEqual(p.segments.count, 3)
        XCTAssertEqual(p.hunks.count, 1)
        let h = p.hunks[0]
        XCTAssertEqual(h.ours, ["ours1", "ours2"])
        XCTAssertEqual(h.theirs, ["theirs1"])
        XCTAssertNil(h.base)
        XCTAssertEqual(h.oursLabel, "HEAD")
        XCTAssertEqual(h.theirsLabel, "feature")
        XCTAssertTrue(p.trailingNewline)
        XCTAssertEqual(p.compose([:]), text)
    }

    func testParsesDiff3AndResolutions() {
        let text = "top\n<<<<<<< HEAD\nO\n||||||| base\nB\n=======\nT\n>>>>>>> x\nmid\n<<<<<<< HEAD\nO2\n=======\nT2\n>>>>>>> x\nbottom"
        let p = ConflictParser.parse(text)
        XCTAssertEqual(p.hunks.count, 2)
        XCTAssertEqual(p.hunks[0].base, ["B"])
        XCTAssertFalse(p.trailingNewline)
        XCTAssertEqual(p.compose([:]), text)
        XCTAssertEqual(p.compose([0: .ours, 1: .theirs]), "top\nO\nmid\nT2\nbottom")
        XCTAssertEqual(p.compose([0: .oursThenTheirs, 1: .theirsThenOurs]), "top\nO\nT\nmid\nT2\nO2\nbottom")
        XCTAssertEqual(p.compose([0: .base, 1: .ours]), "top\nB\nmid\nO2\nbottom")
        // base unavailable for hunk 1 -> stays unresolved (marker block)
        XCTAssertTrue(p.compose([1: .base]).contains("<<<<<<<"))
    }

    func testMalformedAndStraySeparatorsAreText() {
        let unterminated = "x\n<<<<<<< HEAD\na\n=======\nb\n"
        XCTAssertFalse(ConflictParser.parse(unterminated).hasConflicts)
        XCTAssertEqual(ConflictParser.parse(unterminated).compose([:]), unterminated)
        let setext = "Title\n=======\ntext\n"
        XCTAssertFalse(ConflictParser.parse(setext).hasConflicts)
    }

    func testCRLFAndEmptySides() {
        let text = "a\r\n<<<<<<< HEAD\r\n=======\r\nb\r\n>>>>>>> t\r\nc\r\n"
        let p = ConflictParser.parse(text)
        XCTAssertTrue(p.usesCRLF)
        XCTAssertEqual(p.hunks[0].ours, [])
        XCTAssertEqual(p.hunks[0].theirs, ["b"])
        XCTAssertEqual(p.compose([0: .theirs]), "a\r\nb\r\nc\r\n")
        XCTAssertEqual(p.compose([0: .ours]), "a\r\nc\r\n")
        XCTAssertEqual(p.compose([:]), text)
    }

    func testEmptyFile() {
        let p = ConflictParser.parse("")
        XCTAssertTrue(p.segments.isEmpty)
        XCTAssertEqual(p.compose([:]), "")
    }

    func testLayoutAlignsPanes() {
        let p = ConflictParser.parse("a\n<<<<<<< HEAD\no1\no2\no3\n=======\nt1\n>>>>>>> x\nz\n")
        var s = MergeFileSession(path: "f", original: p, parsed: p)
        var layout = MergeLayout.build(s)
        // 1 common + unresolved block (5 marker lines: <<<, o1..o3, ===, t1, >>> = 7) + 1 common
        XCTAssertEqual(layout.rows.count, 1 + 7 + 1)
        XCTAssertEqual(layout.hunkFirstRow[0], 1)
        XCTAssertEqual(layout.deletions, 2)
        s.resolutions[0] = .ours
        layout = MergeLayout.build(s)
        XCTAssertEqual(layout.rows.count, 1 + 3 + 1)
        XCTAssertEqual(layout.rows.last?.a?.number, 5)
        XCTAssertEqual(layout.rows.last?.b?.number, 3)
        XCTAssertEqual(layout.rows.last?.r?.number, 5)
    }

    func testMergeMessageBranchName() {
        XCTAssertEqual(MergeResolverModel.branchName(fromMergeMessage: "Merge branch 'feature/x' into main"), "feature/x")
        XCTAssertEqual(MergeResolverModel.branchName(fromMergeMessage: "Merge remote-tracking branch 'origin/dev'"), "origin/dev")
        XCTAssertNil(MergeResolverModel.branchName(fromMergeMessage: "Merge something"))
    }

    // MARK: - Real repository

    private func git(_ args: [String], in dir: URL, env: [String: String] = [:]) throws -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = args
        p.currentDirectoryURL = dir
        var e = ProcessInfo.processInfo.environment
        e["GIT_AUTHOR_NAME"] = "T"; e["GIT_AUTHOR_EMAIL"] = "t@t"; e["GIT_COMMITTER_NAME"] = "T"; e["GIT_COMMITTER_EMAIL"] = "t@t"
        e["GIT_CONFIG_GLOBAL"] = "/dev/null"; e["GIT_CONFIG_SYSTEM"] = "/dev/null"
        for (k, v) in env { e[k] = v }
        p.environment = e
        let out = Pipe(); p.standardOutput = out; p.standardError = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private func makeConflictRepo(diff3: Bool) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("graph-merge-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func write(_ name: String, _ s: String) throws { try s.write(to: dir.appendingPathComponent(name), atomically: true, encoding: .utf8) }
        _ = try git(["init", "-q", "-b", "main"], in: dir)
        if diff3 { _ = try git(["config", "merge.conflictStyle", "diff3"], in: dir) }
        try write("f.txt", "1\n2\n3\n4\n5\n6\n7\n8\n9\n10\n11\n12\n")
        try write("gone.txt", "keep\nme\n")
        _ = try git(["add", "."], in: dir); _ = try git(["commit", "-qm", "base"], in: dir)
        _ = try git(["checkout", "-q", "-b", "feature"], in: dir)
        try write("f.txt", "1\ntwo-feature\n3\n4\n5\n6\n7\n8\n9\nten-feature\n11\n12\n")
        try write("gone.txt", "keep\nme-feature\n")
        _ = try git(["commit", "-qam", "feature"], in: dir)
        _ = try git(["checkout", "-q", "main"], in: dir)
        try write("f.txt", "1\ntwo-main\n3\n4\n5\n6\n7\n8\n9\nten-main\n11\n12\n")
        _ = try git(["rm", "-q", "gone.txt"], in: dir)
        _ = try git(["commit", "-qam", "main"], in: dir)
        let (code, _) = try git(["merge", "feature"], in: dir)
        XCTAssertNotEqual(code, 0, "merge should conflict")
        return dir
    }

    func testRealMergeDefaultMarkers() async throws {
        let dir = try makeConflictRepo(diff3: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = GitRepository(url: dir)
        let s = try await MergeLoader.load(repo: repo, path: "f.txt")
        XCTAssertNil(s.fileLevel)
        XCTAssertEqual(s.hunks.count, 2)
        XCTAssertEqual(s.hunks[0].ours, ["two-main"])
        XCTAssertEqual(s.hunks[0].theirs, ["two-feature"])
        // base recovered through the diff3 re-merge
        XCTAssertEqual(s.hunks[0].base, ["2"])
        XCTAssertEqual(s.hunks[1].base, ["10"])
        XCTAssertEqual(s.stages, [1, 2, 3])
        XCTAssertEqual(s.unresolvedCount, 2)
        var r = s
        r.resolutions = [0: .ours, 1: .theirs]
        XCTAssertEqual(r.composedText, "1\ntwo-main\n3\n4\n5\n6\n7\n8\n9\nten-feature\n11\n12\n")
        try await MergeLoader.finish(r, repo: repo)
        let status = try await repo.status()
        XCTAssertFalse(status.conflicted.contains { $0.path == "f.txt" })
        let header = try await repo.mergeHeads()
        XCTAssertNotNil(header.theirs)
        XCTAssertEqual(MergeResolverModel.branchName(fromMergeMessage: header.message), "feature")
    }

    func testRealMergeDiff3AndDeleteConflict() async throws {
        let dir = try makeConflictRepo(diff3: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let repo = GitRepository(url: dir)
        let s = try await MergeLoader.load(repo: repo, path: "f.txt")
        XCTAssertEqual(s.hunks.count, 2)
        XCTAssertEqual(s.hunks[0].base, ["2"])
        XCTAssertEqual(s.hunks[0].baseLabel?.isEmpty, false)

        // modify/delete conflict: deleted by us
        let g = try await MergeLoader.load(repo: repo, path: "gone.txt")
        XCTAssertEqual(g.fileLevel?.oursMissing, true)
        XCTAssertEqual(g.fileLevel?.theirsMissing, false)
        XCTAssertEqual(g.hunks.count, 1)
        XCTAssertTrue(g.hunks[0].ours.isEmpty)
        XCTAssertEqual(g.hunks[0].theirs, ["keep", "me-feature"])
        XCTAssertFalse(g.readyToResolve)
        var gr = g
        gr.resolutions[0] = .theirs
        try await MergeLoader.finish(gr, repo: repo)
        let content = try String(contentsOf: dir.appendingPathComponent("gone.txt"), encoding: .utf8)
        XCTAssertEqual(content, "keep\nme-feature\n")

        // manually edited resolution of the text file
        var e = s
        e.applyManualEdit("custom\n")
        XCTAssertTrue(e.readyToResolve)
        try await MergeLoader.finish(e, repo: repo)
        let status = try await repo.status()
        XCTAssertTrue(status.conflicted.isEmpty)
        XCTAssertTrue(status.mergeInProgress)
    }

    func testStrayOpeningMarkerBeforeHunkAndLiteralMarkerInsideOurs() {
        // 1. Literal marker line before a real conflict hunk (text-only heuristic).
        let beforeText = """
        <<<<<<< example doc marker
        func importantCode() -> Int { 42 }
        <<<<<<< HEAD
        let v = 1
        =======
        let v = 2
        >>>>>>> feature
        """
        let parsedBefore = ConflictParser.parse(beforeText)
        XCTAssertEqual(parsedBefore.hunks.count, 1)
        XCTAssertEqual(parsedBefore.hunks[0].ours, ["let v = 1"])
        XCTAssertEqual(parsedBefore.hunks[0].theirs, ["let v = 2"])
        let expectedBeforeTheirs = """
        <<<<<<< example doc marker
        func importantCode() -> Int { 42 }
        let v = 2
        """
        XCTAssertEqual(parsedBefore.compose([0: .theirs]), expectedBeforeTheirs)

        // 2. Literal marker line beginning with `<<<<<<<` inside Ours (text-only heuristic).
        let insideText = """
        intro
        <<<<<<< HEAD
        docs explaining conflicts:
        <<<<<<< literal example
        =======
        theirs docs
        >>>>>>> feature
        outro
        """
        let parsedInside = ConflictParser.parse(insideText)
        XCTAssertEqual(parsedInside.hunks.count, 1)
        XCTAssertEqual(parsedInside.hunks[0].ours, ["docs explaining conflicts:", "<<<<<<< literal example"])
        XCTAssertEqual(parsedInside.hunks[0].theirs, ["theirs docs"])
        let resolvedTheirs = parsedInside.compose([0: .theirs])
        XCTAssertEqual(resolvedTheirs, "intro\ntheirs docs\noutro")
        XCTAssertFalse(resolvedTheirs.contains("<<<<<<< HEAD"))
        let resolvedOurs = parsedInside.compose([0: .ours])
        XCTAssertEqual(resolvedOurs, "intro\ndocs explaining conflicts:\n<<<<<<< literal example\noutro")
    }

    func testMergeLoaderResolvesLiteralMarkersBeforeAndInsideHunkExactly() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("graph-literal-markers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        _ = try git(["init", "-q", "-b", "main"], in: dir)
        let baseDoc = """
        <<<<<<< HEAD
        pre-hunk doc note
        target = base
        """ + "\n"
        try baseDoc.write(to: dir.appendingPathComponent("guide.md"), atomically: true, encoding: .utf8)
        _ = try git(["add", "guide.md"], in: dir)
        _ = try git(["commit", "-qm", "base"], in: dir)

        let theirsDoc = """
        <<<<<<< HEAD
        pre-hunk doc note
        target = theirs
        """ + "\n"
        _ = try git(["checkout", "-q", "-b", "topic"], in: dir)
        try theirsDoc.write(to: dir.appendingPathComponent("guide.md"), atomically: true, encoding: .utf8)
        _ = try git(["commit", "-qam", "topic"], in: dir)

        let oursDoc = """
        <<<<<<< HEAD
        pre-hunk doc note
        ours intro
        <<<<<<< HEAD
        ours example body
        """ + "\n"
        _ = try git(["checkout", "-q", "main"], in: dir)
        try oursDoc.write(to: dir.appendingPathComponent("guide.md"), atomically: true, encoding: .utf8)
        _ = try git(["commit", "-qam", "main"], in: dir)

        let (code, _) = try git(["merge", "topic"], in: dir)
        XCTAssertNotEqual(code, 0)

        let repo = GitRepository(url: dir)
        var session = try await MergeLoader.load(repo: repo, path: "guide.md")
        XCTAssertEqual(session.hunks.count, 1)

        // Choosing Theirs must match the exact Theirs side (pre-hunk literal marker preserved, real conflict marker gone).
        session.resolutions[0] = .theirs
        XCTAssertEqual(session.parsed.compose(session.resolutions), theirsDoc)

        // Choosing Ours must match the exact Ours side.
        session.resolutions[0] = .ours
        XCTAssertEqual(session.parsed.compose(session.resolutions), oursDoc)

        // Stage Theirs and verify disk matches Theirs verbatim.
        session.resolutions[0] = .theirs
        try await MergeLoader.finish(session, repo: repo)
        let saved = try String(contentsOf: dir.appendingPathComponent("guide.md"), encoding: .utf8)
        XCTAssertEqual(saved, theirsDoc)
    }

    func testMergeLoaderResolvesLiteralMarkersWithAutoMergedChangesElsewhere() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("graph-automerged-markers-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        _ = try git(["init", "-q", "-b", "main"], in: dir)
        let baseDoc = """
        header = base
        ctx-1
        ctx-2
        <<<<<<< HEAD
        pre-hunk doc note
        target = base
        ctx-3
        ctx-4
        footer = base
        """ + "\n"
        try baseDoc.write(to: dir.appendingPathComponent("guide.md"), atomically: true, encoding: .utf8)
        _ = try git(["add", "guide.md"], in: dir)
        _ = try git(["commit", "-qm", "base"], in: dir)

        let theirsDoc = """
        header = base
        ctx-1
        ctx-2
        <<<<<<< HEAD
        pre-hunk doc note
        target = theirs
        >>>>>>> example
        ctx-3
        ctx-4
        footer = topic-auto-merged
        """ + "\n"
        _ = try git(["checkout", "-q", "-b", "topic"], in: dir)
        try theirsDoc.write(to: dir.appendingPathComponent("guide.md"), atomically: true, encoding: .utf8)
        _ = try git(["commit", "-qam", "topic"], in: dir)

        let oursDoc = """
        header = main-auto-merged
        ctx-1
        ctx-2
        <<<<<<< HEAD
        pre-hunk doc note
        ours intro
        <<<<<<< HEAD
        ours example body
        ctx-3
        ctx-4
        footer = base
        """ + "\n"
        _ = try git(["checkout", "-q", "main"], in: dir)
        try oursDoc.write(to: dir.appendingPathComponent("guide.md"), atomically: true, encoding: .utf8)
        _ = try git(["commit", "-qam", "main"], in: dir)

        let (code, _) = try git(["merge", "topic"], in: dir)
        XCTAssertNotEqual(code, 0)

        let repo = GitRepository(url: dir)
        var session = try await MergeLoader.load(repo: repo, path: "guide.md")
        XCTAssertEqual(session.hunks.count, 1)

        let expectedTheirs = """
        header = main-auto-merged
        ctx-1
        ctx-2
        <<<<<<< HEAD
        pre-hunk doc note
        target = theirs
        >>>>>>> example
        ctx-3
        ctx-4
        footer = topic-auto-merged
        """ + "\n"
        let expectedOurs = """
        header = main-auto-merged
        ctx-1
        ctx-2
        <<<<<<< HEAD
        pre-hunk doc note
        ours intro
        <<<<<<< HEAD
        ours example body
        ctx-3
        ctx-4
        footer = topic-auto-merged
        """ + "\n"

        // Choosing Theirs must preserve both auto-merged edits and the pre-hunk literal marker,
        // without leaving any real conflict marker or swallowing pre-hunk prose.
        session.resolutions[0] = .theirs
        XCTAssertEqual(session.parsed.compose(session.resolutions), expectedTheirs)

        // Choosing Ours must preserve both auto-merged edits, the pre-hunk literal marker, and the in-hunk literal marker.
        session.resolutions[0] = .ours
        XCTAssertEqual(session.parsed.compose(session.resolutions), expectedOurs)

        // Stage Theirs and verify disk matches verbatim with no remaining conflict.
        session.resolutions[0] = .theirs
        try await MergeLoader.finish(session, repo: repo)
        let saved = try String(contentsOf: dir.appendingPathComponent("guide.md"), encoding: .utf8)
        XCTAssertEqual(saved, expectedTheirs)
        let status = try await repo.status()
        XCTAssertTrue(status.conflicted.isEmpty)
    }

    func testNonUTF8ConflictPreservesLatin1BytesAndRebaseMergeHeads() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("graph-latin1-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        _ = try git(["init", "-q", "-b", "main"], in: dir)
        // 0xE9 = 'é' in ISO-8859-1 (invalid standalone UTF-8 byte).
        let baseBytes = Data([0x63, 0x61, 0x66, 0xE9, 0x0A, 0x76, 0x30, 0x0A])
        try baseBytes.write(to: dir.appendingPathComponent("latin.txt"))
        _ = try git(["add", "latin.txt"], in: dir)
        _ = try git(["commit", "-qm", "base"], in: dir)

        _ = try git(["checkout", "-q", "-b", "topic"], in: dir)
        try Data([0x63, 0x61, 0x66, 0xE9, 0x0A, 0x76, 0x32, 0x0A]).write(to: dir.appendingPathComponent("latin.txt"))
        _ = try git(["commit", "-qam", "topic"], in: dir)

        _ = try git(["checkout", "-q", "main"], in: dir)
        try Data([0x63, 0x61, 0x66, 0xE9, 0x0A, 0x76, 0x31, 0x0A]).write(to: dir.appendingPathComponent("latin.txt"))
        _ = try git(["commit", "-qam", "main"], in: dir)

        // Cherry-pick topic onto main so CHERRY_PICK_HEAD (not MERGE_HEAD) is active.
        let (code, _) = try git(["cherry-pick", "topic"], in: dir)
        XCTAssertNotEqual(code, 0)

        let repo = GitRepository(url: dir)
        let heads = try await repo.mergeHeads()
        XCTAssertNotNil(heads.theirs, "mergeHeads() must resolve CHERRY_PICK_HEAD when MERGE_HEAD is absent")

        var session = try await MergeLoader.load(repo: repo, path: "latin.txt")
        XCTAssertEqual(session.textEncoding, .isoLatin1)
        XCTAssertEqual(session.hunks.count, 1)
        session.resolutions[0] = .theirs
        try await MergeLoader.finish(session, repo: repo)

        let savedBytes = try Data(contentsOf: dir.appendingPathComponent("latin.txt"))
        XCTAssertEqual(savedBytes, Data([0x63, 0x61, 0x66, 0xE9, 0x0A, 0x76, 0x32, 0x0A]))
    }
}
