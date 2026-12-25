import AppKit
import SwiftUI
import XCTest
@testable import Graph

@MainActor
final class RepositoryWindowTests: XCTestCase {
    func testBottomPanelDetailsDoNotLeaveAnInspectorAtTheWindowEdge() async throws {
        let repo = try await TempRepo(initialFiles: ["a.txt": "one\n"])
        let store = RepositoryStore(repo: repo.repo)
        await store.reload()
        let selectedCommitID = try XCTUnwrap(store.commits.first?.id)
        store.selectedCommitID = selectedCommitID
        store.showCommitInspector = true

        let suiteName = "graph.test.window.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set(CommitInspectorStyle.bottomPanel.rawValue, forKey: CommitInspectorStyle.storageKey)
        let workspace = WorkspaceStore(defaults: defaults)
        let tab = RepositoryTab(content: .repository(url: repo.dir, store: store, error: nil))
        workspace.adoptTabsForTesting([tab], active: tab.id)

        let host = NSHostingView(rootView: RepositoryContentView(store: store, workspace: workspace)
            .defaultAppStorage(defaults))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1380, height: 820),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        await settle(window)

        XCTAssertFalse(splitControllers(in: host).isEmpty, "Exercise the native split view")
        for selection in [SidebarItem.history, .conflicts, .changes] {
            store.sidebarSelection = selection
            for width: CGFloat in [1040, 1440] {
                window.setContentSize(NSSize(width: width, height: 820))
                await settle(window)
                XCTAssertTrue(inspectorItems(in: host).isEmpty,
                              "Bottom panel details must not register a collapsed inspector that AppKit can drag open")
                let contentItem = try XCTUnwrap(splitControllers(in: host).first?.splitViewItems.last {
                    $0.behavior != .inspector && $0.behavior != .sidebar
                })
                let content = contentItem.viewController.view
                XCTAssertEqual(content.convert(content.bounds, to: host).maxX, host.bounds.maxX, accuracy: 1,
                               "The content must fill the right edge after resizing")
            }
        }
        XCTAssertTrue(store.showCommitInspector, "Resizing must preserve the bottom panel expansion state")

        store.sidebarSelection = .history
        for style in [CommitInspectorStyle.rightPanel, .bottomPanel, .rightPanel, .bottomPanel] {
            defaults.set(style.rawValue, forKey: CommitInspectorStyle.storageKey)
            await settle(window)
            XCTAssertTrue(inspectorItems(in: host).isEmpty)
            let handles = inspectorHandles(in: host)
            XCTAssertEqual(handles.count, style == .rightPanel ? 1 : 0)
            if style == .rightPanel {
                let handle = try XCTUnwrap(handles.first)
                let width = host.bounds.maxX - handle.convert(handle.bounds, to: host).midX
                XCTAssertGreaterThanOrEqual(width, Sizing.commitInspectorWidth.min - 1)
                XCTAssertLessThanOrEqual(width, Sizing.commitInspectorWidth.max + 1)
            }
            XCTAssertEqual(store.selectedCommitID, selectedCommitID)
            XCTAssertTrue(store.showCommitInspector, "Switching styles must preserve the expanded commit")
        }
    }

    private func inspectorHandles(in view: NSView) -> [InspectorDivider.Handle] {
        let handle = view as? InspectorDivider.Handle
        let current = handle.flatMap { $0.actions?.axis == .horizontal ? [$0] : nil } ?? []
        return current + view.subviews.flatMap { inspectorHandles(in: $0) }
    }

    private func splitControllers(in view: NSView) -> [NSSplitViewController] {
        let controller = (view as? NSSplitView)?.delegate as? NSSplitViewController
        return (controller.map { [$0] } ?? []) + view.subviews.flatMap { splitControllers(in: $0) }
    }

    private func inspectorItems(in view: NSView) -> [NSSplitViewItem] {
        splitControllers(in: view).flatMap(\.splitViewItems).filter { $0.behavior == .inspector }
    }

    private func settle(_ window: NSWindow) async {
        for _ in 0..<8 {
            try? await Task.sleep(for: .milliseconds(10))
            window.layoutIfNeeded()
            window.displayIfNeeded()
        }
    }
}
