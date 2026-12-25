import XCTest
@testable import Graph

final class MergeTreeParserTests: XCTestCase {
    private let tree = String(repeating: "a", count: 40)
    private let blob = String(repeating: "b", count: 40)

    private func result(_ records: [String], status: Int32 = 1) -> GitCommandResult {
        GitCommandResult(status: status, stdout: Data((records.joined(separator: "\0") + "\0").utf8), stderr: Data())
    }

    func testConflictWithoutStageEntriesAndUnknownDiagnosticIsNotClean() throws {
        let parsed = try MergeTreeParser.parse(result([tree, "", "0", "CONFLICT (future directory kind)", "Directory conflict"]))
        XCTAssertTrue(parsed.hasConflicts)
        XCTAssertTrue(parsed.stages.isEmpty)
        XCTAssertEqual(parsed.diagnostics.count, 1)
        XCTAssertEqual(parsed.diagnostics[0].paths, [])
        XCTAssertEqual(parsed.diagnostics[0].kind, "CONFLICT (future directory kind)")
    }

    func testRawPathsAndRelatedDiagnosticsRetainTheirIdentity() throws {
        let parsed = try MergeTreeParser.parse(result([tree, "100644 \(blob) 1\told\nfile", "",
                                                       "2", "old\nfile", "new\tfile", "CONFLICT (rename/delete)", "Details\non two lines"]))
        XCTAssertEqual(parsed.stages[0].path, GitPath("old\nfile"))
        XCTAssertEqual(parsed.diagnostics[0].paths, [GitPath("old\nfile"), GitPath("new\tfile")])
        XCTAssertEqual(parsed.diagnostics[0].message, "Details\non two lines")
        var bytes = Data((tree + "\0" + "100644 \(blob) 2\t").utf8)
        bytes.append(255); bytes.append(contentsOf: [0, 0])
        let raw = try MergeTreeParser.parse(GitCommandResult(status: 1, stdout: bytes, stderr: Data()))
        XCTAssertEqual(raw.stages[0].path.bytes, Data([255]))
    }

    func testMalformedOutputIsRejectedRatherThanPartiallyDisplayed() {
        for records in [
            ["bad", ""], [tree, "100644 \(blob) 4\tfile", ""],
            [tree, "", "-1", "type", "message"], [tree, "", "50000", "path"],
            [tree, "100644 \(blob) 1\t"], [tree, "", "1", "path", ""]
        ] {
            XCTAssertThrowsError(try MergeTreeParser.parse(result(records)))
        }
        XCTAssertThrowsError(try MergeTreeParser.parse(GitCommandResult(status: 0, stdout: Data(tree.utf8), stderr: Data())))
    }

    func testSHA256AndCleanTree() throws {
        let hash = String(repeating: "c", count: 64)
        let parsed = try MergeTreeParser.parse(result([hash, ""], status: 0))
        XCTAssertEqual(parsed.tree.value, hash)
        XCTAssertFalse(parsed.hasConflicts)
    }
}
