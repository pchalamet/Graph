import XCTest
@testable import Graph

@MainActor
final class MergeInspectionConcurrencyTests: XCTestCase {
    func testReloadWaitsForThePreviousMergeTreeProcessToExit() async throws {
        let t = try await previewDivergence()
        let executable = t.root.appendingPathComponent("git-inspection-probe")
        let script = #"""
        #!/bin/sh
        fixture_dir=$(dirname "$0")
        for arg in "$@"; do
            if [ "$arg" = --write-tree ]; then
                if [ -f "$fixture_dir/merge.pid" ]; then
                    read previous_pid < "$fixture_dir/merge.pid"
                    if kill -0 "$previous_pid" 2>/dev/null; then
                        touch "$fixture_dir/overlap"
                    fi
                fi
                echo $$ > "$fixture_dir/merge.pid"
                sleep 0.25
            fi
        done
        exec /usr/bin/git "$@"

        """#
        try script.write(to: executable, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let model = MergePreviewViewModel(repo: GitRepository(url: t.dir, gitExecutable: executable.path), sourceRef: "feature")
        model.reload()
        try await until { FileManager.default.fileExists(atPath: t.root.appendingPathComponent("merge.pid").path) }
        model.reload()
        try await until { model.snapshot != nil && !model.isLoadingFile }
        XCTAssertNotNil(model.document)
        XCTAssertFalse(FileManager.default.fileExists(atPath: t.root.appendingPathComponent("overlap").path))
        model.cancel()
    }

    private func until(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(8)
        while !condition(), Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(condition(), "Timed out waiting for the inspection lifecycle")
    }
}
