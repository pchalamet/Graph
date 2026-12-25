import SwiftUI
import XCTest
@testable import Graph

@MainActor
final class WorkspaceStoreTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!
    private var tempRoot: URL!

    override func setUp() {
        super.setUp()
        suiteName = "com.trongduong.graph.tests.workspace.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
        tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("GraphWorkspaceTests-\(UUID().uuidString)", isDirectory: true)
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

    private func makeStore() -> WorkspaceStore {
        WorkspaceStore(defaults: defaults)
    }

    private func makeRepoDir(_ relativePath: String) throws -> URL {
        let url = tempRoot.appendingPathComponent(relativePath, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url.standardizedFileURL
    }

    func testOpenRepositoryDeduplicatesExistingTab() throws {
        let store = makeStore()
        let repoA = try makeRepoDir("repoA")
        let repoB = try makeRepoDir("repoB")

        store.openRepository(repoA)
        store.openRepository(repoB)
        XCTAssertEqual(store.tabs.count, 2)
        XCTAssertEqual(store.activeTab?.url, repoB)

        store.openRepository(repoA)
        XCTAssertEqual(store.tabs.count, 2)
        XCTAssertEqual(store.activeTab?.url, repoA)
    }

    func testOpenRepositoryFromNewTabReplacesOrRemovesNewTab() throws {
        let store = makeStore()
        let repoA = try makeRepoDir("repoA")
        let repoB = try makeRepoDir("repoB")

        store.openNewTab()
        let firstNewTabID = try XCTUnwrap(store.activeTabID)
        XCTAssertTrue(store.activeTab?.isNewTab == true)

        store.openRepository(repoA, replacingTabID: firstNewTabID)
        XCTAssertEqual(store.tabs.count, 1)
        XCTAssertEqual(store.tabs.first?.id, firstNewTabID)
        XCTAssertEqual(store.tabs.first?.url, repoA)

        store.openNewTab()
        let secondNewTabID = try XCTUnwrap(store.activeTabID)
        XCTAssertEqual(store.tabs.count, 2)

        // Opening an already-open repo from a New Tab focuses the existing tab and removes the New Tab.
        store.openRepository(repoA, replacingTabID: secondNewTabID)
        XCTAssertEqual(store.tabs.count, 1)
        XCTAssertEqual(store.activeTab?.url, repoA)

        // Opening a distinct repo from a New Tab replaces it in place.
        store.openNewTab()
        let thirdNewTabID = try XCTUnwrap(store.activeTabID)
        store.openRepository(repoB, replacingTabID: thirdNewTabID)
        XCTAssertEqual(store.tabs.count, 2)
        XCTAssertEqual(store.activeTab?.url, repoB)
    }

    func testCloseTabSelectsAdjacentAndReturnsFalseOnLast() throws {
        let store = makeStore()
        let repoA = try makeRepoDir("repoA")
        let repoB = try makeRepoDir("repoB")
        let repoC = try makeRepoDir("repoC")

        store.openRepository(repoA)
        store.openRepository(repoB)
        store.openRepository(repoC)

        let idA = store.tabs[0].id
        let idB = store.tabs[1].id
        let idC = store.tabs[2].id

        store.selectTab(idB)
        XCTAssertTrue(store.closeTab(idB))
        XCTAssertEqual(store.activeTabID, idC)

        XCTAssertTrue(store.closeTab(idC))
        XCTAssertEqual(store.activeTabID, idA)

        XCTAssertFalse(store.closeTab(idA))
        XCTAssertTrue(store.tabs.isEmpty)
        XCTAssertNil(store.activeTabID)
    }

    func testSelectPreviousAndNextTabWrapAround() throws {
        let store = makeStore()
        let repoA = try makeRepoDir("repoA")
        let repoB = try makeRepoDir("repoB")
        let repoC = try makeRepoDir("repoC")

        store.openRepository(repoA)
        store.openRepository(repoB)
        store.openRepository(repoC)

        XCTAssertEqual(store.activeTab?.url, repoC)

        store.selectNextTab()
        XCTAssertEqual(store.activeTab?.url, repoA)

        store.selectPreviousTab()
        XCTAssertEqual(store.activeTab?.url, repoC)

        store.selectTab(at: 1)
        XCTAssertEqual(store.activeTab?.url, repoB)
    }

    func testCloseTabProtectsPinnedTabAndPersistedSession() throws {
        let store = makeStore()
        let repo = try makeRepoDir("pinned")
        store.openRepository(repo)
        let id = try XCTUnwrap(store.activeTabID)
        store.togglePin(id)

        XCTAssertTrue(store.closeTab(id))
        XCTAssertEqual(store.tabs.map(\.id), [id])
        XCTAssertEqual(store.activeTabID, id)
        XCTAssertFalse(store.canReopenClosedTab)

        let restored = makeStore()
        XCTAssertEqual(restored.tabs.map(\.url), [repo])
        XCTAssertTrue(restored.tabs[0].isPinned)
    }

    func testCloseOtherTabsKeepsPinsAndOnlyRecordsClosedUnpinnedTabs() throws {
        let store = makeStore()
        let pinA = try makeRepoDir("pinA")
        let pinB = try makeRepoDir("pinB")
        let kept = try makeRepoDir("kept")
        let closed = try makeRepoDir("closed")
        for url in [pinA, pinB, kept, closed] { store.openRepository(url) }
        store.togglePin(store.tabs[0].id)
        store.togglePin(store.tabs[1].id)
        let keptID = store.tabs[2].id

        store.closeOtherTabs(keeping: keptID)

        XCTAssertEqual(store.tabs.map(\.url), [pinA, pinB, kept])
        XCTAssertEqual(store.activeTabID, keptID)
        XCTAssertEqual(store.closedTabs.map(\.url), [closed])
        XCTAssertEqual(makeStore().tabs.map(\.url), [pinA, pinB, kept])

        // The same rule applies when the context menu belongs to a pinned tab.
        store.closeOtherTabs(keeping: store.tabs[0].id)
        XCTAssertEqual(store.tabs.map(\.url), [pinA, pinB])
        XCTAssertEqual(store.activeTab?.url, pinA)
        XCTAssertEqual(store.closedTabs.map(\.url), [closed, kept])
    }

    func testCloseTabsToRightKeepsPinsAndUpdatesSelectionOnlyIfClosed() throws {
        let store = makeStore()
        let pinA = try makeRepoDir("pinA")
        let pinB = try makeRepoDir("pinB")
        let repo = try makeRepoDir("repo")
        for url in [pinA, pinB, repo] { store.openRepository(url) }
        store.togglePin(store.tabs[0].id)
        store.togglePin(store.tabs[1].id)
        let pinAID = store.tabs[0].id
        let pinBID = store.tabs[1].id
        store.selectTab(pinBID)

        store.closeTabsToTheRight(of: pinAID)

        XCTAssertEqual(store.tabs.map(\.url), [pinA, pinB])
        XCTAssertEqual(store.activeTabID, pinBID)
        XCTAssertEqual(store.closedTabs.map(\.url), [repo])
        XCTAssertEqual(makeStore().tabs.map(\.url), [pinA, pinB])

        XCTAssertTrue(store.reopenClosedTab())
        store.closeTabsToTheRight(of: pinAID)
        XCTAssertEqual(store.activeTabID, pinAID)
        XCTAssertEqual(store.tabs.map(\.url), [pinA, pinB])

        store.closeTabsToTheRight(of: pinAID)
        XCTAssertEqual(store.closedTabs.map(\.url), [repo])
    }

    func testRemovedWorktreeClosesPinnedTab() throws {
        let workspace = makeStore()
        let source = try makeRepoStore("source")
        let removed = try makeRepoDir("worktree")
        workspace.openRepository(removed)
        workspace.togglePin(try XCTUnwrap(workspace.activeTabID))

        workspace.worktreesDidChange(from: source, removed: [removed.path])

        XCTAssertTrue(workspace.tabs.isEmpty)
        XCTAssertFalse(workspace.canReopenClosedTab)
        XCTAssertTrue(makeStore().tabs.isEmpty)
    }

    func testRemovedSubmoduleClosesPinnedNestedTab() throws {
        let workspace = makeStore()
        let source = try makeRepoStore("source")
        let removed = try makeRepoDir("source/submodule")
        workspace.openRepository(try makeRepoDir("source/submodule/nested"))
        workspace.togglePin(try XCTUnwrap(workspace.activeTabID))

        workspace.submodulesDidChange(from: source, removed: [removed.path])

        XCTAssertTrue(workspace.tabs.isEmpty)
        XCTAssertFalse(workspace.canReopenClosedTab)
        XCTAssertTrue(makeStore().tabs.isEmpty)
    }

    func testTogglePinKeepsPinnedTabsAtLeadingEdge() throws {
        let store = makeStore()
        let repoA = try makeRepoDir("repoA")
        let repoB = try makeRepoDir("repoB")
        let repoC = try makeRepoDir("repoC")

        store.openRepository(repoA)
        store.openRepository(repoB)
        store.openRepository(repoC)

        let idC = store.tabs[2].id
        store.togglePin(idC)

        XCTAssertEqual(store.tabs.map(\.url), [repoC, repoA, repoB])
        XCTAssertTrue(store.tabs[0].isPinned)

        let idB = store.tabs[2].id
        store.togglePin(idB)
        XCTAssertEqual(store.tabs.map(\.url), [repoC, repoB, repoA])

        store.togglePin(idC)
        XCTAssertEqual(store.tabs.map(\.url), [repoB, repoC, repoA])
        XCTAssertFalse(store.tabs[1].isPinned)
    }

    func testDisambiguatedTitleAddsParentOnlyOnNameCollision() throws {
        let store = makeStore()
        let workGraph = try makeRepoDir("work/Graph")
        let personalGraph = try makeRepoDir("personal/Graph")
        let uniqueRepo = try makeRepoDir("tools/Unique")

        store.openRepository(workGraph)
        store.openRepository(uniqueRepo)

        XCTAssertEqual(store.disambiguatedTitle(for: store.tabs[0]), "Graph")
        XCTAssertEqual(store.disambiguatedTitle(for: store.tabs[1]), "Unique")

        store.openRepository(personalGraph)
        XCTAssertEqual(store.disambiguatedTitle(for: store.tabs[0]), "work/Graph")
        XCTAssertEqual(store.disambiguatedTitle(for: store.tabs[1]), "Unique")
        XCTAssertEqual(store.disambiguatedTitle(for: store.tabs[2]), "personal/Graph")
    }

    func testPersistenceAndRestoreWithIsolatedDefaults() throws {
        let repoA = try makeRepoDir("repoA")
        let repoB = try makeRepoDir("repoB")

        let writer = makeStore()
        writer.openRepository(repoA)
        writer.openRepository(repoB)
        writer.togglePin(writer.tabs[1].id) // pin repoB -> moves to index 0
        writer.selectTab(writer.tabs[1].id) // select repoA

        let reader = makeStore()
        XCTAssertEqual(reader.tabs.map(\.url), [repoB, repoA])
        XCTAssertTrue(reader.tabs[0].isPinned)
        XCTAssertFalse(reader.tabs[1].isPinned)
        XCTAssertEqual(reader.activeTab?.url, repoA)
        // Restored tabs should be lazy-loaded (store is nil until activated).
        XCTAssertNil(reader.tabs[0].store)
    }

    // MARK: - Tab switching cost

    private func makeRepoStore(_ name: String) throws -> RepositoryStore {
        RepositoryStore(repo: GitRepository(url: try makeRepoDir(name)))
    }

    func testUnloadedStoreAlwaysNeedsReload() throws {
        let store = try makeRepoStore("repoA")
        XCTAssertFalse(store.hasLoadedOnce)
        XCTAssertTrue(store.needsReload())
    }

    func testFreshStoreSkipsReloadUntilStaleOrFlagged() throws {
        let store = try makeRepoStore("repoA")
        let loadedAt = Date()
        store.markLoaded(at: loadedAt)

        XCTAssertTrue(store.hasLoadedOnce)
        XCTAssertFalse(store.needsReload(now: loadedAt.addingTimeInterval(RepositoryStore.staleInterval - 1)))
        XCTAssertTrue(store.needsReload(now: loadedAt.addingTimeInterval(RepositoryStore.staleInterval + 1)))

        store.needsRefresh = true
        XCTAssertTrue(store.needsReload(now: loadedAt), "A flagged store reloads even when recently loaded")

        store.markLoaded(at: loadedAt)
        XCTAssertFalse(store.needsRefresh, "Loading clears the flag")
    }

    func testMarkBackgroundTabsStaleLeavesActiveTabAlone() throws {
        let workspace = makeStore()
        let storeA = try makeRepoStore("repoA")
        let storeB = try makeRepoStore("repoB")
        let tabA = RepositoryTab(content: .repository(url: storeA.repo.url, store: storeA, error: nil))
        let tabB = RepositoryTab(content: .repository(url: storeB.repo.url, store: storeB, error: nil))
        workspace.adoptTabsForTesting([tabA, tabB], active: tabA.id)
        storeA.markLoaded()
        storeB.markLoaded()

        workspace.markBackgroundTabsStale()

        XCTAssertFalse(storeA.needsRefresh)
        XCTAssertTrue(storeB.needsRefresh)
    }

    func testSelectTabPreservesSidebarVisibilityAndDoesNotFlashBusy() throws {
        let workspace = makeStore()
        let storeA = try makeRepoStore("repoA")
        let storeB = try makeRepoStore("repoB")
        let tabA = RepositoryTab(content: .repository(url: storeA.repo.url, store: storeA, error: nil))
        let tabB = RepositoryTab(content: .repository(url: storeB.repo.url, store: storeB, error: nil))
        workspace.adoptTabsForTesting([tabA, tabB], active: tabA.id)
        workspace.columnVisibility = .detailOnly
        storeA.markLoaded()
        storeB.markLoaded()

        workspace.selectTab(tabB.id)

        XCTAssertEqual(workspace.columnVisibility, .detailOnly)
        storeB.isLoading = true
        XCTAssertFalse(tabB.isBusy, "Background reloads must not show a spinner in the tab strip")
        storeB.isLoading = false
        storeB.busyOperation = "Fetching…"
        XCTAssertTrue(tabB.isBusy)
    }

    func testToggleLeftSidebarAndFocusSidebarFilter() throws {
        let workspace = makeStore()
        let store = try makeRepoStore("repo")
        let tab = RepositoryTab(content: .repository(url: store.repo.url, store: store, error: nil))
        workspace.adoptTabsForTesting([tab], active: tab.id)

        XCTAssertEqual(workspace.columnVisibility, .all)
        workspace.toggleLeftSidebar()
        XCTAssertEqual(workspace.columnVisibility, .detailOnly)
        workspace.toggleLeftSidebar()
        XCTAssertEqual(workspace.columnVisibility, .all)

        workspace.toggleLeftSidebar()
        XCTAssertEqual(workspace.columnVisibility, .detailOnly)
        workspace.focusSidebarFilter()
        XCTAssertEqual(workspace.columnVisibility, .all)
        XCTAssertEqual(store.focusSidebarFilterToken, 1)
    }

    // MARK: - Reopen closed tabs

    func testReopenClosedTabRestoresAtOriginalIndexAndLIFOOrder() throws {
        let store = makeStore()
        let repoA = try makeRepoDir("repoA")
        let repoB = try makeRepoDir("repoB")
        let repoC = try makeRepoDir("repoC")

        store.openRepository(repoA)
        store.openRepository(repoB)
        store.openRepository(repoC)

        let idB = store.tabs[1].id
        let idC = store.tabs[2].id

        store.closeTab(idB)
        store.closeTab(idC)
        XCTAssertTrue(store.canReopenClosedTab)

        XCTAssertTrue(store.reopenClosedTab())
        XCTAssertEqual(store.tabs.map(\.url), [repoA, repoC])
        XCTAssertEqual(store.activeTab?.url, repoC)

        XCTAssertTrue(store.reopenClosedTab())
        XCTAssertEqual(store.tabs.map(\.url), [repoA, repoB, repoC])
        XCTAssertEqual(store.activeTab?.url, repoB)

        XCTAssertFalse(store.canReopenClosedTab)
        XCTAssertFalse(store.reopenClosedTab())
    }

    func testUnpinAndCloseTabReopensUnpinnedAndPreservesGroupOrdering() throws {
        let store = makeStore()
        let repoA = try makeRepoDir("repoA")
        let repoB = try makeRepoDir("repoB")
        let repoC = try makeRepoDir("repoC")

        store.openRepository(repoA)
        store.openRepository(repoB)
        store.openRepository(repoC)

        store.togglePin(store.tabs[0].id) // repoA is pinned at index 0
        store.togglePin(store.tabs[1].id) // repoB is pinned at index 1
        let pinnedID = store.tabs[0].id
        XCTAssertTrue(store.unpinAndCloseTab(pinnedID))
        XCTAssertEqual(store.tabs.map(\.url), [repoB, repoC])
        XCTAssertFalse(store.closedTabs[0].isPinned)

        XCTAssertTrue(store.reopenClosedTab())
        XCTAssertEqual(store.tabs.map(\.url), [repoB, repoA, repoC])
        XCTAssertTrue(store.tabs[0].isPinned)
        XCTAssertFalse(store.tabs[1].isPinned)

        // Close unpinned repoA at index 1, then pin repoC (moves to index 1, pinnedCount becomes 2).
        // Reopening repoA must place it after the pinned group, not inside it.
        store.closeTab(store.tabs[1].id)
        store.togglePin(store.tabs[1].id) // repoC is now pinned at index 1
        XCTAssertEqual(store.tabs.map(\.url), [repoB, repoC])

        XCTAssertTrue(store.reopenClosedTab())
        XCTAssertEqual(store.tabs.map(\.url), [repoB, repoC, repoA])
        XCTAssertFalse(store.tabs[2].isPinned)
    }

    func testUnpinAndCloseLastTabRemovesPinFromPersistedSession() throws {
        let store = makeStore()
        store.openRepository(try makeRepoDir("pinned"))
        let id = try XCTUnwrap(store.activeTabID)
        store.togglePin(id)

        XCTAssertFalse(store.unpinAndCloseTab(id))
        XCTAssertTrue(makeStore().tabs.isEmpty)
        XCTAssertTrue(store.reopenClosedTab())
        XCTAssertFalse(store.tabs[0].isPinned)
    }

    func testReopenClosedTabIgnoresNewTabAndSkipsDeletedOrManuallyReopened() throws {
        let store = makeStore()
        let repoA = try makeRepoDir("repoA")
        let repoB = try makeRepoDir("repoB")

        store.openNewTab()
        let newTabID = try XCTUnwrap(store.activeTabID)
        store.closeTab(newTabID)
        XCTAssertFalse(store.canReopenClosedTab)

        store.openRepository(repoA)
        store.openRepository(repoB)
        store.closeTab(store.tabs[0].id) // repoA
        store.closeTab(store.tabs[0].id) // repoB

        // Manually reopening repoA removes it from the closed stack.
        store.openRepository(repoA)
        XCTAssertEqual(store.closedTabs.map(\.url), [repoB])

        // Closing repoA again puts it on top, then deleting repoA on disk causes reopen to skip it and restore repoB.
        store.closeTab(store.tabs[0].id)
        try FileManager.default.removeItem(at: repoA)

        XCTAssertTrue(store.reopenClosedTab())
        XCTAssertEqual(store.tabs.map(\.url), [repoB])
        XCTAssertFalse(store.canReopenClosedTab)
    }

    func testReopenClosedTabAfterCloseOtherAndCloseToRight() throws {
        let store = makeStore()
        let repoA = try makeRepoDir("repoA")
        let repoB = try makeRepoDir("repoB")
        let repoC = try makeRepoDir("repoC")

        store.openRepository(repoA)
        store.openRepository(repoB)
        store.openRepository(repoC)

        store.closeTabsToTheRight(of: store.tabs[0].id)
        XCTAssertEqual(store.tabs.map(\.url), [repoA])

        XCTAssertTrue(store.reopenClosedTab())
        XCTAssertTrue(store.reopenClosedTab())
        XCTAssertEqual(store.tabs.map(\.url), [repoA, repoB, repoC])

        store.closeOtherTabs(keeping: store.tabs[1].id)
        XCTAssertEqual(store.tabs.map(\.url), [repoB])

        XCTAssertTrue(store.reopenClosedTab())
        XCTAssertTrue(store.reopenClosedTab())
        XCTAssertEqual(store.tabs.map(\.url), [repoA, repoB, repoC])
    }

    func testReopenClosedTabAfterClosingLastTab() throws {
        let store = makeStore()
        let repoA = try makeRepoDir("repoA")

        store.openRepository(repoA)
        XCTAssertFalse(store.closeTab(store.tabs[0].id))
        XCTAssertTrue(store.tabs.isEmpty)
        XCTAssertNil(store.activeTabID)
        XCTAssertTrue(store.canReopenClosedTab)

        XCTAssertTrue(store.reopenClosedTab())
        XCTAssertEqual(store.tabs.map(\.url), [repoA])
        XCTAssertEqual(store.activeTab?.url, repoA)
    }

    func testReopenClosedTabPreservesRepositoryStoreInstance() throws {
        let workspace = makeStore()
        let storeA = try makeRepoStore("repoA")
        let storeB = try makeRepoStore("repoB")
        storeA.markLoaded()
        storeB.markLoaded()
        let tabA = RepositoryTab(content: .repository(url: storeA.repo.url, store: storeA, error: nil))
        let tabB = RepositoryTab(content: .repository(url: storeB.repo.url, store: storeB, error: nil))
        workspace.adoptTabsForTesting([tabA, tabB], active: tabB.id)

        XCTAssertTrue(workspace.closeTab(tabB.id))
        XCTAssertTrue(workspace.reopenClosedTab())

        XCTAssertEqual(workspace.tabs.count, 2)
        XCTAssertTrue(workspace.activeTab?.store === storeB)
    }

    // MARK: - Cmd+W close routing

    private func keyDown(_ key: String, _ modifiers: NSEvent.ModifierFlags, in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
            windowNumber: window.windowNumber, context: nil, characters: key,
            charactersIgnoringModifiers: key, isARepeat: false, keyCode: 13
        ))
    }

    private func makeWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    func testCloseShortcutClosesWorkspaceTab() throws {
        let workspace = makeStore()
        let repoA = try makeRepoDir("repoA")
        let repoB = try makeRepoDir("repoB")
        workspace.openRepository(repoA)
        workspace.openRepository(repoB)
        let window = makeWindow()
        window.orderBack(nil)
        defer { window.close() }
        workspace.window = window

        XCTAssertTrue(GraphCommands.handleCloseShortcut(try keyDown("w", .command, in: window), workspace: workspace))
        XCTAssertEqual(workspace.tabs.map(\.url), [repoA])
    }

    func testCloseShortcutLeavesOtherKeysAndWindowsAlone() throws {
        let workspace = makeStore()
        workspace.openRepository(try makeRepoDir("repoA"))
        let window = makeWindow()
        let other = makeWindow()
        // Window numbers are only assigned once a window has a backing device.
        window.orderBack(nil)
        other.orderBack(nil)
        defer { window.close(); other.close() }
        workspace.window = window

        let passedThrough = [
            try keyDown("w", .command, in: other),
            try keyDown("w", [.command, .shift], in: window),
            try keyDown("w", [.command, .option], in: window),
            try keyDown("t", .command, in: window),
        ]
        for event in passedThrough {
            XCTAssertFalse(GraphCommands.handleCloseShortcut(event, workspace: workspace))
        }
        XCTAssertEqual(workspace.tabs.count, 1)
    }

    func testCloseShortcutConsumesPinnedTabEventWithoutClosingOrSwitching() throws {
        let workspace = makeStore()
        workspace.openRepository(try makeRepoDir("pinned"))
        let pinnedID = try XCTUnwrap(workspace.activeTabID)
        workspace.togglePin(pinnedID)
        let window = makeWindow()
        window.orderBack(nil)
        defer { window.close() }
        workspace.window = window

        for hasOtherTab in [false, true] {
            if hasOtherTab { workspace.openRepository(try makeRepoDir("other")) }
            workspace.selectTab(pinnedID)
            let ids = workspace.tabs.map(\.id)

            XCTAssertTrue(GraphCommands.handleCloseShortcut(try keyDown("w", .command, in: window), workspace: workspace))
            XCTAssertEqual(workspace.tabs.map(\.id), ids)
            XCTAssertEqual(workspace.activeTabID, pinnedID)
            XCTAssertTrue(window.isVisible)
            XCTAssertFalse(workspace.canReopenClosedTab)

            // Explicit window closing remains available through the menu shortcut.
            XCTAssertFalse(GraphCommands.handleCloseShortcut(
                try keyDown("w", [.command, .shift], in: window), workspace: workspace
            ))
        }
    }

    func testHandleCloseCommandProtectsPinnedTabWithoutWindowFallback() throws {
        let workspace = makeStore()
        workspace.openRepository(try makeRepoDir("pinned"))
        let pinnedID = try XCTUnwrap(workspace.activeTabID)
        workspace.togglePin(pinnedID)
        let window = makeWindow()
        defer { window.close() }
        workspace.window = window

        let outcome = GraphCommands.handleCloseCommand(
            workspace: workspace,
            focusedWorkspace: nil,
            keyWindow: window,
            dismissWorkspaceWindow: { XCTFail("A pinned tab must not fall through to closing the workspace") },
            closeOtherWindow: { _ in XCTFail("No other window should close") }
        )

        XCTAssertEqual(outcome, .none)
        XCTAssertEqual(workspace.tabs.map(\.id), [pinnedID])
        XCTAssertFalse(workspace.canReopenClosedTab)
    }

    /// Rebuilding the File menu used to deadlock the main thread when menu items were edited from a notification.
    func testRebuildingFileMenuReturns() throws {
        let menu = try XCTUnwrap(NSApp.mainMenu?.items.compactMap(\.submenu).first { $0.title == "File" })
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        XCTAssertFalse(menu.items.isEmpty)
    }

    func testHandleCloseCommandClosesActiveTabBeforeWindowEvenWithoutFocusedValue() throws {
        let workspace = makeStore()
        let repoA = try makeRepoDir("repoA")
        let repoB = try makeRepoDir("repoB")
        workspace.openRepository(repoA)
        workspace.openRepository(repoB)

        let workspaceWindow = NSWindow()
        workspace.window = workspaceWindow

        var dismissedWorkspace = false
        var closedOther: NSWindow?

        let outcome = GraphCommands.handleCloseCommand(
            workspace: workspace,
            focusedWorkspace: nil,
            keyWindow: workspaceWindow,
            dismissWorkspaceWindow: { dismissedWorkspace = true },
            closeOtherWindow: { closedOther = $0 }
        )

        XCTAssertEqual(outcome, .closedTab)
        XCTAssertFalse(dismissedWorkspace)
        XCTAssertNil(closedOther)
        XCTAssertEqual(workspace.tabs.map(\.url), [repoA])
    }

    func testHandleCloseCommandKeepsWindowOpenOnLastTabAndClosesItNextTime() throws {
        let workspace = makeStore()
        let repoA = try makeRepoDir("repoA")
        workspace.openRepository(repoA)

        let workspaceWindow = NSWindow()
        workspace.window = workspaceWindow

        var dismissedWorkspace = false
        var closedOther: NSWindow?

        func pressClose() -> GraphCommands.CloseCommandOutcome {
            GraphCommands.handleCloseCommand(
                workspace: workspace,
                focusedWorkspace: nil,
                keyWindow: workspaceWindow,
                dismissWorkspaceWindow: { dismissedWorkspace = true },
                closeOtherWindow: { closedOther = $0 }
            )
        }

        XCTAssertEqual(pressClose(), .closedTab)
        XCTAssertFalse(dismissedWorkspace)
        XCTAssertTrue(workspace.tabs.isEmpty)
        XCTAssertTrue(workspace.canReopenClosedTab)

        XCTAssertEqual(pressClose(), .closedWorkspaceWindow)
        XCTAssertTrue(dismissedWorkspace)
        XCTAssertNil(closedOther)
    }

    func testHandleCloseCommandClosesWorkspaceWindowWhenEmpty() throws {
        let workspace = makeStore()
        let workspaceWindow = NSWindow()
        workspace.window = workspaceWindow

        var dismissedWorkspace = false
        var closedOther: NSWindow?

        let outcome = GraphCommands.handleCloseCommand(
            workspace: workspace,
            focusedWorkspace: nil,
            keyWindow: workspaceWindow,
            dismissWorkspaceWindow: { dismissedWorkspace = true },
            closeOtherWindow: { closedOther = $0 }
        )

        XCTAssertEqual(outcome, .closedWorkspaceWindow)
        XCTAssertTrue(dismissedWorkspace)
        XCTAssertNil(closedOther)
    }

    func testHandleCloseCommandClosesOtherWindowWithoutTouchingTabs() throws {
        let workspace = makeStore()
        let repoA = try makeRepoDir("repoA")
        workspace.openRepository(repoA)

        let workspaceWindow = NSWindow()
        let diffWindow = NSWindow()
        workspace.window = workspaceWindow

        var dismissedWorkspace = false
        var closedOther: NSWindow?

        let outcome = GraphCommands.handleCloseCommand(
            workspace: workspace,
            focusedWorkspace: nil,
            keyWindow: diffWindow,
            dismissWorkspaceWindow: { dismissedWorkspace = true },
            closeOtherWindow: { closedOther = $0 }
        )

        XCTAssertEqual(outcome, .closedOtherWindow)
        XCTAssertFalse(dismissedWorkspace)
        XCTAssertTrue(closedOther === diffWindow)
        XCTAssertEqual(workspace.tabs.map(\.url), [repoA])
    }

    func testToolbarActionTracksOwnLoadingWithoutHijackingCenterPill() async throws {
        let repoURL = tempRoot.appendingPathComponent("repoA", isDirectory: true)
        let repo = try await GitRepository.create(at: repoURL)
        let store = RepositoryStore(repo: repo)
        let tab = RepositoryTab(content: .repository(url: repo.url, store: store, error: nil))

        let started = AsyncStream<Void>.makeStream()
        let release = AsyncStream<Void>.makeStream()

        let task = Task {
            await store.perform("Pushing…", reload: .workingTree, toolbarAction: .push) { _ in
                started.continuation.yield()
                for await _ in release.stream { break }
            }
        }

        for await _ in started.stream { break }
        XCTAssertTrue(store.isRunning(.push))
        XCTAssertFalse(store.isRunning(.fetch))
        XCTAssertNil(store.busyOperation, "Toolbar actions should show loading on their own item, not the center pill")
        XCTAssertTrue(tab.isBusy)

        release.continuation.finish()
        _ = await task.value

        XCTAssertFalse(store.isRunning(.push))
        XCTAssertFalse(tab.isBusy)

        // Non-toolbar operations still drive the center pill.
        let nonToolbarStarted = AsyncStream<Void>.makeStream()
        let nonToolbarRelease = AsyncStream<Void>.makeStream()
        let nonToolbarTask = Task {
            await store.perform("Committing…", reload: .workingTree) { _ in
                nonToolbarStarted.continuation.yield()
                for await _ in nonToolbarRelease.stream { break }
            }
        }
        for await _ in nonToolbarStarted.stream { break }
        XCTAssertEqual(store.busyOperation, "Committing…")
        XCTAssertTrue(tab.isBusy)
        nonToolbarRelease.continuation.finish()
        _ = await nonToolbarTask.value
        XCTAssertNil(store.busyOperation)
    }
}

