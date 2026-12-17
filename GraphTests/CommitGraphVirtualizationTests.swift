import XCTest
import SwiftUI
import AppKit
@testable import Graph

@MainActor
final class CommitGraphVirtualizationTests: XCTestCase {
    private func makeCommit(
        _ id: String,
        parents: [String] = [],
        author: String = "Trong Duong",
        email: String = "trong@example.com",
        subject: String = "commit",
        refs: [GitRef] = []
    ) -> Commit {
        Commit(
            id: id,
            parents: parents,
            authorName: author,
            authorEmail: email,
            date: Date(timeIntervalSince1970: 1_700_000_000),
            subject: subject,
            body: "",
            refs: refs
        )
    }

    private func makeLinearHistory(count: Int) -> HistoryModel {
        var commits: [Commit] = []
        commits.reserveCapacity(count)
        for i in 0..<count {
            let sha = String(format: "%040x", count - i)
            let parent = i + 1 < count ? [String(format: "%040x", count - i - 1)] : []
            let author = i % 3 == 0 ? "Trong Duong" : (i % 3 == 1 ? "Matt Van Horn" : "github-actions[bot]")
            commits.append(makeCommit(
                sha,
                parents: parent,
                author: author,
                email: "dev\(i % 3)@example.com",
                subject: i % 10 == 0 ? "feat: implement module \(i)" : "fix: polish item \(i)"
            ))
        }
        return HistoryModel.build(commits: commits, head: commits.first?.id, paletteSize: Palette.lanes.count)
    }

    func testProjectionReusesHistoryAndCachesNoOpUpdates() {
        let history = makeLinearHistory(count: 100)
        var projection = CommitGraphProjection()

        projection.update(history: history, historyVersion: 1, rawSearchText: "")
        XCTAssertFalse(projection.isSearching)
        XCTAssertEqual(projection.commits.count, 100)
        XCTAssertEqual(projection.indexByID[history.rows[42].id], 42)
        let v1 = projection.commitsVersion

        // Same version and normalized query: must be a no-op (version does not bump).
        projection.update(history: history, historyVersion: 1, rawSearchText: "   ")
        XCTAssertEqual(projection.commitsVersion, v1)
    }

    func testProjectionSearchIncrementalNarrowingAndWidening() {
        let history = makeLinearHistory(count: 200)
        var projection = CommitGraphProjection()
        projection.update(history: history, historyVersion: 1, rawSearchText: "")

        // Search by subject prefix
        projection.update(history: history, historyVersion: 1, rawSearchText: "  FEAT: ")
        XCTAssertTrue(projection.isSearching)
        XCTAssertEqual(projection.commits.count, 20)
        XCTAssertEqual(projection.indexByID.count, 20)
        for (idx, row) in projection.commits.enumerated() {
            XCTAssertEqual(projection.indexByID[row.id], idx)
            XCTAssertTrue(row.commit.subject.lowercased().contains("feat:"))
        }

        // Incremental narrowing (same history, new query starts with previous)
        projection.update(history: history, historyVersion: 1, rawSearchText: "feat: implement module 10")
        XCTAssertEqual(projection.commits.map(\.commit.subject), [
            "feat: implement module 10",
            "feat: implement module 100",
        ])

        // Widening back
        projection.update(history: history, historyVersion: 1, rawSearchText: "matt van horn")
        XCTAssertEqual(projection.commits.count, 67)

        // Clearing search restores full history
        projection.update(history: history, historyVersion: 1, rawSearchText: "")
        XCTAssertFalse(projection.isSearching)
        XCTAssertEqual(projection.commits.count, 200)
    }

    func testSnapshotRowMappingWithAndWithoutUncommittedRow() {
        let history = makeLinearHistory(count: 5)
        let cols = ColumnLayout(showGraph: true, graphWidth: 56, showDate: true, showAuthor: true)

        let clean = CommitGraphTableSnapshot(
            commits: history.rows,
            commitsVersion: 1,
            indexByID: history.indexByID,
            uncommitted: nil,
            columns: cols,
            selectedCommitID: nil,
            headSHA: history.head,
            scrollRequest: nil,
            focusListToken: 0
        )
        XCTAssertEqual(clean.totalRowCount, 5)
        XCTAssertEqual(clean.tableRow(forCommitID: history.rows[0].id), 0)
        XCTAssertEqual(clean.tableRow(forCommitID: history.rows[4].id), 4)
        XCTAssertEqual(clean.commit(atTableRow: 0)?.id, history.rows[0].id)
        XCTAssertNil(clean.commit(atTableRow: -1))
        XCTAssertNil(clean.commit(atTableRow: 5))

        let dirty = CommitGraphTableSnapshot(
            commits: history.rows,
            commitsVersion: 1,
            indexByID: history.indexByID,
            uncommitted: UncommittedRowInfo(count: 3, headLane: 0, colorIndex: 0, connectsToHead: true),
            columns: cols,
            selectedCommitID: nil,
            headSHA: history.head,
            scrollRequest: nil,
            focusListToken: 0
        )
        XCTAssertEqual(dirty.totalRowCount, 6)
        XCTAssertEqual(dirty.tableRow(forCommitID: history.rows[0].id), 1)
        XCTAssertEqual(dirty.tableRow(forCommitID: history.rows[4].id), 5)
        XCTAssertNil(dirty.commit(atTableRow: 0))
        XCTAssertEqual(dirty.commit(atTableRow: 1)?.id, history.rows[0].id)
        XCTAssertEqual(dirty.commit(atTableRow: 5)?.id, history.rows[4].id)
        XCTAssertNil(dirty.commit(atTableRow: 6))
    }

