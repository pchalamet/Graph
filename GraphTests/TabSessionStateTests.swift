import AppKit
import SwiftUI
import XCTest
@testable import Graph

@MainActor
final class TabSessionStateTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var tempRoot: URL!

    override func setUp() {
        super.setUp()
        suiteName = "com.trongduong.graph.tests.session.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("GraphSessionTests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
    }

    override func tearDown() {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        if let tempRoot {
            try? FileManager.default.removeItem(at: tempRoot)
        }
        defaults = nil
        suiteName = nil
        tempRoot = nil
        super.tearDown()
    }

    private func makeRepoDir(_ name: String) throws -> URL {
        let url = tempRoot.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.standardizedFileURL
    }

    func testHorizontalTabSwitchRestoresAllSessionStateAcrossSixTabs() throws {
        let workspace = WorkspaceStore(defaults: defaults)
        var stores: [RepositoryStore] = []
        var tabs: [RepositoryTab] = []
        for i in 0..<6 {
            let dir = try makeRepoDir("repo-\(i)")
            let store = RepositoryStore(repo: GitRepository(url: dir))
            store.markLoaded()
            stores.append(store)
            tabs.append(RepositoryTab(content: .repository(url: dir, store: store, error: nil)))
        }
        workspace.adoptTabsForTesting(tabs, active: tabs[0].id)

        // Populate rich in-session state on Tab A (index 0).
        let storeA = stores[0]
        storeA.sidebarSelection = .changes
        storeA.sessionState.sidebar.filter = "release"
        storeA.sessionState.sidebar.expansion.tags = true
        storeA.sessionState.sidebar.expansion.branches = false
        storeA.sessionState.sidebar.expansion.unlimitedLists = [.section(.tags), .remote("origin")]
        storeA.sessionState.sidebar.scroll.y = 184
        storeA.sessionState.history.scroll.y = 640
        storeA.sessionState.changes.selection = ["W:Sources/App.swift"]
        storeA.sessionState.changes.activeID = "W:Sources/App.swift"
        storeA.sessionState.changes.listScroll.y = 92
        storeA.sessionState.changes.composer.summary = "feat: restore tab session state"
        storeA.sessionState.changes.composer.details = "Keep draft and scroll across switches"
        storeA.sessionState.changes.composer.amend = true
        let savedDiffState = DiffViewSessionState(
            mode: .unified,
            wrapLines: true,
            ignoreWhitespace: false,
            showBlame: false,
            svgDisplayMode: .code,
            expandedSideBySide: [1, 3],
            expandedUnified: [2],
            horizontalOffset: 48,
            verticalScrollY: 312,
            currentChange: 2,
            isFindPresented: true,
            findQuery: "session",
            findCaseSensitive: true,
            findWholeWord: false
        )
        storeA.sessionState.changes.saveDiffState(savedDiffState, for: "W:Sources/App.swift")
        storeA.sessionState.reflog.selectedRef = "main"
        storeA.sessionState.reflog.kindFilter = .reset
        storeA.sessionState.reflog.searchText = "recover"
        storeA.sessionState.reflog.scroll.y = 220

        // Cycle through all 6 tabs (beyond the old RetainedStoreViews limit of 3) and return to Tab A.
        for i in 1..<6 {
            workspace.selectTab(tabs[i].id)
            XCTAssertEqual(workspace.activeTabID, tabs[i].id)
        }
        workspace.selectTab(tabs[0].id)

        let restored = try XCTUnwrap(workspace.activeStore)
        XCTAssertTrue(restored === storeA)
        XCTAssertEqual(restored.sidebarSelection, .changes)
        XCTAssertEqual(restored.sessionState.sidebar.filter, "release")
        XCTAssertTrue(restored.sessionState.sidebar.expansion.tags)
        XCTAssertFalse(restored.sessionState.sidebar.expansion.branches)
        XCTAssertEqual(restored.sessionState.sidebar.expansion.unlimitedLists, [.section(.tags), .remote("origin")])
        XCTAssertEqual(restored.sessionState.sidebar.scroll.y, 184)
        XCTAssertEqual(restored.sessionState.history.scroll.y, 640)
        XCTAssertEqual(restored.sessionState.changes.selection, ["W:Sources/App.swift"])
        XCTAssertEqual(restored.sessionState.changes.activeID, "W:Sources/App.swift")
        XCTAssertEqual(restored.sessionState.changes.listScroll.y, 92)
        XCTAssertEqual(restored.sessionState.changes.composer.summary, "feat: restore tab session state")
        XCTAssertEqual(restored.sessionState.changes.composer.details, "Keep draft and scroll across switches")
        XCTAssertTrue(restored.sessionState.changes.composer.amend)
        XCTAssertEqual(restored.sessionState.changes.diffState(for: "W:Sources/App.swift"), savedDiffState)
        XCTAssertEqual(restored.sessionState.reflog.selectedRef, "main")
        XCTAssertEqual(restored.sessionState.reflog.kindFilter, .reset)
        XCTAssertEqual(restored.sessionState.reflog.searchText, "recover")
        XCTAssertEqual(restored.sessionState.reflog.scroll.y, 220)
    }

    func testDiffViewModelSessionRestoreUsesCacheAndInvalidatesOnTokenChange() async throws {
        let repo = try await TempRepo(initialFiles: [
            "a.swift": "let a = 1\nlet b = 2\n",
            "b.swift": "let x = 10\nlet y = 20\n",
        ])
        try repo.write("a.swift", "let a = 100\nlet b = 2\n")
        try repo.write("b.swift", "let x = 10\nlet y = 200\n")

        let session = ChangesSessionState()
        let model = DiffViewModel(repo: repo.repo, source: .workingTree(path: "a.swift"), hunkEditing: true)
        model.bindSession(
            repo: repo.repo,
            source: .workingTree(path: "a.swift"),
            fileID: "W:a.swift",
            refreshToken: "W:a.swift|1|1|0|1",
            changesSession: session
        )
        // Wait for initial load to finish and populate cache.
        let deadline = Date().addingTimeInterval(5)
        while (model.isLoading || model.document == nil) && Date() < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertNotNil(model.document)
        XCTAssertEqual(session.diffCache.count, 1)

        // Simulate user interaction on a.swift.
        model.mode = .unified
        model.horizontalOffset = 36
        model.verticalScrollOffset = 140

        // Switch to b.swift, wait for load.
        model.bindSession(
            repo: repo.repo,
            source: .workingTree(path: "b.swift"),
            fileID: "W:b.swift",
            refreshToken: "W:b.swift|1|1|0|1",
            changesSession: session
        )
        let deadlineB = Date().addingTimeInterval(5)
        while (model.isLoading || model.document == nil) && Date() < deadlineB {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(session.diffCache.count, 2)

        // Switch back to a.swift with same refreshToken -> synchronous 0ms cache hit!
        let beforeRestoreToken = model.scrollRestoreToken
        model.bindSession(
            repo: repo.repo,
            source: .workingTree(path: "a.swift"),
            fileID: "W:a.swift",
            refreshToken: "W:a.swift|1|1|0|1",
            changesSession: session
        )
        XCTAssertFalse(model.isLoading, "Returning to an unchanged file must hit LRU DiffCache synchronously")
        XCTAssertNotNil(model.document)
        XCTAssertEqual(model.mode, .unified)
        XCTAssertEqual(model.horizontalOffset, 36)
        XCTAssertEqual(model.restoredScrollY, 140)
        XCTAssertGreaterThan(model.scrollRestoreToken, beforeRestoreToken)

        // Modify file and bump refreshToken -> cache misses and reloads updated diff.
        try repo.write("a.swift", "let a = 999\nlet b = 2\nlet c = 3\n")
        model.bindSession(
            repo: repo.repo,
            source: .workingTree(path: "a.swift"),
            fileID: "W:a.swift",
            refreshToken: "W:a.swift|2|1|0|2",
            changesSession: session
        )
        let deadlineReload = Date().addingTimeInterval(5)
        // The unhighlighted document is published before the highlighted result reaches the cache.
        while ((model.infoB?.lineCount ?? 0) != 3 || model.isLoading) && Date() < deadlineReload {
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTAssertFalse(model.isLoading)
        XCTAssertEqual(model.infoB?.lineCount, 3)
        XCTAssertEqual(session.diffCache.count, 3)
    }

    func testDiffViewModelPrefetchWarmsSessionCache() async throws {
        let repo = try await TempRepo(initialFiles: ["hello.swift": "print(1)\n"])
        try repo.write("hello.swift", "print(2)\n")

        let session = ChangesSessionState()
        let token = "W:hello.swift|1|1|0|1"
        await DiffViewModel.prefetch(
            repo: repo.repo,
            source: .workingTree(path: "hello.swift"),
            refreshToken: token,
            hunkEditing: true,
            changesSession: session
        )
        XCTAssertEqual(session.diffCache.count, 1)

        let model = DiffViewModel(repo: repo.repo, source: .workingTree(path: "hello.swift"), hunkEditing: true)
        model.bindSession(
            repo: repo.repo,
            source: .workingTree(path: "hello.swift"),
            fileID: "W:hello.swift",
            refreshToken: token,
            changesSession: session
        )
        XCTAssertFalse(model.isLoading)
        XCTAssertNotNil(model.document)
    }

    func testRevalidateOnWindowFocusSkipsFullReloadWhenGitMetadataUnchanged() async throws {
        let repo = try await TempRepo(initialFiles: ["README.md": "v1\n"])
        let store = RepositoryStore(repo: repo.repo)
        await store.reload()
        store.startWatching()
        defer { store.stopWatching() }

        // Give the async FSEvents watcher a moment to become active.
        try await Task.sleep(for: .milliseconds(250))

        store.noteWindowResignedKey()
        let actionUnchanged = await store.revalidateOnWindowFocus()
        XCTAssertEqual(actionUnchanged, .none, "Returning quickly with active watcher and unchanged metadata should skip reload")

        // Commit externally so HEAD + branch ref change -> must escalate to fullReload.
        try repo.write("README.md", "v2\n")
        try await repo.commitAll("external commit")
        let actionAfterCommit = await store.revalidateOnWindowFocus()
        XCTAssertEqual(actionAfterCommit, .fullReload)
        XCTAssertEqual(store.commits.first?.subject, "external commit")
    }

    func testClosedTabsOnlyRetainMostRecentRepositoryStore() throws {
        let workspace = WorkspaceStore(defaults: defaults)
        var stores: [RepositoryStore] = []
        var tabs: [RepositoryTab] = []
        for i in 0..<5 {
            let dir = try makeRepoDir("closed-\(i)")
            let store = RepositoryStore(repo: GitRepository(url: dir))
            store.markLoaded()
            stores.append(store)
            tabs.append(RepositoryTab(content: .repository(url: dir, store: store, error: nil)))
        }
        workspace.adoptTabsForTesting(tabs, active: tabs[0].id)

        // Close tabs 1, 2, 3, 4 sequentially.
        for i in 1..<5 {
            workspace.closeTab(tabs[i].id)
        }
        XCTAssertEqual(workspace.closedTabs.count, 4)
        XCTAssertTrue(workspace.closedTabs.last?.store === stores[4], "Most recently closed tab keeps its store for instant reopen")
        for older in workspace.closedTabs.dropLast() {
            XCTAssertNil(older.store, "Older closed tabs release their RepositoryStore to avoid retaining dead commit graphs")
        }

        // Reopening all 4 tabs still restores them in LIFO order.
        XCTAssertTrue(workspace.reopenClosedTab())
        XCTAssertTrue(workspace.activeTab?.store === stores[4])
        XCTAssertTrue(workspace.reopenClosedTab())
        XCTAssertEqual(workspace.activeTab?.url, stores[3].repo.url.standardizedFileURL)
    }

    func testBackgroundTabsExposeProbedBadgeWithoutStore() throws {
        let dir = try makeRepoDir("lazy-bg")
        let tab = RepositoryTab(content: .repository(url: dir, store: nil, error: nil))
        XCTAssertNil(tab.store)
        XCTAssertNil(tab.branchLabel)
        XCTAssertFalse(tab.isDirty)
        XCTAssertEqual(tab.aheadCount, 0)
        XCTAssertEqual(tab.behindCount, 0)

        tab.probedBadge = GitRepository.QuickBadgeStatus(branch: "feature/lazy", isDirty: true, ahead: 2, behind: 1)
        XCTAssertNil(tab.store)
        XCTAssertEqual(tab.branchLabel, "feature/lazy")
        XCTAssertTrue(tab.isDirty)
        XCTAssertEqual(tab.aheadCount, 2)
        XCTAssertEqual(tab.behindCount, 1)
    }

    /// Reproduces the `NSRangeException` crash in `CommitGraphTableView` when rapidly switching between
    /// repositories with different commit counts (or an unloaded tab) while the bottom panel shows a commit at a row
    /// index exceeding the previous table's `numberOfRows`.
    func testRapidTabSwitchingWithBottomPanelNeverCrashes() async throws {
        let previousInspectorStyle = UserDefaults.standard.string(forKey: CommitInspectorStyle.storageKey)
        UserDefaults.standard.set(CommitInspectorStyle.bottomPanel.rawValue, forKey: CommitInspectorStyle.storageKey)
        defer {
            if let previousInspectorStyle {
                UserDefaults.standard.set(previousInspectorStyle, forKey: CommitInspectorStyle.storageKey)
            } else {
                UserDefaults.standard.removeObject(forKey: CommitInspectorStyle.storageKey)
            }
        }

        let smallRepo = try await TempRepo(initialFiles: ["a.txt": "1\n"])
        try smallRepo.write("a.txt", "2\n"); try await smallRepo.commitAll("c2")

        let bigRepo = try await TempRepo(initialFiles: ["b.txt": "0\n"])
        for i in 1...45 {
            try bigRepo.write("b.txt", "\(i)\n")
            try await bigRepo.commitAll("commit \(i)")
        }

        let smallStore = RepositoryStore(repo: smallRepo.repo)
        let bigStore = RepositoryStore(repo: bigRepo.repo)
        await smallStore.reload()
        await bigStore.reload()
        XCTAssertGreaterThan(bigStore.commits.count, 40)

        // Select a commit far past `smallStore`'s row count.
        bigStore.selectedCommitID = bigStore.commits[35].id
        bigStore.showCommitInspector = true

        let unloadedDir = try makeRepoDir("unloaded-tab")
        let workspace = WorkspaceStore(defaults: defaults)
        let tabSmall = RepositoryTab(content: .repository(url: smallRepo.dir, store: smallStore, error: nil))
        let tabUnloaded = RepositoryTab(content: .repository(url: unloadedDir, store: nil, error: nil))
        let tabBig = RepositoryTab(content: .repository(url: bigRepo.dir, store: bigStore, error: nil))
        workspace.adoptTabsForTesting([tabSmall, tabUnloaded, tabBig], active: tabSmall.id)

        let root = RapidSwitchTestHost(workspace: workspace)
        let hv = NSHostingView(rootView: root)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = hv
        window.orderBack(nil)
        defer { window.close() }

        func pump() async {
            for _ in 0..<3 {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.004))
                await Task.yield()
                hv.layoutSubtreeIfNeeded()
                hv.displayIfNeeded()
            }
        }

        await pump()
        // Rapidly cycle small -> big (row 35 > 2) -> unloaded (nil) -> big (makeNSView with row 35 > 0) -> small -> big.
        let order: [UUID] = [tabBig.id, tabSmall.id, tabBig.id, tabUnloaded.id, tabBig.id, tabSmall.id, tabBig.id]
        for id in order {
            workspace.activeTabID = id
            await pump()
        }
        XCTAssertEqual(workspace.activeTabID, tabBig.id)
        XCTAssertEqual(bigStore.selectedCommitID, bigStore.commits[35].id)
    }
}

