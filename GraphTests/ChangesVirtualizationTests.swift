import XCTest
import SwiftUI
import AppKit
@testable import Graph

final class ChangeListModelTests: XCTestCase {
    private func file(_ path: String, staged: Bool, additions: Int = 0) -> FileChange {
        FileChange(path: path, oldPath: nil, status: .modified, staged: staged, additions: additions)
    }

    func testRowsAreFlattenedUnderSectionHeaders() {
        let index = ChangeListIndex(staged: [file("a", staged: true)], unstaged: [file("b", staged: false), file("a", staged: false)])
        XCTAssertEqual(index.rows.map(\.identity), ["header:staged", "S:a", "header:unstaged", "W:b", "W:a"])
        XCTAssertEqual(index.row(of: "W:a"), 4)
        XCTAssertNil(index.change(atRow: 0))
        XCTAssertNil(index.change(atRow: 9))
        XCTAssertEqual(index.changes(Set(["W:a", "S:a", "nope"])).map(\.id), ["S:a", "W:a"], "list order, unknown ids dropped")
        XCTAssertEqual(index.firstFileID, "S:a")
    }

    func testEmptySectionsHaveNoHeader() {
        XCTAssertEqual(ChangeListIndex(unstaged: [file("b", staged: false)]).rows.map(\.identity), ["header:unstaged", "W:b"])
        XCTAssertTrue(ChangeListIndex().rows.isEmpty)
    }

    func testStructureIgnoresCountsButNotMembership() {
        let a = ChangeListIndex(unstaged: [file("b", staged: false, additions: 1)])
        XCTAssertTrue(a.hasSameStructure(as: ChangeListIndex(unstaged: [file("b", staged: false, additions: 2)])))
        XCTAssertFalse(a.hasSameStructure(as: ChangeListIndex(unstaged: [file("c", staged: false)])))
    }

    func testSelectionFollowsAFileToTheOtherSection() {
        let index = ChangeListIndex(staged: [file("a", staged: true)], unstaged: [file("b", staged: false)])
        let next = index.reconciled(selection: ["W:a"], activeID: "W:a")
        XCTAssertEqual(next.selection, ["S:a"])
        XCTAssertEqual(next.activeID, "S:a")
    }

    func testVanishedSelectionFallsBackAndFirstFileIsPickedWhenNothingIsSelected() {
        let index = ChangeListIndex(unstaged: [file("b", staged: false), file("c", staged: false)])
        let first = index.reconciled(selection: [], activeID: nil)
        XCTAssertEqual(first.selection, ["W:b"])
        XCTAssertEqual(first.activeID, "W:b")
        let kept = index.reconciled(selection: ["W:c", "W:gone"], activeID: "W:gone")
        XCTAssertEqual(kept.selection, ["W:c"])
        XCTAssertEqual(kept.activeID, "W:c")
    }

    @MainActor
    func testCacheOnlyRebuildsWhenFilesChange() {
        let cache = ChangeListCache()
        let files = [file("b", staged: false)]
        _ = cache.index(staged: [], unstaged: files)
        let version = cache.version
        _ = cache.index(staged: [], unstaged: files)
        XCTAssertEqual(cache.version, version)
        _ = cache.index(staged: [], unstaged: [file("b", staged: false, additions: 3)])
        XCTAssertEqual(cache.version, version + 1)
    }
}

final class DiffTableModelTests: XCTestCase {
    private func document(lines: Int, changed: Set<Int>) -> DiffDocument {
        let old = (0..<lines).map { "line \($0)" }
        let new = old.enumerated().map { changed.contains($0.offset) ? "LINE \($0.offset)" : $0.element }
        return DiffDocument.build(old: old, new: new, ops: LineDiff.diffLines(old, new, ignoreWhitespace: false))
    }

    func testItemListFindsRowsAndTheFoldsHidingThem() {
        let layout = document(lines: 100, changed: [50]).sideBySide
        let folded = DiffItemList(layout: layout, expanded: [])
        XCTAssertEqual(folded[0], .collapsed(0))
        XCTAssertEqual(folded.position(ofRow: 0), 0)
        XCTAssertEqual(folded.position(ofRow: layout.collapsible[0].upperBound - 1), 0)
        let change = folded.position(ofRow: 50)!
        XCTAssertEqual(folded[change], .row(50))
        XCTAssertEqual(folded.position(ofRow: 99), folded.count - 1)
        XCTAssertNil(folded.position(ofRow: 100))
        XCTAssertNil(folded.position(ofRow: -1))

        let expanded = DiffItemList(layout: layout, expanded: [0, 1])
        XCTAssertEqual(expanded.count, 100)
        XCTAssertEqual(expanded.position(ofRow: 73), 73)
    }

    func testWrapBreaksAfterSpacesAndCutsLongWords() {
        XCTAssertEqual(DiffWrap.lines("", width: 10), [0..<0])
        XCTAssertEqual(DiffWrap.lines("short", width: 10), [0..<5])
        XCTAssertEqual(DiffWrap.lines("aaaa bbbb cccc", width: 10), [0..<10, 10..<14])
        XCTAssertEqual(DiffWrap.lines("abcdefghijklmnop", width: 10), [0..<10, 10..<16])
        XCTAssertEqual(DiffWrap.lines("ab cdefghijklmnop", width: 10), [0..<3, 3..<13, 13..<17])
        // A space just past the edge stays on its line instead of pushing the word down.
        XCTAssertEqual(DiffWrap.lines("aaaa bbbbb cccc", width: 10), [0..<11, 11..<15])
        XCTAssertEqual(DiffWrap.lines("aaaaaaaaaa ", width: 10), [0..<11])
        XCTAssertEqual(DiffWrap.lineCount("aaaaaaaaaa ", width: 10), 1)
        XCTAssertEqual(DiffWrap.lines("漢字 ab", width: 4), [0..<3, 3..<5])
    }