@MainActor
final class ShortcutHintsTests: XCTestCase {
    private func wait() async throws { try await Task.sleep(for: .milliseconds(120)) }

    func testShowsOnlyAfterCommandIsHeldAlone() async throws {
        let hints = ShortcutHints(delay: .milliseconds(30))
        hints.flagsChanged([.command, .shift])
        try await wait()
        XCTAssertFalse(hints.isVisible)

        hints.flagsChanged(.command)
        XCTAssertFalse(hints.isVisible, "Not before the delay")
        try await wait()
        XCTAssertTrue(hints.isVisible)

        hints.flagsChanged([])
        XCTAssertFalse(hints.isVisible)
    }

    func testQuickShortcutOrFocusLossNeverLeavesHintsUp() async throws {
        let hints = ShortcutHints(delay: .milliseconds(30))
        hints.flagsChanged(.command)
        hints.hide() // key pressed before the delay, e.g. ⌘C
        try await wait()
        XCTAssertFalse(hints.isVisible)

        hints.flagsChanged(.command)
        try await wait()
        hints.hide() // window resigned key
        XCTAssertFalse(hints.isVisible)
    }
}

final class TabDragTests: XCTestCase {
    private func drag(source: Int, range: ClosedRange<Int>, translation: CGFloat) -> TabDrag {
        TabDrag(id: UUID(), source: source, range: range, slot: 100, translation: translation)
    }