private struct RapidSwitchTestHost: View {
    @Bindable var workspace: WorkspaceStore

    var body: some View {
        RepositoryContentView(store: workspace.activeStore, workspace: workspace)
    }
}

/// Guards against the crash where git calls piled up until the app ran out of file descriptors.
@MainActor
final class GitProcessPressureTests: XCTestCase {
    /// Counts the distinct child processes seen while it runs.
    private final class ChildSampler: @unchecked Sendable {
        private let lock = NSLock()
        private var seen = Set<pid_t>()
        private var stopped = false

        init() {
            Thread.detachNewThread { [self] in
                while !isStopped {
                    var buffer = [pid_t](repeating: 0, count: 1024)
                    let n = proc_listchildpids(getpid(), &buffer, Int32(buffer.count * MemoryLayout<pid_t>.size))
                    lock.lock(); seen.formUnion(buffer.prefix(max(0, Int(n))).filter { $0 > 0 }); lock.unlock()
                    usleep(2_000)
                }
            }
        }

        private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
        var count: Int { lock.lock(); defer { lock.unlock() }; return seen.count }
        func stop() { lock.lock(); stopped = true; lock.unlock() }
    }

    private func openDescriptors() -> Int {
        (0..<getdtablesize()).reduce(0) { $0 + (fcntl($1, F_GETFD) != -1 ? 1 : 0) }
    }