    func testWrapCountsWideCharactersAsTwoColumnsAndCoversTheWholeText() {
        XCTAssertEqual(DiffWrap.lines("漢字漢字漢字", width: 4), [0..<2, 2..<4, 4..<6])
        // Surrogate pairs are never split.
        XCTAssertEqual(DiffWrap.lines("😀😀😀", width: 4), [0..<4, 4..<6])
        for text in ["Tiến hành áp dụng ảo hóa cho phần git diff và danh sách tệp", "x = \"漢字 mixed 😀 text\" // trailing"] {
            for width in [2, 5, 13, 40] {
                let lines = DiffWrap.lines(text, width: width)
                XCTAssertEqual(lines.first?.lowerBound, 0)
                XCTAssertEqual(lines.last?.upperBound, text.utf16.count)
                XCTAssertTrue(zip(lines, lines.dropFirst()).allSatisfy { $0.upperBound == $1.lowerBound })
                XCTAssertEqual(lines.count, DiffWrap.lineCount(text, width: width))
            }
        }
    }

    func testOnlyVeryLongASCIILinesAreWindowed() {
        XCTAssertNil(DiffTextLayout.window(for: String(repeating: "a", count: 500), offset: 3000))
        XCTAssertNil(DiffTextLayout.window(for: String(repeating: "é", count: 5000), offset: 3000))
        let long = String(repeating: "a", count: 100_000)
        XCTAssertEqual(DiffTextLayout.window(for: long, offset: 0), 0)
        let column = 50_000
        let start = DiffTextLayout.window(for: long, offset: CGFloat(column) * DiffMetrics.charWidth)!
        XCTAssertLessThan(start, column)
        XCTAssertGreaterThan(start, column - 1_000)
    }
}

/// Drives the real views in an offscreen window.
@MainActor
final class ChangesViewHostingTests: XCTestCase {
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

    private func key(_ code: UInt16, _ characters: String, modifiers: NSEvent.ModifierFlags = [], window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
                         windowNumber: window.windowNumber, context: nil, characters: characters,
                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    func testChangesInspectorIsRightOfDiff() async throws {
        let repo = try await TempRepo(initialFiles: ["a.txt": "before\n"])
        try repo.write("a.txt", "after\n")
        let store = RepositoryStore(repo: repo.repo)
        await store.reload()
        let (window, hostView) = host(ChangesView(store: store))
        defer { window.close() }
        try await settle(hostView, until: { self.descendants(DiffNSTableView.self, in: hostView).first != nil }, seconds: 3)
        let diff = try XCTUnwrap(descendants(DiffNSTableView.self, in: hostView).first?.enclosingScrollView)
        let files = try XCTUnwrap(descendants(ChangeTableView.self, in: hostView).first?.enclosingScrollView)
        XCTAssertLessThanOrEqual(diff.convert(diff.bounds, to: hostView).maxX,
                                 files.convert(files.bounds, to: hostView).minX)
    }

    func testListSelectsFirstFileAndSpaceStagesTheSelection() async throws {
        let r = try await TempRepo(initialFiles: ["a.txt": "1\n", "b.txt": "1\n"])
        try r.write("a.txt", "2\n")
        try r.write("b.txt", "2\n")
        let store = RepositoryStore(repo: r.repo)
        await store.reload()
        let (w, hv) = host(ChangesView(store: store))
        defer { w.close() }
        try await settle(hv)
        let table = try XCTUnwrap(descendants(ChangeTableView.self, in: hv).first)
        XCTAssertEqual(table.numberOfRows, 3, "Unstaged header + 2 files")
        XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: 1))

        // A header is never part of a selection.
        let proposed = table.delegate?.tableView?(table, selectionIndexesForProposedSelection: IndexSet(integersIn: 0..<3))
        XCTAssertEqual(proposed, IndexSet(integersIn: 1..<3))

