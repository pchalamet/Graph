import XCTest
@testable import Graph

final class RepositoryWatcherTests: XCTestCase {
    func testWatchedRootsDeduplicatesNestedGitDir() {
        let roots = RepositoryWatcher.watchedRoots(
            workingTree: "/tmp/repo/",
            gitDir: "/tmp/repo/.git",
            commonDir: "/tmp/repo/.git"
        )
        XCTAssertEqual(roots, ["/tmp/repo"])
    }

    func testWatchedRootsIncludesExternalWorktreeGitDirs() {
        let roots = RepositoryWatcher.watchedRoots(
            workingTree: "/tmp/wt-feature",
            gitDir: "/tmp/main/.git/worktrees/wt-feature",
            commonDir: "/tmp/main/.git"
        )
        // commonDir is an ancestor of gitDir, so watching workingTree + commonDir covers both.
        XCTAssertEqual(roots, ["/tmp/wt-feature", "/tmp/main/.git"])
    }

    func testClassifyWorkingTreeFile() {
        let scope = RepositoryWatcher.classify(
            paths: ["/tmp/repo/Sources/App.swift"],
            workingTree: "/tmp/repo",
            gitDir: "/tmp/repo/.git",
            commonDir: "/tmp/repo/.git"
        )
        XCTAssertEqual(scope, .workingTree)
    }

    func testClassifyIgnoresLockFilesAndDSStore() {
        let scope = RepositoryWatcher.classify(
            paths: [
                "/tmp/repo/.DS_Store",
                "/tmp/repo/.git/index.lock",
                "/tmp/repo/.git/objects/ab/cdef1234",
                "/tmp/repo/.git/COMMIT_EDITMSG",
            ],
            workingTree: "/tmp/repo",
            gitDir: "/tmp/repo/.git",
            commonDir: "/tmp/repo/.git"
        )
        XCTAssertNil(scope)
    }

    func testClassifyGitIndexIsWorkingTree() {
        let scope = RepositoryWatcher.classify(
            paths: ["/tmp/repo/.git/index"],
            workingTree: "/tmp/repo",
            gitDir: "/tmp/repo/.git",
            commonDir: "/tmp/repo/.git"
        )
        XCTAssertEqual(scope, .workingTree)
    }

    func testClassifyRefsAndHeadUpgradeToFull() {
        let scope = RepositoryWatcher.classify(
            paths: [
                "/tmp/repo/README.md",
                "/tmp/repo/.git/refs/heads/main",
            ],
            workingTree: "/tmp/repo",
            gitDir: "/tmp/repo/.git",
            commonDir: "/tmp/repo/.git"
        )
        XCTAssertEqual(scope, .full)
    }

    func testClassifyWorktreeCommonDirRefsTriggersFull() {
        let scope = RepositoryWatcher.classify(
            paths: ["/tmp/main/.git/refs/heads/other-branch"],
            workingTree: "/tmp/wt-feature",
            gitDir: "/tmp/main/.git/worktrees/wt-feature",
            commonDir: "/tmp/main/.git"
        )
        XCTAssertEqual(scope, .full)
    }

    func testLiveFSEventsDetectsFileWriteAndStopsCleanly() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("graph-watcher-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let repo = try await GitRepository.create(at: dir, createReadme: true)
        let dirs = try await repo.gitDirectories()
        let canonicalRoot = URL(fileURLWithPath: GitRepository.canonicalPath(dir.path))

        let exp = expectation(description: "Watcher fires on file write")
        exp.assertForOverFulfill = false
        var receivedScopes: [RepositoryWatcher.ChangeScope] = []
        let lock = NSLock()
        let watcher = RepositoryWatcher(
            workingTree: canonicalRoot,
            gitDir: dirs.gitDir,
            commonDir: dirs.commonDir,
            debounce: 0.1
        ) { scope in
            lock.lock()
            receivedScopes.append(scope)
            lock.unlock()
            exp.fulfill()
        }
        watcher.start()
        defer { watcher.stop() }

        // Give FSEvents a brief moment to register before modifying a file.
        try await Task.sleep(for: .milliseconds(250))
        try "hello watcher\n".write(to: dir.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)

        await fulfillment(of: [exp], timeout: 5.0)
        watcher.stop()
        lock.lock()
        let scopes = receivedScopes
        lock.unlock()
        XCTAssertFalse(scopes.isEmpty)
    }

