import SwiftUI
import AppKit

/// Everything the diff table renders, captured on each SwiftUI update.
struct DiffTableSnapshot {
    let document: DiffDocument
    /// `DiffViewModel.resultVersion`: changes whenever `document` or `hunkEntries` were replaced.
    let version: Int
    let mode: DiffViewMode
    let expanded: Set<Int>
    let wrap: Bool
    let horizontalOffset: CGFloat
    var currentChange: Int
    var scrollRequest: Int
    var scrollRestoreToken: Int = 0
    var restoredScrollY: CGFloat? = nil
    let hunkEntries: [Int: HunkEntry]
    var findResult: DiffSearchResult = .empty
    var activeMatch: DiffSearchMatch? = nil
    var rowScrollTarget: DiffViewModel.RowScrollTarget? = nil
    var selectedLines: Set<HunkLineTarget> = []
    var isFilePreview = false
    var showBlame: Bool = false
    var blameDocument: BlameDocument? = nil
    var blameDates: [String: String] = [:]
    var blameTargetSide: DiffPaneSide = .b
    var blameVersion: Int = 0
    var appearance: AppearanceSnapshot = .default

    var layout: DiffLayout { mode == .sideBySide ? document.sideBySide : document.unified }
    var style: DiffRowStyle {
        DiffRowStyle(mode: mode, wrap: wrap, metrics: DiffMetrics(document: document, appearance: appearance),
                     blameWidth: showBlame ? DiffMetrics.blameGutterWidth : 0,
                     blameSide: blameTargetSide)
    }
}

/// Virtualized diff rows. An `NSTableView` recycles a viewport-sized pool of cells that draw with CoreText, so
/// scrolling, panning, resizing and jumping between changes cost O(visible rows) however long the file is.
struct DiffTableView: NSViewRepresentable {
    let snapshot: DiffTableSnapshot
    let model: DiffViewModel

    func makeCoordinator() -> Coordinator { Coordinator(snapshot: snapshot, model: model) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: Coordinator.bottomPadding, right: 0)
        scrollView.contentView.drawsBackground = false

        let table = DiffNSTableView()
        table.style = .plain
        table.headerView = nil
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.gridStyleMask = []
        table.selectionHighlightStyle = .none
        table.focusRingType = .none
        table.allowsColumnResizing = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.setAccessibilityLabel("Diff")
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("DiffColumn"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)

