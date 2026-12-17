import XCTest
import SwiftUI
import AppKit
@testable import Graph

/// Drives the real Reflog screen in an offscreen window.
@MainActor
final class ReflogViewTests: XCTestCase {
    private func host<V: View>(_ view: V, size: CGSize = CGSize(width: 1200, height: 700)) -> (NSWindow, NSHostingView<V>) {
        let hv = NSHostingView(rootView: view)
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.animationBehavior = .none
        w.contentView = hv
        w.orderBack(nil)
        return (w, hv)
    }

    private func settle(_ hv: NSView, until done: () -> Bool = { false }, seconds: TimeInterval = 0.6) async throws {
        let end = Date().addingTimeInterval(seconds)
        repeat {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.004))
            try await Task.sleep(nanoseconds: 5_000_000)
            hv.layoutSubtreeIfNeeded()
            hv.displayIfNeeded()
        } while !done() && Date() < end
    }

    private func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        var out: [T] = []
        if let v = view as? T { out.append(v) }
        for sub in view.subviews { out += descendants(type, in: sub) }
        return out
    }

    private func entryTable(_ hv: NSView) -> ReflogNSTableView? { descendants(ReflogNSTableView.self, in: hv).first }
    private func fileTable(_ hv: NSView) -> ReflogFilesTableView? { descendants(ReflogFilesTableView.self, in: hv).first }

    private func shownEntry(_ table: NSTableView, row: Int) -> ReflogEntry? {
        (table.view(atColumn: 0, row: row, makeIfNecessary: true) as? ReflogCellView)?.entry
    }

    private func open(_ r: TempRepo) async throws -> (RepositoryStore, NSWindow, NSHostingView<ReflogView>) {
        let store = RepositoryStore(repo: r.repo)
        await store.reload()
        let (w, hv) = host(ReflogView(store: store))
        try await settle(hv, until: { (self.entryTable(hv)?.numberOfRows ?? 0) > 0 }, seconds: 15)
        try await settle(hv)
        return (store, w, hv)
    }

    func testBothListsOnlyCreateViewsForVisibleRows() async throws {
        let r = try await ReflogFixture.make(entries: 400, bigCommitFiles: 600, commits: 5)
        let (_, w, hv) = try await open(r)
        defer { w.close() }
        try await settle(hv, until: { self.fileTable(hv)?.numberOfRows == 600 }, seconds: 15)
        let entries = try XCTUnwrap(entryTable(hv))
        let files = try XCTUnwrap(fileTable(hv))
        XCTAssertEqual(entries.numberOfRows, 400)
        XCTAssertEqual(files.numberOfRows, 600)
        XCTAssertEqual(entries.selectedRow, 0, "opens on the newest entry")
        entries.scrollRowToVisible(399)
        files.scrollRowToVisible(599)
        try await settle(hv)
        XCTAssertLessThan(descendants(ReflogCellView.self, in: entries).count, 60)
        XCTAssertLessThan(descendants(ReflogFileCellView.self, in: files).count, 60)
    }

    func testSelectionStaysOnItsEntryWhenGitRecordsANewOne() async throws {
        let r = try await ReflogFixture.make(entries: 20, commits: 5)
        let (store, w, hv) = try await open(r)
        defer { w.close() }
        let table = try XCTUnwrap(entryTable(hv))
        table.selectRowIndexes(IndexSet(integer: 3), byExtendingSelection: false)
        try await settle(hv)
        let chosen = try XCTUnwrap(shownEntry(table, row: 3))

        try r.write("seed.txt", "newer\n")
        try await r.commitAll("newer")
        await store.reload()
        try await settle(hv, until: { table.numberOfRows == 21 && table.selectedRow == 4 }, seconds: 10)
        XCTAssertEqual(table.numberOfRows, 21)
        XCTAssertEqual(table.selectedRow, 4)
        let moved = try XCTUnwrap(shownEntry(table, row: 4))
        XCTAssertEqual(moved.id, chosen.id)
        XCTAssertEqual(moved.selector, "HEAD@{4}")
        XCTAssertTrue(entryTable(hv) === table, "a refresh keeps the list")

        let down = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: w.windowNumber, context: nil, characters: "\u{F701}",
                                                  charactersIgnoringModifiers: "\u{F701}", isARepeat: false, keyCode: 125))
        table.keyDown(with: down)
        try await settle(hv)
        XCTAssertEqual(table.selectedRow, 5, "arrow keys walk the reflog")
    }

    func testDanglingTagFollowsTheRefs() async throws {
        let r = try await TempRepo()
        try r.write("a.txt", "two\n")
        try await r.commitAll("two")
        let lost = try await r.g("rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        try await r.g("reset", "-q", "--hard", "HEAD~1")
        let (store, w, hv) = try await open(r)
        defer { w.close() }
        let table = try XCTUnwrap(entryTable(hv))
        func dangling() -> Bool? {
            (table.view(atColumn: 0, row: 1, makeIfNecessary: true) as? ReflogCellView)?.isDangling
        }
        try await settle(hv, until: { dangling() == true }, seconds: 10)
        XCTAssertEqual(dangling(), true)

        // No reflog entry and no HEAD movement: only the refs say it is reachable again.
        try await r.g("branch", "rescue", lost)
        await store.reload()
        try await settle(hv, until: { dangling() == false }, seconds: 10)
        XCTAssertEqual(dangling(), false)
    }

    func testScrollingToTheEndLoadsOlderEntries() async throws {
        let total = ReflogView.pageSize + 120
        let r = try await ReflogFixture.make(entries: total, commits: 5)
        let (_, w, hv) = try await open(r)
        defer { w.close() }
        let table = try XCTUnwrap(entryTable(hv))
        XCTAssertEqual(table.numberOfRows, ReflogView.pageSize)
        table.scrollRowToVisible(ReflogView.pageSize - 1)
        try await settle(hv, until: { table.numberOfRows == total }, seconds: 10)
        XCTAssertEqual(table.numberOfRows, total)
        XCTAssertEqual(table.selectedRow, 0, "loading more keeps the selection")
        XCTAssertGreaterThan(try XCTUnwrap(table.enclosingScrollView).contentView.bounds.minY, 10_000, "and the place")
    }

    func testFlowLayoutBalancesRowsAndCentersItemsVertically() {
        let layout = FlowLayout(spacing: 6, balanced: true)
        let four = [
            CGSize(width: 132, height: 20),
            CGSize(width: 102, height: 20),
            CGSize(width: 98, height: 20),
            CGSize(width: 129, height: 20),
        ]

        // Default inspector width (356pt): 4 items wrap 2 + 2 instead of 3 + 1.
        let wrapped = layout.arrange(sizes: four, width: 356)
        XCTAssertEqual(wrapped.origins[0].y, 0)
        XCTAssertEqual(wrapped.origins[1].y, 0)
        XCTAssertEqual(wrapped.origins[2].y, 26)
        XCTAssertEqual(wrapped.origins[3].y, 26)
        XCTAssertEqual(wrapped.origins[2].x, 0)
        XCTAssertEqual(wrapped.size.width, 240, accuracy: 0.5)
        XCTAssertEqual(wrapped.size.height, 46, accuracy: 0.5)

        // Wide inspector: all 4 stay on a single row.
        let singleRow = layout.arrange(sizes: four, width: 500)
        XCTAssertTrue(singleRow.origins.allSatisfy { $0.y == 0 })

        // 3 items wrapping onto 2 rows stay 2 + 1 (never an inverted 1 + 2 pyramid).
        let three = [four[0], four[2], four[3]]
        let orphanWrap = layout.arrange(sizes: three, width: 356)
        XCTAssertEqual(orphanWrap.origins[0].y, 0)
        XCTAssertEqual(orphanWrap.origins[1].y, 0)
        XCTAssertEqual(orphanWrap.origins[2].y, 26)

        // Mixed heights within a row are centered vertically.
        let mixed = FlowLayout(spacing: 6).arrange(sizes: [
            CGSize(width: 80, height: 20),
            CGSize(width: 80, height: 28),
        ], width: 300)
        XCTAssertEqual(mixed.origins[0].y, 4, accuracy: 0.5)
        XCTAssertEqual(mixed.origins[1].y, 0, accuracy: 0.5)
    }

    func testGlassMenuLabelRespectsControlSize() {
        let regular = NSHostingView(rootView: GlassMenuLabel {
            Text("Reset Here…").appFont(.control)
        })
        let small = NSHostingView(rootView: GlassMenuLabel {
            Text("Reset Here…").appFont(.caption)
        }.controlSize(.small))

        XCTAssertEqual(regular.fittingSize.height, 24, accuracy: 0.5)
        XCTAssertEqual(small.fittingSize.height, 20, accuracy: 0.5)
    }

    /// With GRAPH_UI_SNAPSHOT=<dir>: renders the screen, light and dark, for a visual check.
    func testRenderSnapshots() async throws {
        guard let dir = ProcessInfo.processInfo.environment["GRAPH_UI_SNAPSHOT"] else { throw XCTSkip("GRAPH_UI_SNAPSHOT not set") }
        let r = try await TempRepo(initialFiles: ["README.md": "hello\n"])
        try r.write("Sources/App/View.swift", "let a = 1\n")
        try r.write("README.md", "hello again\n")
        try await r.commitAll("feat: add the first view and update the readme with a deliberately long subject line")
        try await r.g("checkout", "-q", "-b", "side")
        try await r.g("checkout", "-q", "main")
        try r.write("lost.txt", "x\n")
        try await r.commitAll("work that gets reset away")
        try await r.g("reset", "-q", "--hard", "HEAD~1")
        let store = RepositoryStore(repo: r.repo)
        await store.reload()
        for (name, appearance, width) in [("dark", NSAppearance.Name.darkAqua, 1100.0), ("light", .aqua, 1100.0), ("narrow", .darkAqua, 760.0)] {
            let view = ReflogView(store: store).background(Color(nsColor: .windowBackgroundColor))
            let (w, hv) = host(view, size: CGSize(width: width, height: 520))
            w.appearance = NSAppearance(named: appearance)
            try await settle(hv, seconds: 3)
            let table = try XCTUnwrap(descendants(ReflogNSTableView.self, in: hv).first)
            table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
            try await settle(hv, seconds: 1.5)
            if let rep = hv.bitmapImageRepForCachingDisplay(in: hv.bounds) {
                hv.cacheDisplay(in: hv.bounds, to: rep)
                try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/reflog-\(name).png"))
            }
            w.close()
        }
    }
}
