import XCTest
@testable import Graph

final class GitExecutionTests: XCTestCase {
    func testResultPreservesBinaryBytesAndExitStatuses() async throws {
        let t = try await TempRepo()
        let bytes = Data([0, 255, 128, 10, 9] + Array("café".utf8))
        let write = try await t.git.runResult(["hash-object", "-w", "--stdin"], stdin: bytes)
        try write.requireSuccess(command: ["hash-object"])
        let oid = write.text.trimmingCharacters(in: .whitespacesAndNewlines)
        let read = try await t.git.runResult(["cat-file", "blob", oid])
        XCTAssertEqual(read.status, 0)
        XCTAssertEqual(read.stdout, bytes)
        try t.write("a.txt", "changed\n")
        let different = try await t.git.runResult(["diff", "--exit-code", "HEAD"])
        XCTAssertEqual(different.status, 1)
        XCTAssertFalse(different.stdout.isEmpty)
        let failure = try await t.git.runResult(["rev-parse", "--verify", "refs/heads/absent"])
        XCTAssertEqual(failure.status, 128)
        XCTAssertFalse(failure.stderr.isEmpty)
        do {
            try failure.requireSuccess(command: ["rev-parse"])
            XCTFail("A real failure must remain a GitError for legacy callers")
        } catch let error as GitError { XCTAssertEqual(error.status, 128) }
    }

    func testOutputLimitStopsCommandRatherThanReturningTruncatedSuccess() async throws {
        let t = try await TempRepo()
        let write = try await t.git.runResult(["hash-object", "-w", "--stdin"],
                                             stdin: Data(repeating: 97, count: 1_048_576))
        let oid = write.text.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try await t.git.runResult(["cat-file", "blob", oid], maxOutputBytes: 128)
            XCTFail("Overflow must throw")
        } catch GitInspectionError.outputTooLarge(let limit) { XCTAssertEqual(limit, 128) }
    }

    func testTimeoutTerminatesOwnedAliasProcess() async throws {
        let t = try await TempRepo()
        let start = ContinuousClock.now
        do {
            _ = try await t.git.runResult(["-c", "alias.wait-audit=!sleep 30", "wait-audit"], timeout: 0.1)
            XCTFail("Expected timeout")
        } catch ProcessRunError.timedOut { }
        XCTAssertLessThan(start.duration(to: .now), .seconds(6))
    }

    func testCancelledTaskAndRemovedWorkingDirectoryComplete() async throws {
        let t = try await TempRepo()
        let task = Task {
            try Task.checkCancellation()
            return try await t.git.runResult(["-c", "alias.wait-audit=!sleep 30", "wait-audit"])
        }
        task.cancel()
        do { _ = try await task.value; XCTFail("Expected cancellation") }
        catch is CancellationError { }
        let missing = GitRunner(workingDirectory: t.root.appendingPathComponent("missing"))
        do { _ = try await missing.runResult(["status"]); XCTFail("Expected launch failure") }
        catch let error as GitError { XCTAssertEqual(error.status, -1) }
    }
}

final class GitCapabilitiesTests: XCTestCase {
    func testVendorVersionsAndObjectIdentifiers() {
        XCTAssertEqual(GitVersion("git version 2.54.0 (Apple Git-157)"), GitVersion(2, 54))
        XCTAssertEqual(GitVersion("git version 2.39"), GitVersion(2, 39))
        XCTAssertNil(GitVersion("not a version"))
        XCTAssertLessThan(GitVersion(2, 38, 9), GitVersion(2, 39))
        XCTAssertNotNil(GitObjectID(String(repeating: "a", count: 40)))
        XCTAssertNotNil(GitObjectID(String(repeating: "b", count: 64)))
        XCTAssertNil(GitObjectID("--bad"))
        XCTAssertNotEqual(GitPath(bytes: Data([255])), GitPath(bytes: Data([254])))
        XCTAssertNil(GitPath(bytes: Data([255])).string)
        XCTAssertEqual(GitPath("a\nb\tc").display, "a↵b⇥c")
    }

    func testActualBinaryProbesCoalesceAndRetainVersion() async throws {
        let t = try await TempRepo()
        let cache = GitCapabilitiesCache()
        async let a = cache.read(executable: GitRunner.gitPath, directory: t.dir)
        async let b = cache.read(executable: GitRunner.gitPath, directory: t.dir)
        let (first, second) = try await (a, b)
        XCTAssertEqual(first.versionDescription, second.versionDescription)
        XCTAssertTrue(first.versionDescription.hasPrefix("git version "))
        XCTAssertTrue(first.supportsRangeDiff)
        if let version = first.version, version >= GitVersion(2, 39) {
            XCTAssertTrue(first.supportsMergePreview)
        }
    }
}