        scrollView.documentView = table
        table.sizeLastColumnToFit()
        context.coordinator.attach(table, scrollView: scrollView)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.apply(snapshot, model: model)
    }

    /// Takes whatever it is offered. Without this SwiftUI asks AppKit for a fitting size on every resize.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    // MARK: Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        static let bottomPadding: CGFloat = 24

        private(set) var snapshot: DiffTableSnapshot
        private(set) var items = DiffItemList()
        private var style: DiffRowStyle
        private var model: DiffViewModel
        private weak var table: DiffNSTableView?
        private weak var scrollView: NSScrollView?
        private var observer: NSObjectProtocol?
        private var boundsObserver: NSObjectProtocol?
        /// Columns the wrapped row heights were computed for.
        private var wrapColumns = 0
        /// A jump to the current change waiting for the view to get a size.
        private var pendingScroll: Bool?
        /// Saved vertical scroll offset waiting for the viewport to get a non-zero height.
        private var pendingSavedScrollY: CGFloat?
        private var lastScrollRestoreToken = 0
        private var isRestoringScroll = false
        private var widthUpdateScheduled = false
        /// Re-measures the off-screen rows once a resize settles.
        private var reheightTask: Task<Void, Never>?
        /// Active text selection inside the diff table (kept out of SwiftUI state so 120 Hz dragging stays in AppKit).
        private(set) var textSelection: DiffTextSelection?
        private var isDraggingSelection = false
        private var isDraggingGutter = false
        private var gutterDragSelectValue = true
        private var contextMenuLineText: String?
        private var contextMenuLineTarget: (hunkIndex: Int, indices: IndexSet)?
        /// Commit SHA currently hovered in the blame gutter (kept in AppKit for 120 Hz zero-SwiftUI hover).
        private var hoveredBlameSHA: String?
        private var blamePopover: NSPopover?

        init(snapshot: DiffTableSnapshot, model: DiffViewModel) {
            self.snapshot = snapshot
            self.style = snapshot.style
            self.model = model
            self.items = DiffItemList(layout: snapshot.layout, expanded: snapshot.expanded)
        }

        func attach(_ table: DiffNSTableView, scrollView: NSScrollView) {
            self.table = table
            self.scrollView = scrollView
            wrapColumns = style.wrapColumns(width: table.bounds.width)
            table.dataSource = self
            table.delegate = self
            table.coordinator = self
            let menu = NSMenu()
            menu.delegate = self
            menu.autoenablesItems = false
            table.menu = menu
            table.reloadData()
            // Restore saved scroll position if one was provided; otherwise jump to the current change.
            lastScrollRestoreToken = snapshot.scrollRestoreToken
            if let savedY = snapshot.restoredScrollY {
                pendingSavedScrollY = savedY
                pendingScroll = nil
            } else {
                pendingScroll = false
            }
            scrollView.contentView.postsFrameChangedNotifications = true
            scrollView.contentView.postsBoundsChangedNotifications = true
            observer = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification, object: scrollView.contentView, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.scheduleSizeUpdate() }
            }
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main
            ) { [weak self, weak table] _ in
                MainActor.assumeIsolated {
                    if let self, !self.isRestoringScroll, let clip = self.scrollView?.contentView {
                        self.model.verticalScrollOffset = max(0, clip.bounds.origin.y)
                    }
                    table?.refreshCursor()
                }
            }
            scheduleSizeUpdate()
        }

        func detach() {
            reheightTask?.cancel()
            blamePopover?.performClose(nil)
            blamePopover = nil
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
            boundsObserver = nil
        }

        func apply(_ new: DiffTableSnapshot, model: DiffViewModel) {
            let old = snapshot
            let modelChanged = model !== self.model
            self.model = model
            snapshot = new
            guard table != nil else { return }

            // SwiftUI can deliver a new document at a version already seen by this table.
            // Row and fold indices must always belong to the exact document being drawn.
            let newDocument = modelChanged || old.document.id != new.document.id || old.version != new.version
            let blameLayoutChanged = old.showBlame != new.showBlame || old.blameTargetSide != new.blameTargetSide
            let appearanceChanged = old.appearance != new.appearance
            if newDocument || old.mode != new.mode || old.wrap != new.wrap || blameLayoutChanged || appearanceChanged {
                style = new.style
            }
            // SnapshotView keys this table by source. Late syntax colours for that
            // file do not change the text or invalidate the user's selection.
            let recoloring = old.isFilePreview && new.isFilePreview && !modelChanged && newDocument
            if (newDocument && !recoloring) || old.mode != new.mode { textSelection = nil }
            if newDocument || old.showBlame != new.showBlame {
                hoveredBlameSHA = nil
                blamePopover?.performClose(nil)
            }

            if old.mode != new.mode {
                rebuildItems()
                reload()
                pendingScroll = false
                scheduleSizeUpdate()
            } else if newDocument {
                // The scroll position stays put (staging a hunk reloads in place). When only colours arrived,
                // the rows are the same and repainting the visible ones is enough.
                let previous = items
                rebuildItems()
                if previous == items, !new.wrap, !modelChanged, !appearanceChanged { refreshVisibleRows() }
                else { reload() }
            } else if old.expanded != new.expanded {
                updateFolds(from: old.expanded)
            } else if old.wrap != new.wrap || (blameLayoutChanged && new.wrap) || appearanceChanged {
                let anchor = topAnchor()
                reload()
                restore(anchor)
            } else if blameLayoutChanged
                        || old.blameVersion != new.blameVersion
                        || old.horizontalOffset != new.horizontalOffset
                        || old.currentChange != new.currentChange
                        || old.findResult != new.findResult
                        || old.activeMatch != new.activeMatch
                        || old.selectedLines != new.selectedLines {
                refreshVisibleRows()
            }

            if new.scrollRestoreToken != lastScrollRestoreToken {
                lastScrollRestoreToken = new.scrollRestoreToken
                if let savedY = new.restoredScrollY {
                    pendingScroll = nil
                    applySavedScroll(savedY)
                }
            } else if old.scrollRequest != new.scrollRequest {
                pendingSavedScrollY = nil
                scrollToCurrentChange(animated: true)
            }
            if old.rowScrollTarget != new.rowScrollTarget, let target = new.rowScrollTarget {
                pendingSavedScrollY = nil
                scrollToRow(target.rowIndex, column: target.column, animated: true)
            }
            table?.refreshCursor()
        }

        private func rebuildItems() {
            items = DiffItemList(layout: snapshot.layout, expanded: snapshot.expanded)
        }

        private func reload() {
            guard let table else { return }
            reheightTask?.cancel()
            wrapColumns = style.wrapColumns(width: table.bounds.width)
            table.reloadData()
        }

        /// Reconfigures the rows that exist; cells whose inputs did not change do not redraw.
        private func refreshVisibleRows() {
            table?.enumerateAvailableRowViews { [weak self] rowView, position in
                guard let self, self.items.items.indices.contains(position) else { return }
                switch rowView.view(atColumn: 0) {
                case let cell as DiffCodeCellView: self.configure(cell, at: position)
                case let cell as DiffFoldCellView: self.configure(cell, at: position)
                default: break
                }
            }
        }

        private func updateFolds(from old: Set<Int>) {
            guard let table else { return }
            let opened = snapshot.expanded.subtracting(old)
            // One fold opened: splice its rows in, which leaves everything above exactly where it is.
            if opened.count == 1, old.isSubset(of: snapshot.expanded), let fold = opened.first,
               let position = items.items.firstIndex(of: .collapsed(fold)) {
                let before = items.count
                rebuildItems()
                let inserted = items.count - before + 1
                table.beginUpdates()
                table.removeRows(at: IndexSet(integer: position), withAnimation: [])
                table.insertRows(at: IndexSet(integersIn: position..<(position + inserted)),
                                 withAnimation: inserted <= 200 ? .effectFade : [])
                table.endUpdates()
            } else {
                let anchor = topAnchor()
                rebuildItems()
                reload()
                restore(anchor)
            }
        }

        // MARK: Data source

        func numberOfRows(in tableView: NSTableView) -> Int { items.count }

        func tableView(_ tableView: NSTableView, heightOfRow position: Int) -> CGFloat {
            guard items.items.indices.contains(position) else { return DiffMetrics.foldHeight }
            return switch items[position] {
            case .collapsed: DiffMetrics.foldHeight
            case .row(let i): style.rowHeight(snapshot.layout.rows[i], wrapColumns: wrapColumns)
            }
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            tableView.makeView(withIdentifier: DiffTableRowView.reuseIdentifier, owner: nil) as? NSTableRowView
                ?? DiffTableRowView()
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row position: Int) -> NSView? {
            guard items.items.indices.contains(position) else { return nil }
            switch items[position] {
            case .collapsed:
                let cell = tableView.makeView(withIdentifier: DiffFoldCellView.reuseIdentifier, owner: nil) as? DiffFoldCellView
                    ?? DiffFoldCellView()
                configure(cell, at: position)
                return cell
            case .row(let i):
                let row = snapshot.layout.rows[i]
                let hasBar = row.indexInBlock == 0 && row.block.flatMap { snapshot.hunkEntries[$0] } != nil
                let identifier = hasBar ? DiffCodeCellView.hunkIdentifier : DiffCodeCellView.reuseIdentifier
                let cell = tableView.makeView(withIdentifier: identifier, owner: nil) as? DiffCodeCellView
                    ?? DiffCodeCellView()
                configure(cell, at: position)
                return cell
            }
        }

        private func configure(_ cell: DiffFoldCellView, at position: Int) {
            guard case .collapsed(let fold) = items[position] else { return }
            let count = snapshot.layout.collapsible[fold].count
            cell.configure(fold: fold, count: count) { [weak self] in
                _ = self?.model.expanded.insert(fold)
            }
        }

        private func configure(_ cell: DiffCodeCellView, at position: Int) {
            guard case .row(let i) = items[position] else { return }
            let row = snapshot.layout.rows[i]
            let block = row.block.map { snapshot.document.blocks[$0] }
            let hunk = row.indexInBlock == 0 ? row.block.flatMap { snapshot.hunkEntries[$0] } : nil
            let rowMatches = snapshot.findResult.matches(forRow: i)
            let active = snapshot.activeMatch.flatMap { $0.rowIndex == i ? $0 : nil }
            let selLeft = textSelection.flatMap { sel -> Range<Int>? in
                guard let left = row.left else { return nil }
                return sel.range(forRow: i, side: .left, textLength: left.text.utf16.count)
            }
            let selRight = textSelection.flatMap { sel -> Range<Int>? in
                guard let right = row.right else { return nil }
                return sel.range(forRow: i, side: .right, textLength: right.text.utf16.count)
            }
            let focused = textSelection != nil ? (table.map { $0.window?.firstResponder === $0 } ?? false) : false
            let lineSelectedLeft: Bool = if row.kind != .unchanged, let left = row.left,
                                            let target = model.lineLookup.byOldLine[left.number] {
                snapshot.selectedLines.contains(target)
            } else { false }
            let lineSelectedRight: Bool = if row.kind != .unchanged, let right = row.right,
                                             let target = model.lineLookup.byNewLine[right.number] {
                snapshot.selectedLines.contains(target)
            } else { false }
            let hunkSelectedCount = hunk?.hunk.map { model.selectedLineIndices(forHunk: $0.index).count } ?? 0
            let blameInfo = blameCellInfo(forRowIndex: i, atPosition: position)
            cell.configure(DiffCodeCellView.Content(row: row, block: block, style: style,
                                                    isCurrent: row.block != nil && row.block == snapshot.currentChange,
                                                    horizontalOffset: snapshot.wrap ? 0 : snapshot.horizontalOffset,
                                                    searchMatches: rowMatches,
                                                    activeMatch: active,
                                                    selectionLeft: selLeft,
                                                    selectionRight: selRight,
                                                    isSelectionFocused: focused,
                                                    isLineSelectedLeft: lineSelectedLeft,
                                                    isLineSelectedRight: lineSelectedRight,
                                                    blameInfo: blameInfo),
                           hunk: hunk, selectedLinesInHunk: hunkSelectedCount, model: model)
        }

        private func blameLineNumber(for row: DiffRow) -> Int? {
            if snapshot.blameTargetSide == .b {
                return row.right?.number
            } else {
                return row.left?.number
            }
        }

        private func blameCellInfo(forRowIndex rowIndex: Int, atPosition position: Int) -> BlameCellInfo? {
            guard snapshot.showBlame, let doc = snapshot.blameDocument else { return nil }
            let row = snapshot.layout.rows[rowIndex]
            guard let lineNo = blameLineNumber(for: row),
                  let blameLine = doc.line(at: lineNo),
                  let commit = doc.commits[blameLine.commitSHA] else { return nil }

            var isGroupStart = true
            if position > 0, case .row(let prevRowIndex) = items[position - 1] {
                let prevRow = snapshot.layout.rows[prevRowIndex]
                if let prevNo = blameLineNumber(for: prevRow),
                   let prevBlame = doc.line(at: prevNo),
                   prevBlame.commitSHA == blameLine.commitSHA {
                    isGroupStart = false
                }
            }

            return BlameCellInfo(
                sha: commit.sha,
                author: commit.compactAuthor,
                dateText: snapshot.blameDates[commit.sha] ?? "",
                ageRatio: doc.ageRatio(for: commit.sha),
                isGroupStart: isGroupStart,
                isUncommitted: commit.isUncommitted,
                isHighlighted: hoveredBlameSHA == commit.sha
            )
        }

        // MARK: Sizing

        /// Width changes arrive during layout; the table is only touched after that pass.
        private func scheduleSizeUpdate() {
            guard !widthUpdateScheduled else { return }
            widthUpdateScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.widthUpdateScheduled = false
                self.sizeDidChange()
            }
        }

        private func sizeDidChange() {
            guard let table, let scrollView, scrollView.contentView.bounds.width > 1 else { return }
            if snapshot.wrap {
                // Rows only change height when a whole column is gained or lost.
                let columns = style.wrapColumns(width: table.bounds.width)
                if columns != wrapColumns {
                    wrapColumns = columns
                    // A drag changes the width every frame: re-measure what is on screen now, the rest once it settles.
                    let visible = table.rows(in: table.visibleRect)
                    let lower = max(0, visible.location - 20), upper = min(items.count, NSMaxRange(visible) + 20)
                    if lower < upper { reheight(IndexSet(integersIn: lower..<upper)) }
                    reheightTask?.cancel()
                    reheightTask = Task { [weak self] in
                        try? await Task.sleep(for: .milliseconds(120))
                        guard !Task.isCancelled, let self else { return }
                        self.reheight(IndexSet(integersIn: 0..<self.items.count))
                    }
                }
            }
            if let savedY = pendingSavedScrollY, scrollView.contentView.bounds.height > 1 {
                pendingSavedScrollY = nil
                applySavedScroll(savedY)
            } else if let animated = pendingScroll, scrollView.contentView.bounds.height > 1 {
                pendingScroll = nil
                scrollToCurrentChange(animated: animated)
            }
        }

        private func applySavedScroll(_ y: CGFloat) {
            guard let table, let scrollView else { return }
            guard scrollView.contentView.bounds.height > 1 else {
                pendingSavedScrollY = y
                return
            }
            let clipView = scrollView.contentView
            let contentHeight = table.frame.height + scrollView.contentInsets.bottom
            let maxY = max(0, contentHeight - clipView.bounds.height)
            let clamped = min(max(0, y), maxY)
            isRestoringScroll = true
            clipView.setBoundsOrigin(NSPoint(x: 0, y: clamped))
            scrollView.reflectScrolledClipView(clipView)
            model.verticalScrollOffset = clamped
            isRestoringScroll = false
        }

        /// Asks for new heights, keeping the line at the top of the viewport where it is.
        private func reheight(_ positions: IndexSet) {
            guard let table else { return }
            let anchor = topAnchor()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                table.noteHeightOfRows(withIndexesChanged: positions)
            }
            restore(anchor)
        }

        // MARK: Scrolling

        private func scrollToCurrentChange(animated: Bool) {
            guard let table, let scrollView, snapshot.document.blocks.indices.contains(snapshot.currentChange) else { return }
            guard scrollView.contentView.bounds.height > 1 else {
                pendingScroll = animated
                return
            }
            let block = snapshot.document.blocks[snapshot.currentChange]
            let first = snapshot.mode == .sideBySide ? block.rows.lowerBound : block.unifiedRows.lowerBound
            guard let position = items.position(ofRow: first), position < table.numberOfRows else { return }
            let rect = table.rect(ofRow: position)
            // The change lands a little under a third of the way down.
            scroll(to: rect.minY + 0.3 * rect.height - 0.3 * scrollView.contentView.bounds.height, animated: animated)
        }

        private func scrollToRow(_ rowIndex: Int, column: Int?, animated: Bool) {
            guard let table, let scrollView else { return }
            guard let position = items.position(ofRow: rowIndex), position < table.numberOfRows else { return }
            let rect = table.rect(ofRow: position)
            scroll(to: rect.minY + 0.5 * rect.height - 0.35 * scrollView.contentView.bounds.height, animated: animated)
            if !snapshot.wrap, let column {
                let geom = DiffRowGeometry(style: style, width: table.bounds.width)
                let codeWidth: CGFloat = style.mode == .sideBySide
                    ? max(1, geom.sideBySideLeftPane.width - style.metrics.gutterWidth - style.metrics.markerWidth)
                    : max(1, table.bounds.width - geom.unifiedGutterEndX)
                let targetX = CGFloat(column) * style.metrics.charWidth
                let visibleLo = model.horizontalOffset
                let visibleHi = model.horizontalOffset + codeWidth - 40
                if targetX < visibleLo || targetX > visibleHi {
                    model.horizontalOffset = max(0, targetX - codeWidth * 0.25)
                }
            }
        }

        // MARK: Text selection & clipboard

        private struct HitText {
            let scope: DiffTextSelection.Scope
            let position: DiffTextPosition
            let cellText: String
        }

        private func hitTestText(at tablePoint: NSPoint, forcedScope: DiffTextSelection.Scope? = nil) -> HitText? {
            guard let table, items.count > 0 else { return nil }
            let clampedY = max(0, min(tablePoint.y, max(0, table.bounds.height - 1)))
            let tableRow = table.row(at: NSPoint(x: max(1, tablePoint.x), y: clampedY))
            guard tableRow >= 0, tableRow < items.count, case .row(let rowIndex) = items[tableRow] else { return nil }
            let row = snapshot.layout.rows[rowIndex]
            let rowRect = table.rect(ofRow: tableRow)
            let localPoint = CGPoint(x: tablePoint.x - rowRect.minX, y: tablePoint.y - rowRect.minY)
            let geom = DiffRowGeometry(style: style, width: rowRect.width)
            let wrapCols = style.wrap ? style.wrapColumns(width: rowRect.width) : nil
            let hOffset: CGFloat = style.wrap ? 0 : snapshot.horizontalOffset

            if style.mode == .sideBySide {
                let side: DiffSearchSide
                if case .sideBySide(let forced) = forcedScope {
                    side = forced
                } else if localPoint.x < geom.sideBySideLeftPane.maxX {
                    side = .left
                } else if localPoint.x >= geom.sideBySideRightPane.minX {
                    side = .right
                } else {
                    return nil
                }
                let paneSide: DiffPaneSide = side == .left ? .a : .b
                let codeMinX = geom.sideBySideCodeMinX(for: paneSide)
                if forcedScope == nil && localPoint.x < codeMinX { return nil }
                guard let cell = side == .left ? row.left : row.right else {
                    if forcedScope != nil {
                        return HitText(scope: .sideBySide(side), position: DiffTextPosition(rowIndex: rowIndex, column: 0), cellText: "")
                    }
                    return nil
                }
                let paneWidth = (side == .left ? geom.sideBySideLeftPane.width : geom.sideBySideRightPane.width)
                let blameW = geom.sideBySideBlameWidth(for: paneSide)
                let codeWidth = max(1, paneWidth - blameW - style.metrics.gutterWidth - style.metrics.markerWidth)
                let col = computeColumn(cell: cell, localPoint: localPoint, codeMinX: codeMinX, top: 0,
                                        codeWidth: codeWidth, wrapCols: wrapCols, hOffset: hOffset)
                return HitText(scope: .sideBySide(side), position: DiffTextPosition(rowIndex: rowIndex, column: col), cellText: cell.text)
            } else {
                let codeMinX = geom.unifiedGutterEndX
                if forcedScope == nil && localPoint.x < codeMinX { return nil }
                guard let cell = row.right ?? row.left else { return nil }
                let codeWidth = max(1, rowRect.width - codeMinX)
                var top: CGFloat = 0
                if let wrapCols {
                    let h = CGFloat(DiffWrap.lineCount(cell.text, width: wrapCols)) * style.metrics.wrapLineHeight + 2
                    top = max(0, floor((rowRect.height - h) / 2))
                }
                let col = computeColumn(cell: cell, localPoint: localPoint, codeMinX: codeMinX, top: top,
                                        codeWidth: codeWidth, wrapCols: wrapCols, hOffset: hOffset)
                return HitText(scope: .unified, position: DiffTextPosition(rowIndex: rowIndex, column: col), cellText: cell.text)
            }
        }

        private func computeColumn(
            cell: DiffCell,
            localPoint: CGPoint,
            codeMinX: CGFloat,
            top: CGFloat,
            codeWidth: CGFloat,
            wrapCols: Int?,
            hOffset: CGFloat
        ) -> Int {
            let window = wrapCols != nil ? nil : DiffTextLayout.window(for: cell.text, offset: hOffset, charWidth: style.metrics.charWidth)
            let layout = DiffTextLayout(cell: cell, wrapColumns: wrapCols, window: window, visibleWidth: codeWidth, metrics: style.metrics)
            if wrapCols != nil {
                return layout.column(at: localPoint, origin: CGPoint(x: codeMinX, y: top + 1), lineHeight: style.metrics.wrapLineHeight)
            }
            return layout.column(at: localPoint, origin: CGPoint(x: codeMinX - hOffset, y: 0), lineHeight: style.metrics.rowHeight)
        }

        private func hitTestGutterLine(at tablePoint: NSPoint, clampY: Bool = true) -> HunkLineTarget? {
            guard model.canSelectLines, let table, items.count > 0 else { return nil }
            let queryY = clampY ? max(0, min(tablePoint.y, max(0, table.bounds.height - 1))) : tablePoint.y
            let tableRow = table.row(at: NSPoint(x: max(1, tablePoint.x), y: queryY))
            guard tableRow >= 0, tableRow < items.count, case .row(let rowIndex) = items[tableRow] else { return nil }
            let row = snapshot.layout.rows[rowIndex]
            guard row.kind != .unchanged else { return nil }
            let rowRect = table.rect(ofRow: tableRow)
            let localX = tablePoint.x - rowRect.minX
            let geom = DiffRowGeometry(style: style, width: rowRect.width)

            if style.mode == .sideBySide {
                if geom.sideBySideGutterRange(for: .a).contains(localX), let left = row.left {
                    return model.lineLookup.byOldLine[left.number]
                }
                if geom.sideBySideGutterRange(for: .b).contains(localX), let right = row.right {
                    return model.lineLookup.byNewLine[right.number]
                }
                return nil
            } else {
                guard localX >= style.blameWidth, localX <= geom.unifiedGutterEndX else { return nil }
                if row.kind == .deleted, let left = row.left {
                    return model.lineLookup.byOldLine[left.number]
                }
                if row.kind == .added, let right = row.right {
                    return model.lineLookup.byNewLine[right.number]
                }
                return nil
            }
        }

        private struct BlameHit {
            let line: BlameLine
            let commit: BlameCommit
            let anchorRect: NSRect
        }

        private func hitTestBlame(at tablePoint: NSPoint) -> BlameHit? {
            guard snapshot.showBlame, style.blameWidth > 0, let doc = snapshot.blameDocument,
                  let table, items.count > 0 else { return nil }
            let tableRow = table.row(at: tablePoint)
            guard tableRow >= 0, tableRow < items.count, case .row(let rowIndex) = items[tableRow] else { return nil }
            let rowRect = table.rect(ofRow: tableRow)
            let localX = tablePoint.x - rowRect.minX
            let geom = DiffRowGeometry(style: style, width: rowRect.width)

            let blameRange: ClosedRange<CGFloat>?
            if style.mode == .sideBySide {
                blameRange = geom.sideBySideBlameRange(for: snapshot.blameTargetSide)
            } else {
                blameRange = geom.unifiedBlameRange
            }
            guard let range = blameRange, range.contains(localX) else { return nil }

            let row = snapshot.layout.rows[rowIndex]
            guard let lineNo = blameLineNumber(for: row),
                  let blameLine = doc.line(at: lineNo),
                  let commit = doc.commits[blameLine.commitSHA] else { return nil }

            let anchor = NSRect(x: rowRect.minX + range.lowerBound,
                                y: rowRect.minY,
                                width: range.upperBound - range.lowerBound,
                                height: rowRect.height)
            return BlameHit(line: blameLine, commit: commit, anchorRect: anchor)
        }

        func updateBlameHover(atWindowPoint windowPoint: NSPoint?) {
            guard snapshot.showBlame, let table else {
                if hoveredBlameSHA != nil {
                    hoveredBlameSHA = nil
                    refreshVisibleRows()
                }
                return
            }
            let nextSHA: String?
            if let windowPoint {
                let point = table.convert(windowPoint, from: nil)
                nextSHA = table.visibleRect.contains(point) ? hitTestBlame(at: point)?.commit.sha : nil
            } else {
                nextSHA = nil
            }
            if nextSHA != hoveredBlameSHA {
                hoveredBlameSHA = nextSHA
                refreshVisibleRows()
            }
        }

        private func showBlamePopover(for hit: BlameHit) {
            guard let table else { return }
            blamePopover?.performClose(nil)
            let pop = NSPopover()
            pop.behavior = .transient
            pop.animates = true
            let repo = model.repo
            let content = BlameCommitPopover(
                commit: hit.commit,
                line: hit.line,
                repo: repo,
                onRevealInGraph: { sha in
                    WorkspaceStore.shared.revealCommit(sha, inRepoPath: repo.url.path)
                },
                onCompareWithPrevious: snapshot.isFilePreview ? nil : { [weak model] sha, filename in
                    guard let model else { return }
                    model.compareWithPrevious(sha: sha, path: filename.isEmpty ? model.sideB.path : filename)
                },
                onBlamePriorCommit: snapshot.isFilePreview ? nil : { [weak model] priorSHA, priorPath in
                    model?.blamePriorCommit(sha: priorSHA, path: priorPath)
                },
                onDismiss: { [weak pop] in
                    pop?.performClose(nil)
                }
            )
            pop.contentViewController = NSHostingController(rootView: content)
            blamePopover = pop
            pop.show(relativeTo: hit.anchorRect, of: table, preferredEdge: .maxX)
        }

        /// Fast O(1) hit-test for the selectable code area (used on 120 Hz mouse movement for cursor updates).
        private func hitTestCodeArea(at tablePoint: NSPoint) -> Bool {
            guard let table, items.count > 0 else { return false }
            let tableRow = table.row(at: tablePoint)
            guard tableRow >= 0, tableRow < items.count, case .row(let rowIndex) = items[tableRow] else { return false }
            let row = snapshot.layout.rows[rowIndex]
            let rowRect = table.rect(ofRow: tableRow)
            let localX = tablePoint.x - rowRect.minX
            let geom = DiffRowGeometry(style: style, width: rowRect.width)

            if style.mode == .sideBySide {
                if localX >= geom.sideBySideCodeMinX(for: .a), localX < geom.sideBySideLeftPane.maxX {
                    return row.left != nil
                }
                if localX >= geom.sideBySideCodeMinX(for: .b), localX <= rowRect.width {
                    return row.right != nil
                }
                return false
            } else {
                guard localX >= geom.unifiedGutterEndX else { return false }
                return (row.right ?? row.left) != nil
            }
        }

        var isDragging: Bool { isDraggingSelection || isDraggingGutter }

        func cursor(atWindowPoint windowPoint: NSPoint) -> NSCursor {
            if isDraggingSelection { return .iBeam }
            if isDraggingGutter { return .pointingHand }
            guard let table else { return .arrow }

            // Never override the overlay scroller with an I-beam.
            if let scrollView, let svSuper = scrollView.superview,
               scrollView.hitTest(svSuper.convert(windowPoint, from: nil)) is NSScroller {
                return .arrow
            }

            let point = table.convert(windowPoint, from: nil)
            guard table.visibleRect.contains(point) else { return .arrow }

            // Subview controls (hunk action bar, fold pill) own their own cursor/hit areas.
            if let superview = table.superview {
                let superPoint = superview.convert(windowPoint, from: nil)
                if let hit = table.hitTest(superPoint) {
                    var current: NSView? = hit
                    while let view = current {
                        if view is RowControlButton { return .pointingHand }
                        if view is HunkActionBarView { return .arrow }
                        if let foldCell = view as? DiffFoldCellView {
                            let foldPoint = foldCell.convert(windowPoint, from: nil)
                            return foldCell.pillFrame.contains(foldPoint) ? .pointingHand : .arrow
                        }
                        current = view.superview
                    }
                }
            }

            if hitTestBlame(at: point) != nil {
                return .pointingHand
            }
            if hitTestGutterLine(at: point, clampY: false) != nil {
                return .pointingHand
            }
            if hitTestCodeArea(at: point) {
                return .iBeam
            }
            return .arrow
        }

        func handleMouseDown(_ event: NSEvent) -> Bool {
            guard let table else { return false }
            let point = table.convert(event.locationInWindow, from: nil)
            // Let subview controls (hunk bar / fold pill) take their own clicks.
            if let superview = table.superview {
                let superPoint = superview.convert(event.locationInWindow, from: nil)
                if let hit = table.hitTest(superPoint),
                   sequence(first: hit, next: \.superview).contains(where: {
                       $0 is RowControlButton || $0 is HunkActionBarView || $0 is DiffFoldCellView
                   }) {
                    return false
                }
            }
            if let blameHit = hitTestBlame(at: point) {
                showBlamePopover(for: blameHit)
                return true
            }
            if let target = hitTestGutterLine(at: point) {
                table.window?.makeFirstResponder(table)
                if event.modifierFlags.contains(.shift) {
                    model.selectLineRange(to: target)
                    isDraggingGutter = false
                } else {
                    gutterDragSelectValue = !model.selectedLines.contains(target)
                    model.setLine(target, selected: gutterDragSelectValue)
                    isDraggingGutter = true
                }
                return true
            }
            guard let hit = hitTestText(at: point) else {
                if textSelection != nil {
                    textSelection = nil
                    refreshVisibleRows()
                }
                return false
            }
            table.window?.makeFirstResponder(table)

            if event.clickCount >= 3 {
                textSelection = DiffTextSelection(
                    scope: hit.scope,
                    anchor: DiffTextPosition(rowIndex: hit.position.rowIndex, column: 0),
                    head: DiffTextPosition(rowIndex: hit.position.rowIndex, column: hit.cellText.utf16.count)
                )
                isDraggingSelection = false
            } else if event.clickCount == 2 {
                let word = DiffTextSelection.wordRange(at: hit.position.column, in: hit.cellText)
                textSelection = DiffTextSelection(
                    scope: hit.scope,
                    anchor: DiffTextPosition(rowIndex: hit.position.rowIndex, column: word.lowerBound),
                    head: DiffTextPosition(rowIndex: hit.position.rowIndex, column: word.upperBound)
                )
                isDraggingSelection = false
            } else if event.modifierFlags.contains(.shift), let existing = textSelection, existing.scope == hit.scope {
                textSelection = DiffTextSelection(scope: existing.scope, anchor: existing.anchor, head: hit.position)
                isDraggingSelection = true
            } else {
                textSelection = DiffTextSelection(scope: hit.scope, anchor: hit.position, head: hit.position)
                isDraggingSelection = true
            }
            refreshVisibleRows()
            return true
        }

        func handleMouseDragged(_ event: NSEvent) -> Bool {
            if isDraggingGutter, let table {
                let point = table.convert(event.locationInWindow, from: nil)
                table.autoscroll(with: event)
                if let blameHit = hitTestBlame(at: point) {
                showBlamePopover(for: blameHit)
                return true
            }
            if let target = hitTestGutterLine(at: point) {
                    model.setLine(target, selected: gutterDragSelectValue)
                }
                return true
            }
            guard isDraggingSelection, let table, var sel = textSelection else { return false }
            let point = table.convert(event.locationInWindow, from: nil)
            table.autoscroll(with: event)
            guard let hit = hitTestText(at: point, forcedScope: sel.scope) else { return true }
            if sel.head != hit.position {
                sel.head = hit.position
                textSelection = sel
                refreshVisibleRows()
            }
            return true
        }

        func handleMouseUp() {
            isDraggingSelection = false
            isDraggingGutter = false
            if textSelection?.isEmpty == true {
                textSelection = nil
                refreshVisibleRows()
            }
        }

        func handleFocusChange() {
            if textSelection != nil { refreshVisibleRows() }
        }

        func copySelection() -> Bool {
            guard let sel = textSelection, !sel.isEmpty else { return false }
            let text = sel.extractText(from: snapshot.layout)
            guard !text.isEmpty else { return false }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            return true
        }

        func selectAllInDiff() {
            let rows = snapshot.layout.rows
            guard !rows.isEmpty else { return }
            let scope: DiffTextSelection.Scope
            if style.mode == .sideBySide {
                if case .sideBySide(let s) = textSelection?.scope {
                    scope = .sideBySide(s)
                } else {
                    scope = .sideBySide(.right)
                }
            } else {
                scope = .unified
            }
            let lastIdx = rows.count - 1
            let lastLen: Int = switch scope {
            case .sideBySide(.left): rows[lastIdx].left?.text.utf16.count ?? 0
            case .sideBySide(.right): rows[lastIdx].right?.text.utf16.count ?? 0
            case .unified: (rows[lastIdx].right ?? rows[lastIdx].left)?.text.utf16.count ?? 0
            }
            textSelection = DiffTextSelection(
                scope: scope,
                anchor: DiffTextPosition(rowIndex: 0, column: 0),
                head: DiffTextPosition(rowIndex: lastIdx, column: lastLen)
            )
            refreshVisibleRows()
        }

        func clearTextSelection() -> Bool {
            var handled = false
            if !model.selectedLines.isEmpty {
                model.clearSelectedLines()
                handled = true
            }
            if textSelection != nil {
                textSelection = nil
                refreshVisibleRows()
                handled = true
            }
            return handled
        }

        /// Computes a single-hunk line selection from either gutter selection or overlapping text selection.
        private func lineSelectionForContextMenu() -> (hunkIndex: Int, indices: IndexSet)? {
            guard model.canSelectLines else { return nil }
            if !model.selectedLines.isEmpty {
                let hunks = Set(model.selectedLines.map(\.hunkIndex))
                if hunks.count == 1, let hi = hunks.first {
                    return (hi, model.selectedLineIndices(forHunk: hi))
                }
            }
            guard let sel = textSelection, !sel.isEmpty else { return nil }
            let rows = snapshot.layout.rows
            let lo = max(0, min(sel.start.rowIndex, rows.count - 1))
            let hi = max(lo, min(sel.end.rowIndex, rows.count - 1))
            var found: [HunkLineTarget] = []
            for r in lo...hi {
                let row = rows[r]
                guard row.kind != .unchanged else { continue }
                switch sel.scope {
                case .sideBySide(.left):
                    if let l = row.left, let t = model.lineLookup.byOldLine[l.number] { found.append(t) }
                case .sideBySide(.right):
                    if let rr = row.right, let t = model.lineLookup.byNewLine[rr.number] { found.append(t) }
                case .unified:
                    if row.kind == .deleted, let l = row.left, let t = model.lineLookup.byOldLine[l.number] { found.append(t) }
                    else if row.kind == .added, let rr = row.right, let t = model.lineLookup.byNewLine[rr.number] { found.append(t) }
                }
            }
            let hunks = Set(found.map(\.hunkIndex))
            guard hunks.count == 1, let hunkIdx = hunks.first else { return nil }
            return (hunkIdx, IndexSet(found.map(\.lineIndex)))
        }

        // MARK: Context menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            contextMenuLineText = nil
            contextMenuLineTarget = nil
            guard let table else { return }

            if let target = lineSelectionForContextMenu() {
                contextMenuLineTarget = target
                let n = target.indices.count
                let unit = n == 1 ? "Line" : "Lines"
                if model.isStagedSource {
                    let item = NSMenuItem(title: "Unstage \(n) Selected \(unit)", action: #selector(menuUnstageLines), keyEquivalent: "")
                    item.target = self
                    menu.addItem(item)
                } else {
                    let stageItem = NSMenuItem(title: "Stage \(n) Selected \(unit)", action: #selector(menuStageLines), keyEquivalent: "")
                    stageItem.target = self
                    menu.addItem(stageItem)
                    let discardItem = NSMenuItem(title: "Discard \(n) Selected \(unit)…", action: #selector(menuDiscardLines), keyEquivalent: "")
                    discardItem.target = self
                    menu.addItem(discardItem)
                }
                menu.addItem(.separator())
            }

            let hasSelection = textSelection.map { !$0.isEmpty } ?? false
            let copyItem = NSMenuItem(title: "Copy", action: #selector(menuCopySelection), keyEquivalent: "c")
            copyItem.target = self
            copyItem.isEnabled = hasSelection
            menu.addItem(copyItem)

            if let window = table.window {
                let pt = table.convert(window.mouseLocationOutsideOfEventStream, from: nil)
                if let hit = hitTestText(at: pt), !hit.cellText.isEmpty {
                    contextMenuLineText = hit.cellText
                    let lineItem = NSMenuItem(title: "Copy Line", action: #selector(menuCopyLine), keyEquivalent: "")
                    lineItem.target = self
                    menu.addItem(lineItem)
                }
            }

            menu.addItem(.separator())
            let pathItem = NSMenuItem(title: "Copy File Path", action: #selector(menuCopyFilePath), keyEquivalent: "")
            pathItem.target = self
            menu.addItem(pathItem)
        }

        @objc private func menuStageLines() {
            guard let target = contextMenuLineTarget else { return }
            model.performLineAction(.stage, hunkIndex: target.hunkIndex, lineIndices: target.indices)
        }

        @objc private func menuUnstageLines() {
            guard let target = contextMenuLineTarget else { return }
            model.performLineAction(.unstage, hunkIndex: target.hunkIndex, lineIndices: target.indices)
        }

        @objc private func menuDiscardLines() {
            guard let target = contextMenuLineTarget else { return }
            model.performLineAction(.discard, hunkIndex: target.hunkIndex, lineIndices: target.indices)
        }

        @objc private func menuCopySelection() { _ = copySelection() }

        @objc private func menuCopyLine() {
            guard let text = contextMenuLineText else { return }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
        }

        @objc private func menuCopyFilePath() {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(model.sideB.path, forType: .string)
        }

        private func scroll(to y: CGFloat, animated: Bool) {
            guard let table, let scrollView, table.numberOfRows > 0 else { return }
            let clip = scrollView.contentView
            let height = table.rect(ofRow: table.numberOfRows - 1).maxY + Self.bottomPadding
            let target = NSPoint(x: 0, y: min(max(0, y), max(0, height - clip.bounds.height)))
            guard abs(target.y - clip.bounds.origin.y) > 0.5 else { return }
            if animated {
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = 0.25
                    context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    clip.animator().setBoundsOrigin(target)
                } completionHandler: { [weak scrollView] in
                    MainActor.assumeIsolated {
                        if let scrollView { scrollView.reflectScrolledClipView(scrollView.contentView) }
                    }
                }
            } else {
                clip.scroll(to: target)
                scrollView.reflectScrolledClipView(clip)
            }
        }

        private struct Anchor {
            let row: Int
            let offset: CGFloat
        }

        /// The source row at the top of the viewport and how far into it the viewport starts.
        private func topAnchor() -> Anchor? {
            guard let table, let scrollView else { return nil }
            let top = scrollView.contentView.bounds.minY
            let position = table.row(at: NSPoint(x: 1, y: max(0, top) + 0.5))
            guard position >= 0, position < items.count else { return nil }
            return Anchor(row: items.rows(of: items[position]).lowerBound, offset: top - table.rect(ofRow: position).minY)
        }

        private func restore(_ anchor: Anchor?) {
            guard let table, let anchor, let position = items.position(ofRow: anchor.row),
                  position < table.numberOfRows else { return }
            let rect = table.rect(ofRow: position)
            scroll(to: rect.minY + min(anchor.offset, rect.height), animated: false)
        }
    }
}

// MARK: - AppKit views

final class DiffNSTableView: NSTableView {
    weak var coordinator: DiffTableView.Coordinator?
    private var cursorTrackingArea: NSTrackingArea?

    override var isOpaque: Bool { false }
    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let cursorTrackingArea { removeTrackingArea(cursorTrackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .cursorUpdate, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        cursorTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        coordinator?.updateBlameHover(atWindowPoint: event.locationInWindow)
        applyCursor(atWindowPoint: event.locationInWindow)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        coordinator?.updateBlameHover(atWindowPoint: event.locationInWindow)
        applyCursor(atWindowPoint: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        coordinator?.updateBlameHover(atWindowPoint: nil)
        if coordinator?.isDragging != true {
            NSCursor.arrow.set()
        }
    }

    override func cursorUpdate(with event: NSEvent) {
        applyCursor(atWindowPoint: event.locationInWindow)
    }

    /// Re-evaluates the cursor after content scrolls or updates under a still pointer.
    func refreshCursor() {
        guard let window, window.isKeyWindow else { return }
        let windowPoint = window.mouseLocationOutsideOfEventStream
        let point = convert(windowPoint, from: nil)
        guard visibleRect.contains(point) else { return }
        applyCursor(atWindowPoint: windowPoint)
    }

    private func applyCursor(atWindowPoint windowPoint: NSPoint) {
        let cursor = coordinator?.cursor(atWindowPoint: windowPoint) ?? .arrow
        cursor.set()
    }

    /// Lets the AppKit buttons inside rows (hunk actions, folds) take clicks directly.
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool { true }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        coordinator?.handleFocusChange()
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        coordinator?.handleFocusChange()
        return ok
    }

    override func mouseDown(with event: NSEvent) {
        if coordinator?.handleMouseDown(event) == true {
            applyCursor(atWindowPoint: event.locationInWindow)
            return
        }
        super.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) {
        if coordinator?.handleMouseDragged(event) == true {
            applyCursor(atWindowPoint: event.locationInWindow)
            return
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        coordinator?.handleMouseUp()
        applyCursor(atWindowPoint: event.locationInWindow)
        super.mouseUp(with: event)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53, coordinator?.clearTextSelection() == true { return }
        super.keyDown(with: event)
    }

    @objc func copy(_ sender: Any?) {
        if coordinator?.copySelection() != true {
            NSSound.beep()
        }
    }

    override func selectAll(_ sender: Any?) {
        coordinator?.selectAllInDiff()
    }

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(copy(_:)) {
            return coordinator?.textSelection.map { !$0.isEmpty } ?? false
        }
        if item.action == #selector(selectAll(_:)) {
            return (coordinator?.snapshot.layout.rows.isEmpty == false)
        }
        return super.validateUserInterfaceItem(item)
    }
}

final class DiffTableRowView: NSTableRowView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("DiffRowView")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseIdentifier
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isOpaque: Bool { false }
    override func drawBackground(in dirtyRect: NSRect) {}
    override func drawSelection(in dirtyRect: NSRect) {}
    override func drawSeparator(in dirtyRect: NSRect) {}
}

/// One recycled line of code, drawn with CoreText. Hunk rows reuse a separate pool so ordinary cells never accumulate glass controls.
final class DiffCodeCellView: NSView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("DiffCodeCell")
    static let hunkIdentifier = NSUserInterfaceItemIdentifier("DiffHunkCell")

    struct Content: Equatable {
        var row: DiffRow
        var block: DiffBlock?
        var style: DiffRowStyle
        var isCurrent: Bool
        var horizontalOffset: CGFloat
        var searchMatches: [DiffSearchMatch] = []
        var activeMatch: DiffSearchMatch? = nil
        var selectionLeft: Range<Int>? = nil
        var selectionRight: Range<Int>? = nil
        var isSelectionFocused: Bool = true
        var isLineSelectedLeft: Bool = false
        var isLineSelectedRight: Bool = false
        var blameInfo: BlameCellInfo? = nil
    }

    private(set) var content: Content?
    private let cache = DiffRowRenderer.TextCache()
    private var hunkBar: HunkActionBarView?
    private(set) var hunk: HunkEntry?
    private weak var hunkModel: DiffViewModel?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseIdentifier
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    func configure(_ content: Content, hunk: HunkEntry?, selectedLinesInHunk: Int = 0, model: DiffViewModel) {
        if self.content != content {
            if self.content?.row != content.row || self.content?.style != content.style { cache.removeAll() }
            self.content = content
            needsDisplay = true
        }
        if let hunk {
            identifier = Self.hunkIdentifier
            let bar = hunkBar ?? {
                let bar = HunkActionBarView()
                bar.perform = { [weak self] action in
                    guard let self, let hunk = self.hunk else { return }
                    self.hunkModel?.performHunk(action, hunk)
                }
                addSubview(bar)
                hunkBar = bar
                return bar
            }()
            let kind = HunkActionBarView.Kind(entry: hunk, stagedSource: model.isStagedSource, selectedLines: selectedLinesInHunk)
            if bar.kind != kind || bar.isHidden { needsLayout = true }
            bar.configure(kind)
            bar.isHidden = false
            hunkModel = model
            self.hunk = hunk
        } else {
            // A visible row can change kind when the diff snapshot changes in place.
            if let hunkBar {
                hunkBar.removeFromSuperview()
                self.hunkBar = nil
                identifier = Self.reuseIdentifier
            }
            hunkModel = nil
            self.hunk = nil
        }
    }

    override func layout() {
        super.layout()
        guard let hunkBar, !hunkBar.isHidden, let kind = hunkBar.kind else { return }
        let size = HunkActionBarView.size(for: kind)
        hunkBar.frame = CGRect(x: max(0, bounds.width - size.width - Spacing.huge), y: 1, width: size.width, height: size.height)
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed {
            needsLayout = true
            needsDisplay = true
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        cache.removeAll()        // the text colours are baked into the CoreText lines
        needsDisplay = true
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let content, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.clip(to: bounds)
        DiffRowRenderer(row: content.row, block: content.block, style: content.style, isCurrent: content.isCurrent,
                        horizontalOffset: content.horizontalOffset,
                        searchMatches: content.searchMatches,
                        activeMatch: content.activeMatch,
                        selectionLeft: content.selectionLeft,
                        selectionRight: content.selectionRight,
                        isSelectionFocused: content.isSelectionFocused,
                        isLineSelectedLeft: content.isLineSelectedLeft,
                        isLineSelectedRight: content.isLineSelectedRight,
                        blameInfo: content.blameInfo)
            .draw(in: bounds, cache: cache, ctx: ctx)
        ctx.restoreGState()
    }

    // MARK: Accessibility

    private var showsHunk: Bool { hunkBar?.isHidden == false }

    override func isAccessibilityElement() -> Bool { !showsHunk }
    override func accessibilityRole() -> NSAccessibility.Role? { showsHunk ? .group : .staticText }
    override func accessibilityValue() -> Any? { accessibilityText }
    override func accessibilityLabel() -> String? { accessibilityText }

    private var accessibilityText: String? {
        guard let row = content?.row else { return nil }
        var parts: [String] = []
        if let left = row.left, row.kind != .unchanged {
            parts.append("\(row.kind == .modified ? "Old" : "Removed") line \(left.number): \(left.text)")
        }
        if let right = row.right {
            let label = switch row.kind {
            case .unchanged: "Line"
            case .modified: "New line"
            case .added, .deleted: "Added line"
            }
            parts.append("\(label) \(right.number): \(right.text)")
        }
        return parts.joined(separator: ". ")
    }
}
