import XCTest
@testable import Graph

final class GitCapabilityCacheTests: XCTestCase {
    func testConcurrentProbesCoalesceAndExecutableChangesInvalidateTheCache() async throws {
        let t = try await TempRepo()
        let executable = t.root.appendingPathComponent("git-capability-probe")
        let script = #"""
        #!/bin/sh
        fixture_dir=$(dirname "$0")
        printf x >> "$fixture_dir/probes"
        for arg in "$@"; do
            case "$arg" in
                --version) echo 'git version 2.39.0'; exit 0;;
                merge-tree) echo 'usage: merge-tree --write-tree --messages'; exit 129;;
                range-diff) echo 'usage: range-diff'; exit 129;;
            esac
        done
        exit 128

        """#
        func install(_ contents: String) throws {
            try contents.write(to: executable, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        }
        func probes() throws -> Int { try Data(contentsOf: t.root.appendingPathComponent("probes")).count }
        try install(script)
        let cache = GitCapabilitiesCache()
        async let first = cache.read(executable: executable.path, directory: t.dir)
        async let second = cache.read(executable: executable.path, directory: t.dir)
        let values = try await (first, second)
        XCTAssertTrue(values.0.supportsMergePreview); XCTAssertTrue(values.1.supportsMergePreview)
        XCTAssertEqual(try probes(), 3, "Concurrent callers must share one version/help probe set")
        _ = try await cache.read(executable: executable.path, directory: t.dir)
        XCTAssertEqual(try probes(), 3)
        try install(script.replacingOccurrences(of: "2.39.0", with: "2.38.0") + "# older executable\n")
        let older = try await cache.read(executable: executable.path, directory: t.dir)
        XCTAssertFalse(older.supportsMergePreview); XCTAssertTrue(older.supportsRemergeDiff)
        XCTAssertEqual(try probes(), 6)
        try install(script.replacingOccurrences(of: "git version 2.39.0", with: "vendor development build") + "# unknown executable\n")
        let unknown = try await cache.read(executable: executable.path, directory: t.dir)
        XCTAssertNil(unknown.version); XCTAssertFalse(unknown.supportsMergePreview)
        XCTAssertFalse(unknown.supportsRemergeDiff); XCTAssertFalse(unknown.supportsRangeDiff)
        XCTAssertEqual(try probes(), 9)
    }
}