    func testChangesPaneLoadsTheDiffOnce() async throws {
        let original = (0..<15_000).map { "let value\($0) = \($0)" }.joined(separator: "\n") + "\n"
        let repo = try await TempRepo(initialFiles: ["big.swift": original])
        try repo.write("big.swift", original.replacingOccurrences(of: "value7 ", with: "renamed7 "))
        let store = RepositoryStore(repo: repo.repo)
        await store.reload()
        store.sidebarSelection = .changes

        let sampler = ChildSampler()
        defer { sampler.stop() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1100, height: 700), styleMask: [.titled],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ChangesView(store: store))
        window.orderFront(nil)
        defer { window.close() }

        try await Task.sleep(for: .seconds(4))
        XCTAssertGreaterThan(store.sessionState.changes.diffCache.count, 0, "the diff should have loaded")
        print("PRESSURE diff children:", sampler.count)
        XCTAssertLessThan(sampler.count, 15, "opening one diff must not keep starting git")
    }

    func testFinishedGitRunsReleaseTheirDescriptors() async throws {
        let repo = try await TempRepo()
        let git = repo.git
        let baseline = openDescriptors()
        let peak = Task.detached { () -> Int in
            var peak = 0
            while !Task.isCancelled {
                let open = (0..<getdtablesize()).reduce(0) { $0 + (fcntl($1, F_GETFD) != -1 ? 1 : 0) }
                peak = max(peak, open)
                usleep(5_000)
            }
            return peak
        }
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<500 { group.addTask { _ = try? await git.run(["rev-parse", "HEAD"]) } }
        }
        peak.cancel()
        let top = await peak.value
        print("PRESSURE fds baseline \(baseline) peak \(top)")
        XCTAssertLessThan(top, baseline + 256)
    }
}