    func testSwapsOncePastANeighboursMidpoint() {
        XCTAssertEqual(drag(source: 1, range: 0...3, translation: 49).target, 1)
        XCTAssertEqual(drag(source: 1, range: 0...3, translation: 51).target, 2)
        XCTAssertEqual(drag(source: 1, range: 0...3, translation: -51).target, 0)
    }

    func testPassedTabsSlideOneSlotTowardsTheSource() {
        let right = drag(source: 0, range: 0...3, translation: 210)
        XCTAssertEqual((0...3).map { right.offset(at: $0) }, [210, -100, -100, 0])

        let left = drag(source: 3, range: 0...3, translation: -190)
        XCTAssertEqual((0...3).map { left.offset(at: $0) }, [0, 100, 100, -190])
    }

    func testStaysInsideItsPinnedOrUnpinnedGroup() {
        let beyondEnd = drag(source: 2, range: 2...3, translation: -500)
        XCTAssertEqual(beyondEnd.target, 2)
        XCTAssertEqual(beyondEnd.draggedOffset, 0)
        XCTAssertEqual(beyondEnd.offset(at: 1), 0)

        let farRight = drag(source: 2, range: 2...3, translation: 500)
        XCTAssertEqual(farRight.target, 3)
        XCTAssertEqual(farRight.draggedOffset, 100)
    }
}