    func testWatcherDeallocatesWithoutRetainCycle() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("graph-watcher-leak-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        weak var weakWatcher: RepositoryWatcher?
        do {
            let watcher = RepositoryWatcher(
                workingTree: dir,
                gitDir: dir.appendingPathComponent(".git"),
                commonDir: dir.appendingPathComponent(".git"),
                debounce: 0.1
            ) { _ in }
            weakWatcher = watcher
            watcher.start()
            watcher.stop()
        }
        XCTAssertNil(weakWatcher, "RepositoryWatcher must not leak its FSEventStream context or retain itself")
    }

    func testClassifyIgnoresEphemeralBuildAndCacheDirectories() {
        let scope = RepositoryWatcher.classify(
            paths: [
                "/tmp/repo/.build/arm64-apple-macosx/debug/App.o",
                "/tmp/repo/DerivedData/Build/Products/Debug/Graph.app",
                "/tmp/repo/web/node_modules/pkg/index.js",
                "/tmp/repo/scripts/__pycache__/mod.cpython-312.pyc",
                "/tmp/repo/.venv/lib/site.py",
            ],
            workingTree: "/tmp/repo",
            gitDir: "/tmp/repo/.git",
            commonDir: "/tmp/repo/.git"
        )
        XCTAssertNil(scope)

        let sourceTarget = RepositoryWatcher.classify(
            paths: ["/tmp/repo/src/target/Config.swift"],
            workingTree: "/tmp/repo",
            gitDir: "/tmp/repo/.git",
            commonDir: "/tmp/repo/.git"
        )
        XCTAssertEqual(sourceTarget, .workingTree)

        let fileNamedLikeCache = RepositoryWatcher.classify(
            paths: ["/tmp/repo/node_modules"],
            workingTree: "/tmp/repo",
            gitDir: "/tmp/repo/.git",
            commonDir: "/tmp/repo/.git"
        )
        XCTAssertEqual(fileNamedLikeCache, .workingTree)
    }

    func testClassifySubmoduleMetadataDistinguishesIndexObjectsAndRefs() {
        let objectsOnly = RepositoryWatcher.classify(
            paths: [
                "/tmp/repo/.git/modules/deps/lib/objects/12/345678",
                "/tmp/repo/.git/modules/deps/lib/logs/HEAD",
            ],
            workingTree: "/tmp/repo",
            gitDir: "/tmp/repo/.git",
            commonDir: "/tmp/repo/.git"
        )
        XCTAssertNil(objectsOnly)

        let indexTouch = RepositoryWatcher.classify(
            paths: ["/tmp/repo/.git/modules/deps/lib/index"],
            workingTree: "/tmp/repo",
            gitDir: "/tmp/repo/.git",
            commonDir: "/tmp/repo/.git"
        )
        XCTAssertEqual(indexTouch, .workingTree)

        let refTouch = RepositoryWatcher.classify(
            paths: ["/tmp/repo/.git/modules/deps/lib/HEAD"],
            workingTree: "/tmp/repo",
            gitDir: "/tmp/repo/.git",
            commonDir: "/tmp/repo/.git"
        )
        XCTAssertEqual(refTouch, .full)
    }

    func testDirtyRepoScannerReadsWorktreeGitdirIndexModificationDate() async throws {
        let main = try await TempRepo(initialFiles: ["gone.txt": "bye\n", "stay.txt": "ok\n"])
        let wtDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("graph-wt-dirty-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: wtDir) }
        try await main.repo.addWorktree(
            at: wtDir.path,
            source: .newBranch(name: "wt-branch", start: "main", track: false)
        )
        let wtRepo = GitRepository(url: wtDir)

        // Stage a deletion inside the linked worktree so the deleted file no longer exists on disk,
        // leaving only `<worktree-gitdir>/index` to carry the latest modification timestamp.
        try FileManager.default.removeItem(at: wtDir.appendingPathComponent("gone.txt"))
        try await wtRepo.stage(["gone.txt"])

        let dirs = try XCTUnwrap(GitRepository.fastGitDirectories(for: wtDir))
        let wtIndex = dirs.gitDir.appendingPathComponent("index")
        let expectedDate = Date(timeIntervalSince1970: 1_890_000_000)
        try FileManager.default.setAttributes([.modificationDate: expectedDate], ofItemAtPath: wtIndex.path)

        let summary = await DirtyRepoScanner.probe(url: wtDir)
        XCTAssertEqual(summary?.stagedCount, 1)
        XCTAssertEqual(summary?.lastModified.timeIntervalSince1970 ?? 0, expectedDate.timeIntervalSince1970, accuracy: 1.0)
    }
}