extension TabSessionStateTests {
    func testHistoryRevalidatesLoosePackedShallowGraftsAndReplace() async throws {
        let t = try await TempRepo()
        try t.write("a.txt", "two")
        try await t.commitAll("second")
        let store = RepositoryStore(repo: t.repo)
        await store.reload()
        let head = try XCTUnwrap(store.headSHA)
        XCTAssertEqual(store.commits.count, 2)
        func check(_ count: Int, line: UInt = #line) async {
            let action = await store.revalidateOnWindowFocus()
            XCTAssertEqual(action, .fullReload, line: line)
            XCTAssertEqual(store.commits.count, count, line: line)
            XCTAssertNil(store.toast, line: line)
        }
        try await t.g("branch", "nested/feature")
        await check(2)
        XCTAssertNotNil(store.sidebarRefs.local(named: "nested/feature"))
        try await t.g("pack-refs", "--all")
        await check(2)
        try await t.g("branch", "-D", "nested/feature")
        await check(2)
        XCTAssertNil(store.sidebarRefs.local(named: "nested/feature"))
        for file in [".git/shallow", ".git/info/grafts"] {
            try t.write(file, head + "\n")
            await check(1)
            try FileManager.default.removeItem(at: t.dir.appendingPathComponent(file))
            await check(2)
        }
        try await t.g("replace", "--graft", "HEAD")
        await check(1)
        try await t.g("replace", "-d", head)
        await store.refresh()
        XCTAssertEqual(store.commits.count, 2)
    }