        table.keyDown(with: key(49, " ", window: w))
        try await settle(hv, until: { store.status.staged.count == 1 && table.numberOfRows == 4 }, seconds: 8)
        XCTAssertEqual(store.status.staged.map(\.path), ["a.txt"])
        try await settle(hv)
        XCTAssertEqual(table.selectedRowIndexes, IndexSet(integer: 1), "selection follows the file into Staged")
        let cell = try XCTUnwrap(table.view(atColumn: 0, row: 1, makeIfNecessary: false) as? ChangeCellView)
        XCTAssertEqual(cell.change?.id, "S:a.txt")
    }

    func testStagingCheckboxTogglesTheIndexWithoutChangingTheSelectedDiff() async throws {
        let r = try await TempRepo(initialFiles: ["a.txt": "one\n", "nested/b.txt": "original\n"])
        try r.write("a.txt", "changed\n")
        try r.write("nested/b.txt", "staged\n")
        try await r.repo.stage(["nested/b.txt"])
        try r.write("nested/b.txt", "working copy\n")

        let store = RepositoryStore(repo: r.repo)
        await store.reload()
        let (window, hostingView) = host(ChangesView(store: store))
        defer { window.close() }
        try await settle(hostingView)
        let table = try XCTUnwrap(descendants(ChangeTableView.self, in: hostingView).first)

        func checkbox(row: Int, label: String, state: NSControl.StateValue) throws -> NSButton {
            let cell = try XCTUnwrap(table.view(atColumn: 0, row: row, makeIfNecessary: false) as? ChangeCellView)
            let button = try XCTUnwrap(cell.accessibilityChildren()?.first as? NSButton)
            XCTAssertTrue(button.isEnabled)
            XCTAssertEqual(button.accessibilityRole(), .checkBox)
            XCTAssertEqual(button.accessibilityLabel(), label)
            XCTAssertEqual(button.state, state)
            XCTAssertEqual(button.accessibilityValue() as? Int, state.rawValue)
            XCTAssertTrue(table.validateProposedFirstResponder(button, for: nil))
            return button
        }

        table.selectRowIndexes(IndexSet(integer: 3), byExtendingSelection: false)
        try await settle(hostingView, until: { store.sessionState.changes.activeID == "W:a.txt" })
        XCTAssertEqual(store.sessionState.changes.activeID, "W:a.txt")
        _ = try checkbox(row: 1, label: "Unstage nested/b.txt", state: .on)
        let lock = r.dir.appendingPathComponent(".git/index.lock")
        try Data().write(to: lock)
        try checkbox(row: 4, label: "Stage nested/b.txt", state: .off).performClick(nil)
        XCTAssertTrue(store.hasPendingIndexUpdate)
        try await settle(hostingView, until: { !store.hasPendingIndexUpdate }, seconds: 8)
        XCTAssertEqual(store.toast?.kind, .error)
        XCTAssertEqual(try r.read("nested/b.txt"), "working copy\n")
        try FileManager.default.removeItem(at: lock)

        try checkbox(row: 4, label: "Stage nested/b.txt", state: .off).performClick(nil)
        try await settle(hostingView, until: { !store.hasPendingIndexUpdate && table.numberOfRows == 4 }, seconds: 8)
        let staged = try await r.g("show", ":nested/b.txt")
        XCTAssertEqual(staged, "working copy\n")
        XCTAssertEqual(store.sessionState.changes.activeID, "W:a.txt")

        let checked = try checkbox(row: 1, label: "Unstage nested/b.txt", state: .on)
        XCTAssertTrue(checked.accessibilityPerformPress())
        try await settle(hostingView, until: { !store.hasPendingIndexUpdate && store.status.staged.isEmpty }, seconds: 8)
        XCTAssertTrue(store.status.staged.isEmpty)
        XCTAssertEqual(try r.read("nested/b.txt"), "working copy\n")
        XCTAssertEqual(store.sessionState.changes.activeID, "W:a.txt")
    }

    func testQueuedStagingKeepsEveryFileAndUnstagesBothSidesOfARename() async throws {
        let r = try await TempRepo(initialFiles: ["old.txt": "original\n"])
        try await r.g("mv", "old.txt", "renamed.txt")
        try r.write("literal[1].txt", "stage me\n")
        try r.write("literal1.txt", "leave me\n")
        try r.write("line\nbreak.txt", "stage me too\n")
        let store = RepositoryStore(repo: r.repo)
        await store.reload()

        let rename = try XCTUnwrap(store.status.staged.first)
        let literal = try XCTUnwrap(store.status.unstaged.first { $0.path == "literal[1].txt" })
        let newline = try XCTUnwrap(store.status.unstaged.first { $0.path == "line\nbreak.txt" })
        store.setFilesStaged([rename], stage: false)
        store.setFilesStaged([literal], stage: true)
        store.setFilesStaged([newline], stage: true)
        XCTAssertTrue(store.hasPendingIndexUpdate)

        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while store.hasPendingIndexUpdate, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(store.hasPendingIndexUpdate)
        XCTAssertEqual(Set(store.status.staged.map(\.path)), [literal.path, newline.path])
        XCTAssertEqual(Set(store.status.unstaged.map(\.path)), ["old.txt", "renamed.txt", "literal1.txt"])
        XCTAssertEqual(try r.read("renamed.txt"), "original\n")
    }

    func testUnstageOnAnUnbornBranchPreservesTheModifiedNewFile() async throws {
        let r = try await TempRepo(initialFiles: [:])
        try r.write("new.txt", "index version\n")
        try await r.repo.stage(["new.txt"])
        try r.write("new.txt", "working copy\n")

        try await r.repo.unstage(["new.txt"])
        let status = try await r.repo.status()
        XCTAssertTrue(status.staged.isEmpty)
        XCTAssertEqual(status.unstaged.map(\.path), ["new.txt"])
        XCTAssertEqual(try r.read("new.txt"), "working copy\n")
    }

    func testListOnlyCreatesViewsForVisibleFiles() async throws {
        let r = try await TempRepo(initialFiles: ["seed": "x\n"])
        for i in 0..<400 { try r.write("dir/file\(i).txt", "x\n") }
        let store = RepositoryStore(repo: r.repo)
        await store.reload()
        let (w, hv) = host(ChangesView(store: store))
        defer { w.close() }
        try await settle(hv)
        let table = try XCTUnwrap(descendants(ChangeTableView.self, in: hv).first)
        XCTAssertEqual(table.numberOfRows, 401)
        table.scrollRowToVisible(400)
        try await settle(hv)
        XCTAssertLessThan(descendants(ChangeCellView.self, in: table).count, 60)
    }

    private func bigDiff(lines: Int = 600, changed: [Int] = [10, 300, 590]) async throws -> (TempRepo, DiffViewModel) {
        let base = (0..<lines).map { "let value\($0) = \($0)" }
        let r = try await TempRepo(initialFiles: ["big.swift": base.joined(separator: "\n") + "\n"])
        var next = base
        for i in changed { next[i] = "let value\(i) = changed" }
        try r.write("big.swift", next.joined(separator: "\n") + "\n")
        let model = DiffViewModel(repo: r.repo, source: .workingTree(path: "big.swift"))
        model.hunkEditing = true
        return (r, model)
    }

    private func visibleLineNumbers(_ table: NSTableView) -> [Int] {
        let range = table.rows(in: table.visibleRect)
        return (range.location..<NSMaxRange(range)).compactMap {
            (table.view(atColumn: 0, row: $0, makeIfNecessary: false) as? DiffCodeCellView)?.content?.row.right?.number
        }
    }

    func testDiffTableRebuildsForDifferentDocumentAtSameVersion() throws {
        let model = DiffViewModel(repo: GitRepository(url: FileManager.default.temporaryDirectory),
                                  source: .commit(sha: "HEAD", path: "file"))
        func snapshot(_ count: Int) -> DiffTableSnapshot {
            let old = (0..<count).map { "line \($0)" }
            var new = old
            new[count / 2] = "changed"
            let doc = DiffDocument.build(old: old, new: new, ops: LineDiff.diff(old, new))
            return DiffTableSnapshot(document: doc, version: 1, mode: .sideBySide,
                                     expanded: [], wrap: false, horizontalOffset: 0,
                                     currentChange: 0, scrollRequest: 0, hunkEntries: [:])
        }
        let long = snapshot(200), short = snapshot(2)
        let coordinator = DiffTableView.Coordinator(snapshot: long, model: model)
        let table = DiffNSTableView()
        let scroll = NSScrollView()
        scroll.documentView = table
        coordinator.attach(table, scrollView: scroll)
        defer { coordinator.detach() }
        for next in [short, long, short] {
            coordinator.apply(next, model: model)
            XCTAssertEqual(coordinator.items, DiffItemList(layout: next.layout, expanded: []))
            XCTAssertNil(coordinator.tableView(table, viewFor: nil, row: coordinator.items.count))
        }
    }

    private func find(_ id: String, in element: AnyObject) -> AnyObject? {
        if element.accessibilityIdentifier?() == id { return element }
        for child in element.accessibilityChildren?() ?? [] {
            if let match = find(id, in: child as AnyObject) { return match }
        }
        return nil
    }

    func testChangesBlameTogglesInPlace() async throws {
        let temp = try await TempRepo(initialFiles: ["a.txt": "original\n"])
        try temp.write("a.txt", "original\nnew\n")
        let store = RepositoryStore(repo: temp.repo)
        await store.reload()
        let attribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previous = NSApp.accessibilityAttributeValue(attribute) as? Bool ?? false
        NSApp.accessibilitySetValue(true, forAttribute: attribute)
        defer { NSApp.accessibilitySetValue(previous, forAttribute: attribute) }
        let (window, hv) = host(ChangesView(store: store))
        defer { window.close() }
        try await settle(hv, until: { self.descendants(DiffNSTableView.self, in: hv).first != nil }, seconds: 3)
        let table = try XCTUnwrap(descendants(DiffNSTableView.self, in: hv).first)
        let button = try XCTUnwrap(find("changes-blame", in: hv))
        XCTAssertTrue(button.accessibilityPerformPress?() ?? false)
        try await settle(hv, until: { table.coordinator?.snapshot.blameDocument != nil }, seconds: 3)
        let blame = try XCTUnwrap(table.coordinator?.snapshot.blameDocument)
        XCTAssertEqual(blame.line(at: 1)?.commitSHA, store.headSHA)
        XCTAssertEqual(blame.line(at: 2)?.commitSHA, BlameCommit.uncommittedSHA)
        XCTAssertTrue(table.coordinator?.snapshot.showBlame == true)
        XCTAssertNil(store.diffRequest)
        XCTAssertTrue(button.accessibilityPerformPress?() ?? false)
        try await settle(hv, until: { table.coordinator?.snapshot.showBlame == false })
        XCTAssertTrue(table.coordinator?.snapshot.showBlame == false)
        XCTAssertNil(store.diffRequest)
    }

    func testLargeSnapshotTableReusesCellsAndFilters() async throws {
        let files = (0..<50_000).map {
            CommitFile(path: "src/file\($0).swift", oldPath: nil, status: .unmodified, additions: 0, deletions: 0)
        }
        let snapshot = CommitSnapshot(files: files, submodules: [files[0].path: "abc"], links: [files[1].path])
        let rows = await CommitFileDisplayRow.treeRows(for: files)
        let tree = SnapshotTree(sha: "test", snapshot: snapshot, rows: rows)
        var selections: [String] = []
        func view(_ filter: String = "", path: String? = nil) -> SnapshotTable {
            SnapshotTable(tree: tree, filter: filter, path: path, select: { selections.append($0) })
        }
        let (window, hv) = host(view(), size: CGSize(width: 300, height: 480))
        defer { window.close() }
        try await settle(hv, until: { !descendants(SnapshotCell.self, in: hv).isEmpty })
        let table = try XCTUnwrap(descendants(NSTableView.self, in: hv).first)
        XCTAssertEqual(table.numberOfRows, 50_001)
        XCTAssertFalse(table is NSOutlineView)
        XCTAssertLessThan(descendants(SnapshotCell.self, in: hv).count, 60)
        XCTAssertEqual(table.delegate?.tableView?(table, shouldSelectRow: 1), false)
        let folder = try XCTUnwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        let disclosure = try XCTUnwrap(descendants(NSButton.self, in: folder).first)
        disclosure.performClick(nil)
        try await settle(hv, until: { table.numberOfRows == 1 }, seconds: 3)
        XCTAssertEqual(table.numberOfRows, 1)
        hv.rootView = view("file49999")
        try await settle(hv, until: { (table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? SnapshotCell)?.textField?.stringValue == files[49_999].path }, seconds: 3)
        table.selectRowIndexes(IndexSet(integer: 0), byExtendingSelection: false)
        XCTAssertEqual(selections, [files[49_999].path])
        hv.rootView = view()
        try await settle(hv, until: { (table.view(atColumn: 0, row: 0, makeIfNecessary: false) as? SnapshotCell)?.textField?.stringValue == "src" })
        let restored = try XCTUnwrap(table.view(atColumn: 0, row: 0, makeIfNecessary: true))
        try XCTUnwrap(descendants(NSButton.self, in: restored).first).performClick(nil)
        try await settle(hv, until: { table.numberOfRows == 50_001 })
        XCTAssertEqual(table.numberOfRows, 50_001)
        hv.rootView = view(path: files[49_999].path)
        try await settle(hv, until: { table.selectedRow == 50_000 })
        XCTAssertEqual(table.selectedRow, 50_000)
        XCTAssertTrue(NSLocationInRange(50_000, table.rows(in: table.visibleRect)))
        XCTAssertLessThan(descendants(SnapshotCell.self, in: hv).count, 60)
        XCTAssertEqual(selections.count, 1)
    }

    func testBottomInspectorPlacementAndResize() async throws {
        let temp = try await TempRepo(initialFiles: ["a.txt": "hello"])
        let store = RepositoryStore(repo: temp.repo)
        await store.reload()
        let sha = try XCTUnwrap(store.headSHA)
        store.selectedCommitID = sha
        store.showCommitInspector = false
        let suite = "GraphTests.bottom.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let attribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previous = NSApp.accessibilityAttributeValue(attribute) as? Bool ?? false
        NSApp.accessibilitySetValue(true, forAttribute: attribute)
        defer { NSApp.accessibilitySetValue(previous, forAttribute: attribute) }
        let (window, hv) = host(CommitGraphView(store: store).defaultAppStorage(defaults),
                                size: CGSize(width: 840, height: 600))
        defer { window.close() }

        func press(_ id: String) async throws {
            try await settle(hv, until: { find(id, in: hv) != nil }, seconds: 3)
            let button = try XCTUnwrap(find(id, in: hv))
            XCTAssertTrue(button.accessibilityPerformPress?() ?? false)
        }
        try await press("commit-placement:inline")
        try await press("commit-diff:a.txt")
        XCTAssertEqual(store.commitPreview?.source.path, "a.txt")
        XCTAssertEqual(defaults.string(forKey: CommitInspectorStyle.storageKey), "inline")
        let graph = try XCTUnwrap(descendants(CommitHistoryContainer.self, in: hv).first)
        let height = graph.bounds.height
        let divider = try XCTUnwrap(descendants(InspectorDivider.Handle.self, in: hv).first)
        let point = divider.convert(NSPoint(x: divider.bounds.midX, y: divider.bounds.midY), to: nil)
        window.makeKeyAndOrderFront(nil)
        for (type, dy) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseDragged, -50.0), (.leftMouseUp, -50.0)] {
            let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: point.x, y: point.y + dy),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            NSApp.sendEvent(event)
            try await Task.sleep(for: .milliseconds(30))
        }
        try await settle(hv, until: { graph.bounds.height == height + 50 })
        XCTAssertEqual(graph.bounds.height, height + 50, accuracy: 1)
        XCTAssertEqual(defaults.double(forKey: "graph.commitDetails.bottomHeight"), 216, accuracy: 1)
        try await press("commit-placement:rightPanel")
        try await settle(hv, until: { graph.bounds.height > height + 200 })
        XCTAssertGreaterThan(graph.bounds.height, height + 200)
        XCTAssertEqual(store.selectedCommitID, sha)
        XCTAssertEqual(store.commitPreview?.source.path, "a.txt")
        try await press("commit-placement:inline")
        try await settle(hv, until: { graph.bounds.height == height + 50 })
        XCTAssertEqual(graph.bounds.height, height + 50, accuracy: 1)
    }

    func testHistoryInspectorDragToCloseAndReopen() async throws {
        let temp = try await TempRepo(initialFiles: ["a.txt": "hello"])
        let store = RepositoryStore(repo: temp.repo)
        await store.reload()
        let sha = try XCTUnwrap(store.headSHA)
        store.selectedCommitID = sha
        store.showCommitInspector = true
        store.showCommitFileTree = true
        let suite = "GraphTests.inspector.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(0.0, forKey: "history.inspectorWidth")
        let workspace = WorkspaceStore(defaults: defaults)
        let tab = RepositoryTab(content: .repository(url: temp.dir, store: store, error: nil))
        workspace.adoptTabsForTesting([tab], active: tab.id)
        let (window, hv) = host(RepositoryContentView(store: store, workspace: workspace).defaultAppStorage(defaults))
        defer { window.close() }

        func inspector() -> NSScrollView? {
            descendants(SnapshotCell.self, in: hv).first?.enclosingScrollView
        }
        func drag(by distance: CGFloat) async throws {
            let scroll = try XCTUnwrap(inspector())
            let frame = scroll.convert(scroll.bounds, to: nil)
            let start = NSPoint(x: frame.minX - 0.5, y: frame.midY)
            window.makeKeyAndOrderFront(nil)
            for (type, dx) in [(NSEvent.EventType.leftMouseDown, CGFloat.zero),
                               (.leftMouseDragged, distance / 2), (.leftMouseDragged, distance), (.leftMouseUp, distance)] {
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: start.x + dx, y: start.y),
                    modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                NSApp.sendEvent(event)
                try await Task.sleep(for: .milliseconds(30))
            }
        }

        try await settle(hv, until: { inspector() != nil }, seconds: 3)
        let initial = try XCTUnwrap(inspector()).frame.width
        XCTAssertEqual(initial, Sizing.commitInspectorWidth.ideal, accuracy: 1)
        try await drag(by: initial - 210)
        try await settle(hv, until: { inspector()?.frame.width == Sizing.commitInspectorWidth.min })
        XCTAssertEqual(try XCTUnwrap(inspector()).frame.width, Sizing.commitInspectorWidth.min, accuracy: 1)
        try await drag(by: -60)
        try await settle(hv, until: { inspector()?.frame.width == 330 })
        XCTAssertEqual(try XCTUnwrap(inspector()).frame.width, 330, accuracy: 1)
        try await drag(by: 330)
        try await settle(hv, until: { inspector() == nil })
        XCTAssertFalse(store.showCommitInspector)
        XCTAssertNil(inspector())
        XCTAssertEqual(store.selectedCommitID, sha)
        store.toggleRightInspector()
        try await settle(hv, until: { inspector() != nil }, seconds: 3)
        XCTAssertEqual(try XCTUnwrap(inspector()).frame.width, 330, accuracy: 1)
    }

    func testRightInspectorSwitchesChangedFilesBetweenTreeAndList() async throws {
        let temp = try await TempRepo(initialFiles: ["keep.txt": "unchanged"])
        try temp.write("src/lib/a.txt", "added")
        try await temp.commitAll("add nested file")
        let store = RepositoryStore(repo: temp.repo)
        await store.reload()
        store.selectedCommitID = try XCTUnwrap(store.headSHA)
        store.showCommitInspector = true
        let commit = try XCTUnwrap(store.selectedCommit)
        let suite = "GraphTests.fileMode.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set("list", forKey: CommitFilesViewMode.storageKey)
        let attribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previous = NSApp.accessibilityAttributeValue(attribute) as? Bool ?? false
        NSApp.accessibilitySetValue(true, forAttribute: attribute)
        defer { NSApp.accessibilitySetValue(previous, forAttribute: attribute) }
        let (window, hv) = host(CommitDetailView(store: store, commit: commit).defaultAppStorage(defaults),
                                size: CGSize(width: 270, height: 700))
        defer { window.close() }

        let file = "commit-diff:src/lib/a.txt"
        let folder = "commit-folder:src/lib"
        func press(_ id: String) throws {
            let button = try XCTUnwrap(find(id, in: hv))
            XCTAssertTrue(button.accessibilityPerformPress?() ?? false)
        }
        try await settle(hv, until: { find(file, in: hv) != nil })
        XCTAssertNil(find(folder, in: hv))
        try press(file)
        try press("commit-files-mode")
        try await settle(hv, until: { find(folder, in: hv) != nil })
        XCTAssertEqual(defaults.string(forKey: CommitFilesViewMode.storageKey), "tree")
        XCTAssertFalse(store.showCommitFileTree)
        XCTAssertNil(find("commit-diff:keep.txt", in: hv))
        XCTAssertNotNil(find(file, in: hv))
        try press(folder)
        try await settle(hv, until: { find(file, in: hv) == nil })
        XCTAssertNil(find(file, in: hv))
        try press("commit-files-mode")
        try await settle(hv, until: { find(file, in: hv) != nil })
        XCTAssertNotNil(find(file, in: hv))
        XCTAssertNil(find(folder, in: hv))
        XCTAssertEqual(store.commitPreview?.source.path, "src/lib/a.txt")
        XCTAssertEqual(defaults.string(forKey: CommitFilesViewMode.storageKey), "list")
    }

    func testRightInspectorPreviewsDiffAndSnapshotInPlace() async throws {
        let temp = try await TempRepo(initialFiles: ["a.txt": "before", "b.txt": "unchanged"])
        try temp.write("a.txt", "after")
        try await temp.commitAll("edit a")
        let store = RepositoryStore(repo: temp.repo)
        await store.reload()
        store.selectedCommitID = try XCTUnwrap(store.headSHA)
        store.showCommitInspector = true
        let commit = try XCTUnwrap(store.selectedCommit)
        let suite = "GraphTests.rightPreview.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let attribute = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previous = NSApp.accessibilityAttributeValue(attribute) as? Bool ?? false
        NSApp.accessibilitySetValue(true, forAttribute: attribute)
        defer { NSApp.accessibilitySetValue(previous, forAttribute: attribute) }
        let (window, hv) = host(HStack {
            CommitGraphView(store: store)
            CommitDetailView(store: store, commit: commit).frame(width: 350)
        }.defaultAppStorage(defaults))
        defer { window.close() }

        func text() -> [String] {
            let table = descendants(DiffNSTableView.self, in: hv).first
            return table?.coordinator?.snapshot.layout.rows.compactMap { $0.right?.text } ?? []
        }
        try await settle(hv, until: { find("commit-diff:a.txt", in: hv) != nil }, seconds: 3)
        let container = try XCTUnwrap(descendants(CommitHistoryContainer.self, in: hv).first)
        XCTAssertEqual(container.scrollView.frame, container.bounds)
        let file = try XCTUnwrap(find("commit-diff:a.txt", in: hv))
        XCTAssertTrue(file.accessibilityPerformPress?() ?? false)
        // A click can start the diff immediately with the inspector's existing metadata.
        XCTAssertEqual(store.commitDiff?.comparison?.sha, commit.id)
        XCTAssertEqual(store.commitDiff?.comparison?.files, store.cachedCommitFiles(for: commit.id))
        try await settle(hv, until: { text().contains("after") }, seconds: 3)
        XCTAssertTrue(text().contains("after"))
        XCTAssertNil(store.diffRequest)
        let table = try XCTUnwrap(descendants(DiffNSTableView.self, in: hv).first)
        let browser = CommitBrowser(store: store)
        browser.preview(commit.id, "a.txt", showFile: false, showBlame: true)
        try await settle(hv, until: { table.coordinator?.snapshot.blameDocument != nil }, seconds: 3)
        XCTAssertEqual(table.coordinator?.snapshot.blameDocument?.line(at: 1)?.commitSHA, commit.id)
        XCTAssertTrue(table.coordinator?.snapshot.showBlame == true)
        XCTAssertNil(store.diffRequest)
        browser.preview(commit.id, "a.txt", showFile: false)
        try await settle(hv, until: { table.coordinator?.snapshot.showBlame == false })
        XCTAssertTrue(table.coordinator?.snapshot.showBlame == false)
        browser.preview(commit.id, "a.txt", showFile: false, showBlame: true)
        try await settle(hv, until: { table.coordinator?.snapshot.showBlame == true })
        XCTAssertTrue(table.coordinator?.snapshot.showBlame == true)
        XCTAssertNil(store.diffRequest)
        let toggle = try XCTUnwrap(find("commit-file-tree", in: hv))
        XCTAssertTrue(toggle.accessibilityPerformPress?() ?? false)
        func tree() -> NSTableView? {
            descendants(NSTableView.self, in: hv).first { !$0.isDescendant(of: container) && $0.numberOfRows == 2 }
        }
        try await settle(hv, until: { tree() != nil }, seconds: 3)
        XCTAssertNil(store.commitDiff)
        let list = try XCTUnwrap(tree())
        list.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        try await settle(hv, until: { text() == ["unchanged"] }, seconds: 3)
        XCTAssertEqual(text(), ["unchanged"])
        XCTAssertNil(store.diffRequest)
        XCTAssertTrue(store.showCommitInspector)
        store.showCommitInspector = false
        try await settle(hv, until: { !container.scrollView.isHidden })
        XCTAssertFalse(container.scrollView.isHidden)
        XCTAssertNil(store.commitPreview)
    }

    func testFileViewerSwitchesPaths() async throws {
        let temp = try await TempRepo(initialFiles: ["a.txt": "first", "src/b.txt": "second\nthird"])
        let sha = try await temp.g("rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        func viewer(_ path: String) -> SnapshotView {
            SnapshotView(repo: temp.repo, sha: sha, path: path, select: { _ in })
        }
        let (window, hv) = host(viewer("a.txt"))
        defer { window.close() }
        for (path, expected) in [("a.txt", ["first"]), ("src/b.txt", ["second", "third"]), ("a.txt", ["first"])] {
            hv.rootView = viewer(path)
            func visibleText() -> [String] {
                guard let table = descendants(DiffNSTableView.self, in: hv).first else { return [] }
                return table.coordinator?.snapshot.layout.rows.compactMap { $0.right?.text } ?? []
            }
            try await settle(hv, until: { visibleText() == expected }, seconds: 3)
            XCTAssertEqual(visibleText(), expected)
        }
    }

    func testSwitchingCommitFiles() async throws {
        let lines = (0..<200).map { "line \($0)" }.joined(separator: "\n")
        let repo = try await TempRepo(initialFiles: ["long.txt": lines, "short.txt": "before"])
        try repo.write("long.txt", lines.replacingOccurrences(of: "line 100", with: "changed"))
        try repo.write("short.txt", "after")
        try await repo.commitAll("edit both")
        let sha = try await repo.g("rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        let model = DiffViewModel(repo: repo.repo, source: .commit(sha: sha, path: "long.txt"))
        let (window, hv) = host(DiffBody(model: model, embedded: false))
        defer { window.close() }
        try await settle(hv, until: { model.document != nil && !model.isLoading })
        for path in ["short.txt", "long.txt", "short.txt"] {
            let version = model.resultVersion
            model.setSource(.commit(sha: sha, path: path))
            try await settle(hv, until: { model.resultVersion > version && !model.isLoading }, seconds: 5)
            let table = try XCTUnwrap(descendants(DiffNSTableView.self, in: hv).first)
            let layout = try XCTUnwrap(model.layout)
            XCTAssertEqual(model.sideB.path, path)
            XCTAssertEqual(table.numberOfRows, layout.displayItems(expanded: model.expanded).count)
        }
    }

    func testDiffRecyclesRowsAndScrollsToTheCurrentChange() async throws {
        let (r, model) = try await bigDiff()
        defer { _ = r }
        let (w, hv) = host(DiffBody(model: model, embedded: true))
        defer { w.close() }
        try await settle(hv, until: { model.document != nil && !model.isLoading }, seconds: 10)
        try await settle(hv)
        let table = try XCTUnwrap(descendants(DiffNSTableView.self, in: hv).first)
        XCTAssertTrue(visibleLineNumbers(table).contains(11), "opens on the first change")

        model.expandAll()
        try await settle(hv)
        XCTAssertEqual(table.numberOfRows, 600)
        XCTAssertLessThan(descendants(DiffCodeCellView.self, in: table).count, 120)
        XCTAssertTrue(visibleLineNumbers(table).contains(11), "expanding keeps the place")

        model.go(to: 2)
        try await settle(hv, until: { self.visibleLineNumbers(table).contains(591) }, seconds: 3)
        XCTAssertTrue(visibleLineNumbers(table).contains(591))

        model.mode = .unified
        try await settle(hv)
        XCTAssertTrue(visibleLineNumbers(table).contains(591), "a layout switch lands on the current change")

        model.mode = .sideBySide
        model.wrapLines = true
        try await settle(hv)
        w.setContentSize(CGSize(width: 420, height: 700))
        try await settle(hv)
        let tall = (0..<table.numberOfRows).contains { table.rect(ofRow: $0).height > 18 && table.rect(ofRow: $0).height != 28 }
        XCTAssertTrue(tall, "narrow wrapped rows grow")
    }

    func testOpeningOneFoldInsertsItsRows() async throws {
        let (r, model) = try await bigDiff()
        defer { _ = r }
        let (w, hv) = host(DiffBody(model: model, embedded: true))
        defer { w.close() }
        try await settle(hv, until: { model.document != nil && !model.isLoading }, seconds: 10)
        try await settle(hv)
        let table = try XCTUnwrap(descendants(DiffNSTableView.self, in: hv).first)
        let layout = try XCTUnwrap(model.layout)
        let before = table.numberOfRows
        model.expanded.insert(1)
        try await settle(hv)
        XCTAssertEqual(table.numberOfRows, before + layout.collapsible[1].count - 1)
        XCTAssertEqual(table.numberOfRows, layout.displayItems(expanded: [1]).count)
    }

    /// With GRAPH_UI_SNAPSHOT=<dir>: renders each layout, light and dark, for a visual check.
    func testRenderDiffSnapshots() async throws {
        guard let dir = ProcessInfo.processInfo.environment["GRAPH_UI_SNAPSHOT"] else { throw XCTSkip("GRAPH_UI_SNAPSHOT not set") }
        let base = (0..<60).map { "func item\($0)(value: Int) -> String { return \"value \\(value) number \($0)\" } // trailing note" }
        let r = try await TempRepo(initialFiles: ["Sources/App/View.swift": base.joined(separator: "\n") + "\n"])
        var next = base
        next[5] = "func item5(value: Double) -> String { return \"giá trị 漢字\" } // changed"
        next.insert(contentsOf: ["// added one", "// added two", "// added three"], at: 9)
        next.removeSubrange(16..<18)
        try r.write("Sources/App/View.swift", next.joined(separator: "\n") + "\n")
        try r.write("Sources/App/New.swift", "let a = 1\n")
        try r.write("README.md", "hello\n")
        try await r.g("add", "README.md")
        try r.write("README.md", "hello\nAnother local edit.\n")
        let store = RepositoryStore(repo: r.repo)
        await store.reload()
        for (name, appearance) in [("dark", NSAppearance.Name.darkAqua), ("light", .aqua)] {
            for (label, mode, wrap) in [("sbs", DiffViewMode.sideBySide, false), ("blocks", .blocks, false),
                                        ("unified", .unified, false), ("wrap", .sideBySide, true)] {
                let model = DiffViewModel(repo: r.repo, source: .workingTree(path: "Sources/App/View.swift"))
                model.hunkEditing = true
                model.mode = mode
                model.wrapLines = wrap
                let view = DiffBody(model: model, embedded: true).background(Color(nsColor: .windowBackgroundColor))
                let (w, hv) = host(view, size: CGSize(width: 900, height: 520))
                w.appearance = NSAppearance(named: appearance)
                try await settle(hv, until: { model.document != nil && !model.isLoading }, seconds: 10)
                try await settle(hv)
                write(hv, "\(dir)/diff-\(label)-\(name).png")
                w.close()
            }
            let view = ChangesView(store: store).background(Color(nsColor: .windowBackgroundColor))
            let (w, hv) = host(view, size: CGSize(width: 900, height: 520))
            w.appearance = NSAppearance(named: appearance)
            try await settle(hv, seconds: 2)
            write(hv, "\(dir)/changes-\(name).png")
            w.close()
        }
    }

    private func write(_ view: NSView, _ path: String) {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    func testStagingAHunkReloadsInPlace() async throws {
        let (r, model) = try await bigDiff()
        var staged: [HunkEntry] = []
        model.hunkHandler = { _, entry, _ in staged.append(entry) }
        let (w, hv) = host(DiffBody(model: model, embedded: true))
        defer { w.close() }
        try await settle(hv, until: { model.document != nil && !model.isLoading && !model.hunkEntries.isEmpty }, seconds: 10)
        model.expandAll()
        try await settle(hv)
        model.go(to: 1)
        try await settle(hv, seconds: 1)
        let table = try XCTUnwrap(descendants(DiffNSTableView.self, in: hv).first)
        let offset = try XCTUnwrap(table.enclosingScrollView).contentView.bounds.minY
        XCTAssertGreaterThan(offset, 1000)

        let entry = try XCTUnwrap(model.hunkEntries[1])
        try await r.repo.applyHunk(.stage, path: "big.swift", hunk: try XCTUnwrap(entry.hunk))
        let version = model.resultVersion
        model.reload(keepPosition: true)
        try await settle(hv, until: { model.resultVersion > version && !model.isLoading }, seconds: 10)
        try await settle(hv)
        XCTAssertEqual(model.changeCount, 2)
        XCTAssertEqual(table.enclosingScrollView!.contentView.bounds.minY, offset, accuracy: 1)
    }
}