    func testHistoryModelPrecomputesAvatarMetadata() {
        let commits = [
            makeCommit("a", author: "Trong Duong"),
            makeCommit("b", author: "Single"),
            makeCommit("c", author: ""),
        ]
        let model = HistoryModel.build(commits: commits, head: "a", paletteSize: Palette.lanes.count)
        XCTAssertEqual(model.rows[0].authorInitials, AvatarView.initials(for: "Trong Duong"))
        XCTAssertEqual(model.rows[0].authorColorIndex, AvatarView.colorIndex(for: "Trong Duong"))
        XCTAssertEqual(model.rows[1].authorInitials, "S")
        XCTAssertEqual(model.rows[2].authorInitials, "?")
    }

    func testLargeHistoryRecyclesBoundedCellPoolAcrossScroll() {
        let history = makeLinearHistory(count: 5000)
        let cols = ColumnLayout(showGraph: true, graphWidth: 70, showDate: true, showAuthor: true)
        var selectedID: String? = history.rows[0].id
        var clickedUncommitted = false
        var checkedOut: [String] = []

        let snapshot = CommitGraphTableSnapshot(
            commits: history.rows,
            commitsVersion: 1,
            indexByID: history.indexByID,
            uncommitted: UncommittedRowInfo(count: 2, headLane: 0, colorIndex: 0, connectsToHead: true),
            columns: cols,
            selectedCommitID: selectedID,
            headSHA: history.head,
            scrollRequest: nil,
            focusListToken: 0
        )
        let actions = CommitGraphTableActions(
            onSelectUncommitted: { clickedUncommitted = true },
            onClickCommit: { selectedID = $0 },
            onMoveSelection: { selectedID = $0 },
            onToggleInspectorOrSelectFirst: {},
            onEscape: { false },
            onCheckoutDetached: { _ in },
            onCheckoutBadge: { badge, _ in checkedOut.append(badge.label) },
            onCreateBranch: { _ in },
            onCreateTag: { _ in },
            onCherryPick: { _ in },
            onRevert: { _ in },
            onReset: { _, _ in },
            onHardReset: { _ in },
            onUndoLastCommit: {},
            onCopy: { _ in }
        )

        let view = CommitGraphTableView(snapshot: snapshot, actions: actions)
        let hv = NSHostingView(rootView: view)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = hv
        window.orderBack(nil)
        defer { window.close() }

        func settle() {
            for _ in 0..<3 {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.004))
                hv.layoutSubtreeIfNeeded()
                hv.displayIfNeeded()
            }
        }
        settle()

        guard let scrollView = findView(ofType: NSScrollView.self, in: hv),
              let tableView = scrollView.documentView as? GraphTableView else {
            return XCTFail("Expected virtualized GraphTableView inside NSScrollView")
        }

        XCTAssertEqual(tableView.numberOfRows, 5001)

        func liveCellCount() -> Int {
            countViews(ofType: CommitGraphCellView.self, in: tableView)
        }

        let initialCells = liveCellCount()
        XCTAssertGreaterThan(initialCells, 10)
        XCTAssertLessThan(initialCells, 80, "Only viewport + small overdraw cells should exist for 5,000 rows")

        // Scroll through the entire 5,000-row table and verify cells are recycled, never accumulating.
        let maxY = max(0, tableView.frame.height - scrollView.contentView.bounds.height)
        for fraction in [0.1, 0.25, 0.5, 0.75, 1.0, 0.0] as [CGFloat] {
            scrollView.contentView.scroll(to: NSPoint(x: 0, y: maxY * fraction))
            scrollView.reflectScrolledClipView(scrollView.contentView)
            hv.layoutSubtreeIfNeeded()
            hv.displayIfNeeded()
            XCTAssertLessThan(liveCellCount(), 80, "Cell pool must stay bounded at scroll fraction \(fraction)")
        }

        // Verify uncommitted row click, commit row click, arrow navigation, and context menu.
        let rowWidth = tableView.bounds.width
        let subjectPoint = CGPoint(x: rowWidth * 0.5, y: 13)
        tableView.onRowClick?(0, subjectPoint, rowWidth, 1)
        XCTAssertTrue(clickedUncommitted)

        tableView.onRowClick?(3, subjectPoint, rowWidth, 1)
        XCTAssertEqual(selectedID, history.rows[2].id)

        // Row 1 is HEAD and carries a badge at the start of the description column: clicking it neither selects
        // the commit (which would open the inspector) nor checks out until the second click.
        let badgePoint = CGPoint(x: cols.graphWidth + 4 + 8, y: 13)
        tableView.onRowClick?(1, badgePoint, rowWidth, 1)
        XCTAssertEqual(selectedID, history.rows[2].id)
        XCTAssertTrue(checkedOut.isEmpty)
        tableView.onRowClick?(1, badgePoint, rowWidth, 2)
        XCTAssertEqual(selectedID, history.rows[2].id)
        XCTAssertEqual(checkedOut, ["HEAD"])

        // Context menu exists for commit rows and is nil for the uncommitted row.
        XCTAssertNil(tableView.onBuildContextMenu?(0, subjectPoint, rowWidth))
        let headMenu = tableView.onBuildContextMenu?(1, subjectPoint, rowWidth)
        XCTAssertNotNil(headMenu)
        XCTAssertTrue(headMenu?.items.contains(where: { $0.title == "Undo Last Commit" }) == true)
        let nonHeadMenu = tableView.onBuildContextMenu?(2, subjectPoint, rowWidth)
        XCTAssertNotNil(nonHeadMenu)
        XCTAssertFalse(nonHeadMenu?.items.contains(where: { $0.title == "Undo Last Commit" }) == true)
    }

    func testBranchBadgeContextMenuTargetsTheClickedRef() throws {
        let sha = String(repeating: "a", count: 40)
        let head = String(repeating: "b", count: 40)
        let current = GitRef(fullName: "refs/heads/main", name: "main", kind: .localBranch, target: head, isCurrent: true)
        let local = GitRef(fullName: "refs/heads/feature/ui", name: "feature/ui", kind: .localBranch, target: sha)
        let remote = GitRef(fullName: "refs/remotes/origin/feature/ui", name: "origin/feature/ui", kind: .remoteBranch, target: sha)
        let standalone = GitRef(fullName: "refs/remotes/fork/review", name: "fork/review", kind: .remoteBranch, target: sha)
        let commits = [makeCommit(head, parents: [sha], refs: [current]), makeCommit(sha, refs: [local, remote, standalone])]
        let history = HistoryModel.build(commits: commits, head: head, paletteSize: Palette.lanes.count)
        let columns = ColumnLayout(showGraph: true, graphWidth: 70, showDate: true, showAuthor: true)
        let snapshot = CommitGraphTableSnapshot(
            commits: history.rows, commitsVersion: 1, indexByID: history.indexByID, uncommitted: nil,
            columns: columns, selectedCommitID: sha, showsBottomPanel: true, headSHA: head,
            scrollRequest: nil, focusListToken: 0
        )
        var copied: [String] = []
        var checkouts: [GitRef] = []
        let actions = CommitGraphTableActions(
            onSelectUncommitted: {}, onClickCommit: { _ in XCTFail("Right-click selected a commit") }, onMoveSelection: { _ in },
            onToggleInspectorOrSelectFirst: {}, onEscape: { false }, onCheckoutDetached: { _ in }, onCheckoutBadge: { _, _ in },
            onBranchBadgeAction: { action, ref in if case .checkout = action { checkouts.append(ref) } },
            onCreateBranch: { _ in }, onCreateTag: { _ in }, onCherryPick: { _ in }, onRevert: { _ in },
            onReset: { _, _ in }, onHardReset: { _ in }, onUndoLastCommit: {}, onCopy: { copied.append($0) }
        )
        let host = NSHostingView(rootView: CommitGraphTableView(snapshot: snapshot, actions: actions))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.004))
        host.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(findView(ofType: GraphTableView.self, in: host))

        func menu(row: Int, x: CGFloat, y: CGFloat) throws -> NSMenu? {
            let rect = table.rect(ofRow: row)
            let point = table.convert(NSPoint(x: rect.minX + x, y: rect.minY + y), to: nil)
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                                                         timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                         eventNumber: 0, clickCount: 1, pressure: 1))
            return table.menu(for: event)
        }

        let localBadge = try XCTUnwrap(history.rows[1].badges.first { $0.id == local.id })
        let standaloneBadge = try XCTUnwrap(history.rows[1].badges.first { $0.id == standalone.id })
        let targets: [(CommitGraphRowRenderer.BadgeHit, GitRef)] = [
            (.badge(localBadge), local), (.remote("origin", of: localBadge), remote), (.badge(standaloneBadge), standalone),
        ]
        for (hit, ref) in targets {
            let x = try XCTUnwrap((0..<Int(table.bounds.width)).first { x in
                let point = CGPoint(x: CGFloat(x), y: 15)
                return CommitGraphRowRenderer.badgeHit(at: point, row: history.rows[1], columns: columns,
                                                        rowWidth: table.bounds.width) == hit
            })
            let branchMenu = try XCTUnwrap(try menu(row: 1, x: CGFloat(x), y: 15))
            for title in ["Copy Branch Name", "Copy Commit SHA", "Check Out Branch"] {
                let item = try XCTUnwrap(branchMenu.item(withTitle: title))
                XCTAssertTrue(NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item))
            }
            XCTAssertEqual(branchMenu.item(withTitle: "Rename Branch…") != nil, ref.kind == .localBranch)
        }
        XCTAssertEqual(copied, [local.name, sha, remote.name, sha, standalone.name, sha])
        XCTAssertEqual(checkouts, [local, remote, standalone])

        let localBadgeX = columns.graphWidth + 8
        let currentMenu = try XCTUnwrap(try menu(row: 0, x: localBadgeX, y: 13))
        XCTAssertNotNil(currentMenu.item(withTitle: "Copy Branch Name"))
        XCTAssertNil(currentMenu.item(withTitle: "Check Out Branch"))
        XCTAssertNil(currentMenu.item(withTitle: "Delete Branch…"))
        let rowMenu = try XCTUnwrap(try menu(row: 1, x: localBadgeX, y: 0))
        XCTAssertNotNil(rowMenu.item(withTitle: "Copy SHA"))
        XCTAssertNil(rowMenu.item(withTitle: "Copy Branch Name"))
        XCTAssertNil(try menu(row: 1, x: localBadgeX, y: GraphMetrics.rowHeight + 10))
    }

    func testBottomPanelUsesSelectedCommitWithoutChangingRowMapping() {
        let history = makeLinearHistory(count: 4)
        let cols = ColumnLayout(showGraph: true, graphWidth: 56, showDate: true, showAuthor: true)

        // Select the second commit without an uncommitted row.
        let expanded = CommitGraphTableSnapshot(
            commits: history.rows,
            commitsVersion: 1,
            indexByID: history.indexByID,
            uncommitted: nil,
            columns: cols,
            selectedCommitID: history.rows[1].id,
            showsBottomPanel: true,
            headSHA: history.head,
            scrollRequest: nil,
            focusListToken: 0
        )
        XCTAssertEqual(expanded.totalRowCount, 4)
        XCTAssertEqual(expanded.bottomCommit?.id, history.rows[1].id)
        XCTAssertEqual(expanded.tableRow(forCommitID: history.rows[0].id), 0)
        XCTAssertEqual(expanded.tableRow(forCommitID: history.rows[1].id), 1)
        XCTAssertEqual(expanded.tableRow(forCommitID: history.rows[2].id), 2)
        XCTAssertEqual(expanded.tableRow(forCommitID: history.rows[3].id), 3)
        XCTAssertEqual(expanded.commit(atTableRow: 0)?.id, history.rows[0].id)
        XCTAssertEqual(expanded.commit(atTableRow: 1)?.id, history.rows[1].id)
        XCTAssertEqual(expanded.commit(atTableRow: 2)?.id, history.rows[2].id)
        XCTAssertEqual(expanded.commit(atTableRow: 3)?.id, history.rows[3].id)

        // Select the first commit with an uncommitted row.
        let withUncommitted = CommitGraphTableSnapshot(
            commits: history.rows,
            commitsVersion: 1,
            indexByID: history.indexByID,
            uncommitted: UncommittedRowInfo(count: 1, headLane: 0, colorIndex: 0, connectsToHead: true),
            columns: cols,
            selectedCommitID: history.rows[0].id,
            showsBottomPanel: true,
            headSHA: history.head,
            scrollRequest: nil,
            focusListToken: 0
        )
        XCTAssertEqual(withUncommitted.totalRowCount, 5)
        XCTAssertEqual(withUncommitted.bottomCommit?.id, history.rows[0].id)
        XCTAssertNil(withUncommitted.commit(atTableRow: 0))
        XCTAssertEqual(withUncommitted.commit(atTableRow: 1)?.id, history.rows[0].id)
        XCTAssertEqual(withUncommitted.commit(atTableRow: 2)?.id, history.rows[1].id)

        // A selection filtered out by search hides the panel.
        let filteredOut = CommitGraphTableSnapshot(
            commits: history.rows,
            commitsVersion: 1,
            indexByID: history.indexByID,
            uncommitted: nil,
            columns: cols,
            selectedCommitID: "missing",
            showsBottomPanel: true,
            headSHA: history.head,
            scrollRequest: nil,
            focusListToken: 0
        )
        XCTAssertNil(filteredOut.bottomCommit)
        XCTAssertEqual(filteredOut.totalRowCount, 4)
    }

    func testCommitFileTreeCompressesSingleChildFoldersAndSupportsListMode() {
        let files = [
            CommitFile(path: "LensForMac/Components/MenuPill.swift", oldPath: nil, status: .modified, additions: 16, deletions: 12),
            CommitFile(path: "README.md", oldPath: nil, status: .added, additions: 5, deletions: 0),
        ]

        let tree = CommitFileDisplayRow.build(from: files, mode: .tree)
        XCTAssertEqual(tree, [
            .folder(name: "LensForMac / Components", fullPath: "LensForMac/Components", depth: 0),
            .file(files[0], name: "MenuPill.swift", directory: "LensForMac/Components", depth: 1),
            .file(files[1], name: "README.md", directory: "", depth: 0),
        ])

        let list = CommitFileDisplayRow.build(from: files, mode: .list)
        XCTAssertEqual(list, [
            .file(files[0], name: "MenuPill.swift", directory: "LensForMac/Components", depth: 0),
            .file(files[1], name: "README.md", directory: "", depth: 0),
        ])
    }

    func testBottomPanelPreservesSavedInlinePreference() {
        XCTAssertEqual(CommitInspectorStyle(rawValue: "inline"), .bottomPanel)
        XCTAssertEqual(CommitInspectorStyle.bottomPanel.title, "Bottom Panel")
        XCTAssertNotNil(NSImage(systemSymbolName: CommitInspectorStyle.bottomPanel.symbol, accessibilityDescription: nil))
    }

    /// Holding an arrow key moves the highlight inside the table at once and tells the store only when the keys
    /// pause or are released. Each step through the store used to cost a full SwiftUI update.
    func testArrowSkimMovesHighlightAtOnceAndHandsOverOnce() {
        let history = makeLinearHistory(count: 200)
        let cols = ColumnLayout(showGraph: true, graphWidth: 70, showDate: true, showAuthor: true)
        var moves: [String] = []
        let actions = CommitGraphTableActions(
            onSelectUncommitted: {},
            onClickCommit: { _ in },
            onMoveSelection: { moves.append($0) },
            onToggleInspectorOrSelectFirst: {},
            onEscape: { false },
            onCheckoutDetached: { _ in },
            onCheckoutBadge: { _, _ in },
            onCreateBranch: { _ in },
            onCreateTag: { _ in },
            onCherryPick: { _ in },
            onRevert: { _ in },
            onReset: { _, _ in },
            onHardReset: { _ in },
            onUndoLastCommit: {},
            onCopy: { _ in }
        )
        func snapshot(selected: String?) -> CommitGraphTableSnapshot {
            CommitGraphTableSnapshot(
                commits: history.rows, commitsVersion: 1, indexByID: history.indexByID, uncommitted: nil, columns: cols,
                selectedCommitID: selected, headSHA: history.head, scrollRequest: nil, focusListToken: 0)
        }
        let hv = NSHostingView(rootView: CommitGraphTableView(snapshot: snapshot(selected: history.rows[0].id), actions: actions))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650), styleMask: [.titled, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = hv
        window.orderBack(nil)
        defer { window.close() }
        func settle(_ seconds: TimeInterval = 0.02) {
            // `run(mode:before:)` returns after handling a single source, so spin until the deadline.
            let end = Date().addingTimeInterval(seconds)
            repeat {
                RunLoop.main.run(mode: .default, before: min(end, Date().addingTimeInterval(0.005)))
            } while Date() < end
            hv.layoutSubtreeIfNeeded()
            hv.displayIfNeeded()
        }
        // The debounce timer of a background test host can be coalesced for a while: wait for it, don't assume a delay.
        func waitUntil(timeout: TimeInterval = 3, _ condition: () -> Bool) {
            let end = Date().addingTimeInterval(timeout)
            while !condition(), Date() < end { settle(0.02) }
        }
        settle()

        func table(in view: NSView) -> GraphTableView? {
            if let t = view as? GraphTableView { return t }
            for sub in view.subviews { if let t = table(in: sub) { return t } }
            return nil
        }
        guard let table = table(in: hv) else { return XCTFail("no table") }
        window.makeFirstResponder(table)

        func isSelected(_ index: Int) -> Bool? {
            (table.view(atColumn: 0, row: index, makeIfNecessary: false) as? CommitGraphCellView)?.isAccessibilitySelected()
        }
        func key(_ code: UInt16, down: Bool = true, isRepeat: Bool = true) {
            let e = NSEvent.keyEvent(
                with: down ? .keyDown : .keyUp, location: .zero, modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                characters: "", charactersIgnoringModifiers: "", isARepeat: down && isRepeat, keyCode: code)!
            if down { table.keyDown(with: e) } else { table.keyUp(with: e) }
        }

        XCTAssertEqual(isSelected(0), true)
        for _ in 0..<12 { key(125) }
        XCTAssertTrue(moves.isEmpty, "the store must not be told per key press")
        XCTAssertEqual(isSelected(12), true, "the highlight follows the keys immediately")
        XCTAssertEqual(isSelected(0), false)

        settle(0.3)
        XCTAssertTrue(moves.isEmpty, "a held key must not hand over on a pause shorter than the fallback")
        key(125, down: false)
        XCTAssertEqual(moves, [history.rows[12].id], "releasing the key hands the final commit over, once")

        // The store catches up: nothing moves, nothing is handed over again.
        hv.rootView = CommitGraphTableView(snapshot: snapshot(selected: history.rows[12].id), actions: actions)
        settle()
        XCTAssertEqual(isSelected(12), true)
        XCTAssertEqual(moves.count, 1)

        // A pause hands over without a key-up; a snapshot from before the hand-over must not pull the highlight back.
        for _ in 0..<3 { key(125, isRepeat: false) }
        waitUntil { moves.count == 2 }
        XCTAssertEqual(moves, [history.rows[12].id, history.rows[15].id])
        hv.rootView = CommitGraphTableView(snapshot: snapshot(selected: history.rows[12].id), actions: actions)
        settle()
        XCTAssertEqual(isSelected(15), true, "a stale snapshot is ignored")
        XCTAssertEqual(isSelected(12), false)
        hv.rootView = CommitGraphTableView(snapshot: snapshot(selected: history.rows[15].id), actions: actions)
        settle()
        XCTAssertEqual(isSelected(15), true)

        // Someone else moves the selection (sidebar, parent link): the table follows it.
        for _ in 0..<2 { key(126, isRepeat: false) }
        waitUntil { moves.count == 3 }
        hv.rootView = CommitGraphTableView(snapshot: snapshot(selected: history.rows[14].id), actions: actions)
        settle()
        XCTAssertEqual(moves.last, history.rows[13].id)
        hv.rootView = CommitGraphTableView(snapshot: snapshot(selected: history.rows[3].id), actions: actions)
        settle()
        XCTAssertEqual(isSelected(3), true, "an outside change wins over the skimmed selection")
        XCTAssertEqual(isSelected(13), false)
    }

    private func fileMenu(_ table: InlineCommitFilesTableView, row: Int) throws -> NSMenu? {
        let window = try XCTUnwrap(table.window)
        let rect = table.rect(ofRow: row)
        let point = table.convert(NSPoint(x: rect.midX, y: rect.midY), to: nil)
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: point, modifierFlags: [],
                                                     timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                     eventNumber: 0, clickCount: 1, pressure: 1))
        return table.menu(for: event)
    }

    func testBottomPanelFileMenuTargetsClickedFileWithoutOpeningAWindow() throws {
        let panel = BottomCommitDetailView(frame: NSRect(x: 0, y: 0, width: 900, height: 300))
        let window = NSWindow(contentRect: panel.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = panel
        defer { window.close() }
        let store = RepositoryStore(repo: GitRepository(url: FileManager.default.temporaryDirectory))
        let row = makeLinearHistory(count: 1).rows[0]
        let files = [
            CommitFile(path: "a.txt", oldPath: nil, status: .deleted, additions: 0, deletions: 1),
            CommitFile(path: "b.txt", oldPath: nil, status: .modified, additions: 1, deletions: 1)
        ]
        panel.configure(row: row, columns: ColumnLayout(showGraph: true, graphWidth: 70, showDate: true, showAuthor: true),
                        filesState: .loaded(files), filesViewMode: .list,
                        callbacks: CommitPanelCallbacks(onClose: {}, onCopySHA: { _ in }, onSelectParent: { _ in },
                                                       browser: CommitBrowser(store: store), onToggleFilesViewMode: {}))
        window.orderBack(nil)
        panel.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(findView(ofType: InlineCommitFilesTableView.self, in: panel))
        let deleted = try XCTUnwrap(fileMenu(table, row: 0))
        XCTAssertNil(deleted.item(withTitle: "View File at Commit"))
        table.onClickRow?(0)
        let menu = try XCTUnwrap(fileMenu(table, row: 1))
        XCTAssertEqual(store.commitPreview?.source.path, "a.txt")
        XCTAssertEqual(menu.items.filter { !$0.isSeparatorItem }.map(\.title),
                       ["Open Diff", "View File at Commit", "Show Blame", "Copy File Path"])
        XCTAssertTrue(menu.items[3].isSeparatorItem)
        menu.performActionForItem(at: 0)
        XCTAssertEqual(store.commitPreview?.source, .commit(sha: row.id, path: "b.txt"))
        menu.performActionForItem(at: 1)
        XCTAssertEqual(store.commitPreview, .file(repoPath: store.repo.url.path, sha: row.id, path: "b.txt"))
        menu.performActionForItem(at: 2)
        XCTAssertEqual(store.commitPreview?.showBlame, true)
        XCTAssertEqual(store.commitPreview?.showsFile, false)
        XCTAssertNil(store.diffRequest)
    }

    func testBottomPanelSwitchesBetweenChangesAndSnapshot() async throws {
        var files = ["src/nested/file.txt": "before", "README.md": "unchanged"]
        for i in 0..<100 { files["src/nested/other-\(i).txt"] = "unchanged" }
        let temp = try await TempRepo(initialFiles: files)
        let treeCount = files.count + 1 // One compressed folder.
        try temp.write("src/nested/file.txt", "after")
        try await temp.commitAll("edit nested file")
        let head = try await temp.repo.commit("HEAD")
        let commit = try XCTUnwrap(head)
        let history = HistoryModel.build(commits: [commit], head: commit.id, paletteSize: Palette.lanes.count)
        let panel = BottomCommitDetailView(frame: NSRect(x: 0, y: 0, width: 900, height: 300))
        let window = NSWindow(contentRect: panel.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = panel
        window.orderBack(nil)
        defer { window.close() }
        let callbacks = CommitPanelCallbacks(
            onClose: {}, onCopySHA: { _ in }, onSelectParent: { _ in },
            browser: CommitBrowser(store: RepositoryStore(repo: temp.repo)),
            onToggleFilesViewMode: {}
        )
        panel.configure(row: history.rows[0],
                        columns: ColumnLayout(showGraph: true, graphWidth: 70, showDate: true, showAuthor: true),
                        filesState: .loaded(try await temp.repo.commitFiles(commit.id)),
                        filesViewMode: .tree, callbacks: callbacks)
        panel.layoutSubtreeIfNeeded()
        XCTAssertNil(findView(ofType: NSSegmentedControl.self, in: panel))
        let table = try XCTUnwrap(findView(ofType: InlineCommitFilesTableView.self, in: panel))
        let button = panel.snapshotButton
        XCTAssertEqual(panel.filesHeaderTitle.stringValue, "Changed Files (1)")
        XCTAssertEqual(button.toolTip, "Show File Tree")
        XCTAssertNotNil(button.image)
        XCTAssertFalse(table.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(table.numberOfRows, 2)
        XCTAssertTrue(button.sendAction(button.action, to: button.target))
        XCTAssertEqual(panel.filesHeaderTitle.stringValue, "File Tree")
        XCTAssertEqual(button.toolTip, "Show Changed Files")
        XCTAssertNotNil(button.image)
        for _ in 0..<200 where table.numberOfRows != treeCount {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertFalse(table.isHiddenOrHasHiddenAncestor)
        XCTAssertEqual(table.numberOfRows, treeCount, "The same table should include the unchanged README")
        XCTAssertNil(try fileMenu(table, row: 0))
        let menu = try XCTUnwrap(fileMenu(table, row: 1))
        menu.performActionForItem(at: 1)
        let store = try XCTUnwrap(callbacks.browser?.store)
        XCTAssertEqual(store.commitPreview, .file(repoPath: temp.repo.url.path, sha: commit.id, path: "src/nested/file.txt"))
        XCTAssertNil(store.diffRequest)
        table.onClickRow?(0)
        XCTAssertEqual(table.numberOfRows, 2, "Collapsing the folder leaves the README visible")
        table.onClickRow?(0)
        XCTAssertEqual(table.numberOfRows, treeCount)
        panel.layoutSubtreeIfNeeded()
        table.scrollRowToVisible(treeCount - 1)
        panel.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(table.visibleRect.minY, 500)
        XCTAssertTrue(button.sendAction(button.action, to: button.target))
        XCTAssertEqual(panel.filesHeaderTitle.stringValue, "Changed Files (1)")
        XCTAssertNil(store.commitPreview)
        XCTAssertEqual(table.numberOfRows, 2, "Changes should retain the compressed folder and its file")
        panel.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        for row in 0..<2 {
            XCTAssertTrue(table.visibleRect.contains(table.rect(ofRow: row)))
            XCTAssertNotNil(table.view(atColumn: 0, row: row, makeIfNecessary: false))
        }
    }

    func testFileRowAcceptsFirstClickAcrossItsWidth() throws {
        let panel = BottomCommitDetailView(frame: NSRect(x: 0, y: 0, width: 900, height: 300))
        let window = NSWindow(contentRect: panel.frame, styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = panel
        defer { window.close() }
        let store = RepositoryStore(repo: GitRepository(url: FileManager.default.temporaryDirectory))
        let file = CommitFile(path: "file.txt", oldPath: nil, status: .modified, additions: 2, deletions: 1)
        panel.configure(row: makeLinearHistory(count: 1).rows[0],
                        columns: ColumnLayout(showGraph: true, graphWidth: 70, showDate: true, showAuthor: true),
                        filesState: .loaded([file]), filesViewMode: .tree,
                        callbacks: CommitPanelCallbacks(onClose: {}, onCopySHA: { _ in }, onSelectParent: { _ in },
                                                       browser: CommitBrowser(store: store), onToggleFilesViewMode: {}))
        window.orderBack(nil)
        panel.layoutSubtreeIfNeeded()
        let table = try XCTUnwrap(findView(ofType: InlineCommitFilesTableView.self, in: panel))
        let rect = table.rect(ofRow: 0)

        for x in [rect.minX + 16, rect.midX, rect.maxX - 30] {
            let point = table.convert(NSPoint(x: x, y: rect.midY), to: nil)
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [],
                                                        timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                        eventNumber: 1, clickCount: 1, pressure: 1))
            let hit = try XCTUnwrap(panel.hitTest(point))
            XCTAssertTrue(hit === table)
            XCTAssertTrue(hit.acceptsFirstMouse(for: event))
            hit.mouseDown(with: event)
            XCTAssertNil(store.diffRequest)
            let up = try XCTUnwrap(NSEvent.mouseEvent(with: .leftMouseUp, location: point, modifierFlags: [],
                                                     timestamp: 0.1, windowNumber: window.windowNumber, context: nil,
                                                     eventNumber: 2, clickCount: 1, pressure: 0))
            hit.mouseUp(with: up)
            XCTAssertNil(store.diffRequest)
            let request = try XCTUnwrap(store.commitPreview)
            XCTAssertEqual(request.source.path, file.path)
            XCTAssertTrue(request.showCommitFiles)
            store.commitPreview = nil
        }
    }

    func testBottomPanelStaysPinnedWhileHistoryScrolls() throws {
        let history = makeLinearHistory(count: 2000)
        let cols = ColumnLayout(showGraph: true, graphWidth: 70, showDate: true, showAuthor: true)
        let sampleFiles = [
            CommitFile(path: "Graph/Features/History/CommitGraphView.swift", oldPath: nil, status: .modified, additions: 42, deletions: 7),
        ]

        let actions = CommitGraphTableActions(
            onSelectUncommitted: {},
            onClickCommit: { _ in },
            onMoveSelection: { _ in },
            onToggleInspectorOrSelectFirst: {},
            onEscape: { false },
            onCheckoutDetached: { _ in },
            onCheckoutBadge: { _, _ in },
            onCreateBranch: { _ in },
            onCreateTag: { _ in },
            onCherryPick: { _ in },
            onRevert: { _ in },
            onReset: { _, _ in },
            onHardReset: { _ in },
            onUndoLastCommit: {},
            onCopy: { _ in },
            cachedCommitFiles: { _ in sampleFiles },
            loadCommitFiles: { _ in sampleFiles }
        )

        func makeSnapshot(expanded: String?) -> CommitGraphTableSnapshot {
            CommitGraphTableSnapshot(
                commits: history.rows,
                commitsVersion: 1,
                indexByID: history.indexByID,
                uncommitted: nil,
                columns: cols,
                selectedCommitID: expanded,
                showsBottomPanel: expanded != nil,
                filesViewMode: .tree,
                headSHA: history.head,
                scrollRequest: nil,
                focusListToken: 0
            )
        }

        let hv = NSHostingView(rootView: CommitGraphTableView(snapshot: makeSnapshot(expanded: nil), actions: actions))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = hv
        window.orderBack(nil)
        defer { window.close() }

        func settle() {
            for _ in 0..<3 {
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.004))
                hv.layoutSubtreeIfNeeded()
                hv.displayIfNeeded()
            }
        }
        settle()

        guard let scrollView = findView(ofType: NSScrollView.self, in: hv),
              let tableView = scrollView.documentView as? GraphTableView else {
            return XCTFail("Expected GraphTableView")
        }
        XCTAssertEqual(tableView.numberOfRows, 2000)

        let initialHeight = scrollView.frame.height
        let lastVisible = Int(initialHeight / GraphMetrics.rowHeight) - 1
        hv.rootView = CommitGraphTableView(snapshot: makeSnapshot(expanded: history.rows[lastVisible].id), actions: actions)
        settle()
        XCTAssertEqual(tableView.numberOfRows, 2000)
        XCTAssertTrue(tableView.visibleRect.contains(tableView.rect(ofRow: lastVisible)))
        XCTAssertEqual(tableView.rect(ofRow: lastVisible).height, GraphMetrics.rowHeight, accuracy: 0.5)
        let panel = try XCTUnwrap(findView(ofType: BottomCommitDetailView.self, in: hv))
        XCTAssertFalse(panel.isDescendant(of: scrollView))
        let split = try XCTUnwrap(panel.superview as? NSSplitView)
        XCTAssertTrue(scrollView.isDescendant(of: split))
        XCTAssertFalse(split.isVertical)
        XCTAssertEqual(panel.frame.maxY, split.bounds.height, accuracy: 0.5)
        XCTAssertEqual(panel.frame.minY, scrollView.frame.maxY + split.dividerThickness, accuracy: 0.5)
        XCTAssertEqual(panel.frame.height + scrollView.frame.height + split.dividerThickness, initialHeight, accuracy: 0.5)
        XCTAssertGreaterThan(panel.frame.height, 100)
        let panelFrame = panel.frame
        XCTAssertEqual(countViews(ofType: GlassBackgroundView.self, in: panel), 0)
        XCTAssertEqual(countViews(ofType: NSHostingView<AnyView>.self, in: tableView), 0)

        // Switching commits should reuse the same panel.
        hv.rootView = CommitGraphTableView(snapshot: makeSnapshot(expanded: history.rows[5].id), actions: actions)
        settle()
        XCTAssertEqual(tableView.numberOfRows, 2000)
        XCTAssertEqual(tableView.rect(ofRow: 5).height, GraphMetrics.rowHeight, accuracy: 0.5)
        XCTAssertEqual(tableView.rect(ofRow: 2).height, GraphMetrics.rowHeight, accuracy: 0.5)

        // Scroll far enough to recycle the selected row.
        let maxY = max(0, tableView.frame.height - scrollView.contentView.bounds.height)
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: maxY * 0.5))
        scrollView.reflectScrolledClipView(scrollView.contentView)
        hv.layoutSubtreeIfNeeded()
        hv.displayIfNeeded()
        XCTAssertLessThan(countViews(ofType: CommitGraphCellView.self, in: tableView), 80)

        XCTAssertFalse(tableView.visibleRect.intersects(tableView.rect(ofRow: 5)))
        XCTAssertTrue(findView(ofType: BottomCommitDetailView.self, in: hv) === panel)
        XCTAssertEqual(panel.frame, panelFrame)

        // Closing the panel gives all the space back to the table.
        hv.rootView = CommitGraphTableView(snapshot: makeSnapshot(expanded: nil), actions: actions)
        settle()
        XCTAssertEqual(tableView.numberOfRows, 2000)
        XCTAssertEqual(tableView.rect(ofRow: 5).height, GraphMetrics.rowHeight, accuracy: 0.5)
        XCTAssertNil(findView(ofType: BottomCommitDetailView.self, in: hv))
        XCTAssertEqual(scrollView.frame.height, initialHeight, accuracy: 0.5)
    }

    func testBottomPanelDividerResizesAndRestoresHeight() throws {
        let suite = "GraphTests.bottomPanel.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let split = CommitHistoryContainer(defaults: defaults)
        split.frame = CGRect(x: 0, y: 0, width: 900, height: 700)
        split.setPanelVisible(true)
        let panel = try XCTUnwrap(split.panel)
        split.setPosition(350, ofDividerAt: 0)
        let resized = 350 - split.dividerThickness
        XCTAssertEqual(panel.frame.height, resized, accuracy: 0.5)
        split.setFrameSize(NSSize(width: 800, height: 290))
        XCTAssertGreaterThanOrEqual(split.scrollView.frame.height, 130)
        split.setFrameSize(NSSize(width: 900, height: 700))
        XCTAssertEqual(panel.frame.height, resized, accuracy: 0.5)
        split.setPanelVisible(false)
        XCTAssertEqual(split.scrollView.frame.height, 700, accuracy: 0.5)

        let restored = CommitHistoryContainer(defaults: defaults)
        restored.frame = split.frame
        restored.setPanelVisible(true)
        XCTAssertEqual(try XCTUnwrap(restored.panel).frame.height, resized, accuracy: 0.5)
    }

    func testBottomPanelRapidTogglingKeepsRowFramesContiguous() {
        let history = makeLinearHistory(count: 300)
        let cols = ColumnLayout(showGraph: true, graphWidth: 70, showDate: true, showAuthor: true)
        let actions = CommitGraphTableActions(
            onSelectUncommitted: {},
            onClickCommit: { _ in },
            onMoveSelection: { _ in },
            onToggleInspectorOrSelectFirst: {},
            onEscape: { false },
            onCheckoutDetached: { _ in },
            onCheckoutBadge: { _, _ in },
            onCreateBranch: { _ in },
            onCreateTag: { _ in },
            onCherryPick: { _ in },
            onRevert: { _ in },
            onReset: { _, _ in },
            onHardReset: { _ in },
            onUndoLastCommit: {},
            onCopy: { _ in },
            cachedCommitFiles: { _ in [] },
            loadCommitFiles: { _ in [] }
        )
        func makeSnapshot(expanded: String?) -> CommitGraphTableSnapshot {
            CommitGraphTableSnapshot(
                commits: history.rows,
                commitsVersion: 1,
                indexByID: history.indexByID,
                uncommitted: nil,
                columns: cols,
                selectedCommitID: expanded,
                showsBottomPanel: expanded != nil,
                filesViewMode: .tree,
                headSHA: history.head,
                scrollRequest: nil,
                focusListToken: 0
            )
        }

        let hv = NSHostingView(rootView: CommitGraphTableView(snapshot: makeSnapshot(expanded: nil), actions: actions))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1000, height: 650),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.contentView = hv
        window.orderBack(nil)
        defer { window.close() }

        func pump() {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.004))
            hv.layoutSubtreeIfNeeded()
        }
        pump()
        guard let scrollView = findView(ofType: NSScrollView.self, in: hv),
              let tableView = scrollView.documentView as? GraphTableView else {
            return XCTFail("Expected GraphTableView")
        }

        // Toggle without letting animations finish in between.
        for expanded in [history.rows[0].id, nil, history.rows[3].id, history.rows[1].id, nil, history.rows[0].id, nil] {
            hv.rootView = CommitGraphTableView(snapshot: makeSnapshot(expanded: expanded), actions: actions)
            pump()
        }
        hv.rootView = CommitGraphTableView(snapshot: makeSnapshot(expanded: history.rows[1].id), actions: actions)
        for _ in 0..<3 { pump() }
        hv.displayIfNeeded()

        let visible = tableView.rows(in: tableView.visibleRect)
        XCTAssertGreaterThan(visible.length, 5)
        var expectedY: CGFloat = 0
        for row in visible.location..<(visible.location + visible.length) {
            let rect = tableView.rect(ofRow: row)
            XCTAssertEqual(rect.minY, expectedY, accuracy: 0.5, "row \(row) does not start where the previous ended")
            expectedY = rect.maxY
            guard let rowView = tableView.rowView(atRow: row, makeIfNecessary: false) else {
                XCTFail("missing row view for visible row \(row)")
                continue
            }
            XCTAssertEqual(rowView.frame.minY, rect.minY, accuracy: 0.5, "row view \(row) is off its row rect")
            XCTAssertEqual(rowView.frame.height, rect.height, accuracy: 0.5, "row view \(row) has a stale height")
            let cell = rowView.view(atColumn: 0) as? NSView
            XCTAssertTrue(cell is CommitGraphCellView)
            XCTAssertEqual(cell?.frame.height ?? 0, GraphMetrics.rowHeight, accuracy: 0.5)
        }
    }

    private func findView<T: NSView>(ofType type: T.Type, in root: NSView) -> T? {
        if let match = root as? T { return match }
        for sub in root.subviews {
            if let found = findView(ofType: type, in: sub) { return found }
        }
        return nil
    }

    private func countViews<T: NSView>(ofType type: T.Type, in root: NSView) -> Int {
        var total = (root is T) ? 1 : 0
        for sub in root.subviews { total += countViews(ofType: type, in: sub) }
        return total
    }
}