    func testOverlappingReloadKeepsLatestHistoryFilter() async throws {
        let t = try await TempRepo()
        try await t.g("branch", "old")
        try t.write("a.txt", "new")
        try await t.commitAll("new")
        let store = RepositoryStore(repo: t.repo)
        let first = Task { await store.reload() }
        while !store.isLoading { await Task.yield() }
        store.branchFilter = "old"
        await store.refresh()
        await first.value
        XCTAssertFalse(store.isLoading)
        XCTAssertTrue(store.hasLoadedOnce)
        XCTAssertEqual(store.commits.map(\.subject), ["initial"])
        XCTAssertEqual(store.history.rows.map(\.id), store.commits.map(\.id))
        XCTAssertNil(store.toast)
    }
}

extension TabSessionStateTests {
    func testManyLooseRefsUseCanonicalFallbackAndStatusDoesNotHideHistoryChange() async throws {
        let t = try await TempRepo()
        let store = RepositoryStore(repo: t.repo)
        await store.reload()
        try await t.g("branch", "other")
        await store.refreshStatus()
        let action = await store.revalidateOnWindowFocus()
        XCTAssertEqual(action, .fullReload)
        XCTAssertNotNil(store.sidebarRefs.local(named: "other"))

        let input = (0..<520).map { "create refs/heads/team/topic-\($0) HEAD\n" }.joined()
        try await t.git.run(["update-ref", "--stdin"], stdin: input)
        let dirs = try await t.repo.gitDirectories()
        XCTAssertNil(GitRepository.MetadataFingerprint.HistoryInputs.capture(gitDir: dirs.gitDir, commonDir: dirs.commonDir))
        await store.reload()
        let canonical = try await t.repo.refs()
        XCTAssertEqual(store.refs.count, 522)
        XCTAssertTrue(store.refs == canonical)
        XCTAssertEqual(store.commits.first?.refs.count, 522)
        XCTAssertNil(store.toast)
    }
}