@MainActor
final class SecondaryWindowEscapeTests: XCTestCase {
    private func escapeEvent(in window: NSWindow) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: "\u{1b}",
            charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53
        ))
    }

    private func pumpRunLoop(_ duration: TimeInterval = 0.04) {
        RunLoop.main.run(until: Date().addingTimeInterval(duration))
    }

    private func host<V: View>(_ view: V, size: NSSize = NSSize(width: 800, height: 600)) -> (NSWindow, NSHostingView<V>) {
        let hv = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = hv
        window.makeKeyAndOrderFront(nil)
        hv.layoutSubtreeIfNeeded()
        pumpRunLoop()
        return (window, hv)
    }

    private func firstDescendant<T: NSView>(of type: T.Type, in view: NSView?) -> T? {
        guard let view else { return nil }
        if let match = view as? T { return match }
        for sub in view.subviews {
            if let match = firstDescendant(of: type, in: sub) { return match }
        }
        return nil
    }

    func testEscapeToCloseFiresWithoutFocusedControl() throws {
        var closed = false
        let (window, _) = host(Text("Secondary").frame(width: 240, height: 120).escapeToClose { closed = true })
        defer { window.close() }

        window.makeFirstResponder(window)
        window.sendEvent(try escapeEvent(in: window))
        pumpRunLoop()

        XCTAssertTrue(closed)
    }

    func testEscapeDismissesOpenPopoverBeforeClosing() throws {
        struct PopoverHarness: View {
            let onPopoverChange: (Bool) -> Void
            let onClose: () -> Void
            @State private var showInfo = false

            var body: some View {
                Text("Info")
                    .onAppear { showInfo = true }
                    .popover(isPresented: $showInfo) { Text("Details").padding() }
                    .dismissesOnEscape($showInfo)
                    .onChange(of: showInfo) { _, shown in onPopoverChange(shown) }
                    .frame(width: 300, height: 200)
                    .escapeToClose(onClose)
            }
        }

        var popoverShown = false
        var closed = false
        let (window, _) = host(PopoverHarness(onPopoverChange: { popoverShown = $0 }, onClose: { closed = true }))
        defer { window.close() }

        pumpRunLoop(0.5)
        XCTAssertTrue(popoverShown)

        // The parent window can stay key while a popover without focusable content is open.
        window.makeFirstResponder(window)
        window.sendEvent(try escapeEvent(in: window))
        pumpRunLoop(0.5)
        XCTAssertFalse(popoverShown)
        XCTAssertFalse(closed)

        window.sendEvent(try escapeEvent(in: window))
        pumpRunLoop()
        XCTAssertTrue(closed)
    }

    func testDiffEscapeClearsTextSelectionThenFindBarThenCloses() throws {
        let old = ["let a = 1", "let b = 2"]
        let new = ["let a = 1", "let b = 3"]
        let doc = DiffDocument.build(old: old, new: new, ops: LineDiff.diff(old, new), context: 2, minimumCollapse: 100)
        let repo = GitRepository(url: URL(fileURLWithPath: "/tmp"))
        let model = DiffViewModel(repo: repo, source: .workingTree(path: "a.swift"), hunkEditing: false)
        model.isFindPresented = true

        var closed = false
        let snap = DiffTableSnapshot(document: doc, version: 1, mode: .sideBySide, expanded: [], wrap: false,
                                     horizontalOffset: 0, currentChange: 0, scrollRequest: 0, hunkEntries: [:])
        let root = VStack(spacing: 0) {
            if model.isFindPresented { DiffFindBar(model: model) }
            DiffTableView(snapshot: snap, model: model)
        }
        .escapeToClose {
            if model.isFindPresented && !model.isShowingVisualOrBinary {
                model.closeFind()
            } else {
                closed = true
            }
        }

        let (window, hv) = host(root)
        defer { window.close() }

        let table = try XCTUnwrap(firstDescendant(of: DiffNSTableView.self, in: hv))
        window.makeFirstResponder(table)
        table.selectAll(nil)
        XCTAssertNotNil(table.coordinator?.textSelection)

        // 1st Escape clears active text selection without dismissing Find or closing the window.
        window.sendEvent(try escapeEvent(in: window))
        pumpRunLoop()
        XCTAssertNil(table.coordinator?.textSelection)
        XCTAssertTrue(model.isFindPresented)
        XCTAssertFalse(closed)

        // 2nd Escape dismisses the unfocused Find bar without closing the window.
        window.sendEvent(try escapeEvent(in: window))
        pumpRunLoop()
        XCTAssertFalse(model.isFindPresented)
        XCTAssertFalse(closed)

        // 3rd Escape closes the window.
        window.sendEvent(try escapeEvent(in: window))
        pumpRunLoop()
        XCTAssertTrue(closed)
    }

    func testFileHistoryFilterClearsBeforeDismissingFindBarOrClosing() throws {
        let repo = GitRepository(url: URL(fileURLWithPath: "/tmp"))
        let model = DiffViewModel(repo: repo, source: .workingTree(path: "a.swift"), hunkEditing: false)
        model.isFindPresented = true

        var closed = false
        let root = FileHistoryPanel(model: model)
            .frame(width: 300, height: 400)
            .escapeToClose {
                if model.isFindPresented && !model.isShowingVisualOrBinary {
                    model.closeFind()
                } else {
                    closed = true
                }
            }

        let (window, hv) = host(root, size: NSSize(width: 320, height: 420))
        defer { window.close() }

        let filterField = try XCTUnwrap(firstDescendant(of: NSTextField.self, in: hv))
        window.makeFirstResponder(filterField)
        let filterEditor = try XCTUnwrap(window.firstResponder as? NSTextView)
        filterEditor.insertText("fix", replacementRange: NSRange(location: NSNotFound, length: 0))
        pumpRunLoop()
        XCTAssertEqual(filterField.stringValue, "fix")

        // 1st Escape clears non-empty filter text without dismissing Find or closing.
        window.sendEvent(try escapeEvent(in: window))
        pumpRunLoop()
        XCTAssertEqual(filterField.stringValue, "")
        XCTAssertTrue(model.isFindPresented)
        XCTAssertFalse(closed)

        // 2nd Escape on empty filter bubbles to dismiss Find bar first.
        window.sendEvent(try escapeEvent(in: window))
        pumpRunLoop()
        XCTAssertFalse(model.isFindPresented)
        XCTAssertFalse(closed)

        // 3rd Escape closes the window.
        window.sendEvent(try escapeEvent(in: window))
        pumpRunLoop()
        XCTAssertTrue(closed)
    }

    func testCompareFindBindingDismissesUnfocusedFindBeforeClosing() throws {
        struct CompareEscapeHarness: View {
            let repo: GitRepository
            let onClose: () -> Void
            @State private var findToken = 0
            @State private var isFindPresented = false

            var body: some View {
                VStack(spacing: 0) {
                    Button("Open Find") { findToken &+= 1 }
                    DiffContentView(
                        repo: repo,
                        source: .workingTree(path: "a.swift"),
                        findTriggerToken: findToken,
                        isFindPresented: $isFindPresented
                    )
                }
                .escapeToClose {
                    if isFindPresented { isFindPresented = false }
                    else { onClose() }
                }
            }
        }

        var closed = false
        let repo = GitRepository(url: URL(fileURLWithPath: "/tmp"))
        let (window, hv) = host(CompareEscapeHarness(repo: repo) { closed = true })
        defer { window.close() }

        let openFindButton = try XCTUnwrap(firstDescendant(of: NSButton.self, in: hv))
        openFindButton.performClick(nil)
        pumpRunLoop(0.08)

        // Confirm DiffFindBar appeared (its TextField is in the view hierarchy), then blur focus.
        XCTAssertNotNil(firstDescendant(of: NSTextField.self, in: hv))
        window.makeFirstResponder(window)
        pumpRunLoop()

        // 1st Escape dismisses the unfocused Find bar without closing the window.
        window.sendEvent(try escapeEvent(in: window))
        pumpRunLoop(0.08)
        XCTAssertFalse(closed)
        XCTAssertNil(firstDescendant(of: NSTextField.self, in: hv))

        // 2nd Escape closes the window.
        window.sendEvent(try escapeEvent(in: window))
        pumpRunLoop()
        XCTAssertTrue(closed)
    }

    func testSettingsWindowEscapeClearsSearchThenClosesAndRespectsSheet() throws {
        let controller = SettingsWindowController.shared
        defer { controller.close(); pumpRunLoop() }

        // 1. Escape with no focus closes Settings immediately.
        controller.show()
        pumpRunLoop(0.08)
        let firstWindow = try XCTUnwrap(controller.window)
        XCTAssertTrue(firstWindow.isVisible)
        firstWindow.makeFirstResponder(firstWindow)
        firstWindow.sendEvent(try escapeEvent(in: firstWindow))
        pumpRunLoop(0.08)
        XCTAssertFalse(firstWindow.isVisible)

        // 2. Escape in non-empty Search clears query first; second Escape closes Settings.
        controller.show()
        pumpRunLoop(0.08)
        let secondWindow = try XCTUnwrap(controller.window)
        let searchField = try XCTUnwrap(firstDescendant(of: NSTextField.self, in: secondWindow.contentView))
        secondWindow.makeFirstResponder(searchField)
        let searchEditor = try XCTUnwrap(secondWindow.firstResponder as? NSTextView)
        searchEditor.insertText("git", replacementRange: NSRange(location: NSNotFound, length: 0))
        pumpRunLoop(0.06)
        XCTAssertEqual(searchField.stringValue, "git")

        secondWindow.sendEvent(try escapeEvent(in: secondWindow))
        pumpRunLoop(0.06)
        XCTAssertTrue(secondWindow.isVisible)
        XCTAssertEqual(searchField.stringValue, "")

        secondWindow.sendEvent(try escapeEvent(in: secondWindow))
        pumpRunLoop(0.08)
        XCTAssertFalse(secondWindow.isVisible)

        // 3. Escape routed to Settings does not close it while a sheet is attached.
        controller.show()
        pumpRunLoop(0.08)
        let thirdWindow = try XCTUnwrap(controller.window)
        let sheet = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 100),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        sheet.isReleasedWhenClosed = false
        thirdWindow.beginSheet(sheet)
        pumpRunLoop(0.06)
        XCTAssertNotNil(thirdWindow.attachedSheet)

        thirdWindow.sendEvent(try escapeEvent(in: thirdWindow))
        pumpRunLoop(0.06)
        XCTAssertTrue(thirdWindow.isVisible)
        thirdWindow.endSheet(sheet)
        pumpRunLoop(0.06)
    }

    #if DEBUG
    func testDesignSystemViewClosesOnEscapeDespiteEmbeddedSheetScaffolds() throws {
        var closed = false
        let (window, _) = host(
            DesignSystemView(onClose: { closed = true })
                .environment(\.appearance, AppearanceStore.shared.snapshot),
            size: NSSize(width: 900, height: 700)
        )
        defer { window.close() }

        window.makeFirstResponder(window)
        window.sendEvent(try escapeEvent(in: window))
        pumpRunLoop()

        XCTAssertTrue(closed)
    }
    #endif
}