extension TabSessionStateTests {
    func testFetchAfterRefReadIsVisibleOnFirstFocus() async throws {
        for backend in ["packed", "loose", "reftable"] {
            let t = try await TempRepo()
            let source = try await TempRepo()
            try source.write("new", "from fetch")
            try await source.commitAll("fetched tip")
            if backend == "reftable" {
                try await t.g("refs", "migrate", "--ref-format=reftable")
            }
            let count = backend == "packed" ? 10_000 : 600
            let input = (0..<count).map { "create refs/heads/topic-\($0) HEAD\n" }.joined()
            try await t.git.run(["update-ref", "--stdin"], stdin: input)
            try await t.g("tag", "-a", "main", "-m", "annotated")
            if backend == "packed" { try await t.g("pack-refs", "--all") }
            let store = RepositoryStore(repo: t.repo)
            store.showRemoteBranches = true
            await store.reload()
            try await t.g("branch", "trigger", "HEAD")
            store.afterRefRead = {
                try await t.g("fetch", "--no-tags", source.dir.path, "refs/heads/main:refs/remotes/local/tip")
            }
            let action = await store.revalidateOnWindowFocus()
            XCTAssertEqual(action, .fullReload)
            XCTAssertNil(store.afterRefRead)
            XCTAssertNil(store.toast)
            let expected = try await t.repo.refs()
            XCTAssertEqual(expected.count, count + 4)
            XCTAssertTrue(store.refs == expected, backend)
            XCTAssertTrue(store.commits.contains { $0.subject == "fetched tip" }, backend)
            let head = try await t.repo.headSHA()
            XCTAssertEqual(store.headSHA, head)
        }
    }
}

extension TabSessionStateTests {
    func testSecondFetchDuringRetry() async throws {
        for backend in ["files", "loose", "reftable", "overflow"] {
            let t = try await TempRepo()
            let other = try await TempRepo()
            try other.write("new", "one")
            try await other.commitAll("first fetched tip")
            try await other.g("branch", "first")
            try other.write("new", "two")
            try await other.commitAll("retry fetched tip")
            if backend == "reftable" { try await t.g("refs", "migrate", "--ref-format=reftable") }
            if backend == "loose" || backend == "overflow" {
                let batch = (0..<(backend == "loose" ? 600 : 4200)).map { "create refs/heads/topic-\($0) HEAD\n" }.joined()
                try await t.git.run(["update-ref", "--stdin"], stdin: batch)
            }
            let store = RepositoryStore(repo: t.repo)
            store.showRemoteBranches = true
            store.afterRefRead = {
                try await t.g("fetch", "--no-tags", other.dir.path, "refs/heads/first:refs/remotes/local/tip")
                store.afterRefRead = {
                    try await t.g("fetch", "--no-tags", other.dir.path, "refs/heads/main:refs/remotes/local/tip")
                }
            }
            await store.reload()
            let expected = try await t.repo.refs()
            let head = try await t.repo.headSHA()
            XCTAssertNil(store.afterRefRead)
            XCTAssertNil(store.toast)
            XCTAssertEqual(store.headSHA, head)
            XCTAssertTrue(store.refs == expected, backend)
            XCTAssertTrue(store.commits.contains { $0.subject == "retry fetched tip" }, backend)
        }
    }

    func testLinkedOwnershipChangesWithoutMovingBranchTips() async throws {
        for backend in ["files", "reftable"] {
            let t = try await TempRepo()
            if backend == "reftable" { try await t.g("refs", "migrate", "--ref-format=reftable") }
            for branch in ["first", "next"] { try await t.g("branch", branch) }
            let dir = t.root.appendingPathComponent("linked")
            try await t.repo.addWorktree(at: dir.path, source: .existingBranch("first"))
            let linked = GitRunner(workingDirectory: dir)
            let store = RepositoryStore(repo: t.repo)
            await store.reload()
            try await linked.run(["switch", "-q", "next"])
            let action = await store.revalidateOnWindowFocus()
            XCTAssertEqual(action, .fullReload, backend)
            let expected = try await t.repo.refs()
            XCTAssertTrue(store.refs == expected, backend)
            XCTAssertEqual(store.worktrees.first(where: \.canOpen)?.branch, "next", backend)
            store.afterRefRead = { try await linked.run(["switch", "-q", "first"]) }
            await store.reload()
            let final = try await t.repo.refs()
            XCTAssertTrue(store.refs == final, backend)
            XCTAssertEqual(store.worktrees.first(where: \.canOpen)?.branch, "first", backend)
            XCTAssertEqual(store.refs.first(where: \.isCheckedOutElsewhere)?.name, "first", backend)
        }
    }
}

extension TabSessionStateTests {
    func testContinuousRefChangesKeepLastPublishedSnapshot() async throws {
        let t = try await TempRepo()
        let store = RepositoryStore(repo: t.repo)
        await store.reload()
        let initial = store.refs
        store.afterRefRead = {
            try await t.g("branch", "first")
            store.afterRefRead = {
                try await t.g("branch", "second")
                store.afterRefRead = { try await t.g("branch", "third") }
            }
        }
        await store.reload()
        XCTAssertEqual(store.refs, initial)
        XCTAssertNotNil(store.toast)
        XCTAssertTrue(store.needsRefresh)
        XCTAssertNil(store.afterRefRead)
        await store.reload()
        XCTAssertEqual(store.refs.count, 4)
        XCTAssertFalse(store.needsRefresh)
    }
}

extension TabSessionStateTests {
    func testLooseRefAboveScanLimitChangesWithoutFetch() async throws {
        let t = try await TempRepo()
        let input = (0..<4200).map { "create refs/heads/topic-\($0) HEAD\n" }.joined()
        try await t.git.run(["update-ref", "--stdin"], stdin: input)
        try t.write("b.txt", "new")
        try await t.commitAll("move target")
        let store = RepositoryStore(repo: t.repo)
        store.afterRefRead = {
            try await t.g("update-ref", "refs/heads/topic-4199", "HEAD")
        }
        await store.reload()
        let canonical = try await t.repo.refs()
        XCTAssertTrue(store.refs == canonical)
        XCTAssertEqual(store.sidebarRefs.local(named: "topic-4199")?.target, store.headSHA)
        XCTAssertNil(store.toast)
    }
}
