import SwiftUI
import AppKit
import CoreText

// MARK: - Virtualization models

struct ColumnLayout: Equatable, Sendable {
    var showGraph: Bool
    var graphWidth: CGFloat
    var showDate: Bool
    var showAuthor: Bool
}

struct UncommittedRowInfo: Equatable, Sendable {
    let count: Int
    let headLane: Int
    let colorIndex: Int
    let connectsToHead: Bool
}

struct ScrollRequest: Equatable, Sendable {
    let id: String
    var centered = true
    let token = UUID()
}

/// Cached projection of `HistoryModel` + search query.
/// Rebuilds only when `historyVersion` or the normalized search query changes (never on selection, hover, or status
/// updates), reuses `history.rows` / `history.indexByID` directly with zero copies when not searching, and narrows
/// incrementally when the user types forward.
struct CommitGraphProjection: Sendable {
    private(set) var historyVersion: Int = -1
    private(set) var query: String = ""
    private(set) var isServerResult: Bool = false
    private(set) var serverVersion: Int = -1
    private(set) var commits: [CommitRowModel] = []
    private(set) var indexByID: [String: Int] = [:]
    private(set) var commitsVersion: Int = 0

    var isSearching: Bool { isServerResult || !query.isEmpty }

    mutating func updateServerResults(history: HistoryModel, serverVersion: Int) {
        if isServerResult && self.serverVersion == serverVersion {
            return
        }
        self.isServerResult = true
        self.serverVersion = serverVersion
        self.historyVersion = -1
        self.query = ""
        self.commits = history.rows
        self.indexByID = history.indexByID
        self.commitsVersion &+= 1
    }

    mutating func update(history: HistoryModel, historyVersion: Int, rawSearchText: String) {
        let normalized = rawSearchText.trimmingCharacters(in: .whitespaces).lowercased()
        if !isServerResult && self.historyVersion == historyVersion && self.query == normalized {
            return
        }

        let sameHistory = !isServerResult && self.historyVersion == historyVersion
        let previousQuery = self.query
        let previousCommits = self.commits

        self.isServerResult = false
        self.serverVersion = -1
        self.historyVersion = historyVersion
        self.query = normalized

        if normalized.isEmpty {
            commits = history.rows
            indexByID = history.indexByID
        } else {
            let source = (sameHistory && !previousQuery.isEmpty && normalized.hasPrefix(previousQuery))
                ? previousCommits
                : history.rows
            var filtered: [CommitRowModel] = []
            filtered.reserveCapacity(min(source.count, 256))
            var index: [String: Int] = [:]
            index.reserveCapacity(min(source.count, 256))
            for row in source where row.searchKey.contains(normalized) {
                index[row.id] = filtered.count
                filtered.append(row)
            }
            commits = filtered
            indexByID = index
        }
        commitsVersion &+= 1
    }
}

/// Immutable snapshot handed to the virtualized AppKit table view on each update.
struct CommitGraphTableSnapshot {
    let repoID: ObjectIdentifier?
    let scrollOffset: ScrollOffsetBox?
    let commits: [CommitRowModel]
    let commitsVersion: Int
    let indexByID: [String: Int]
    let uncommitted: UncommittedRowInfo?
    let columns: ColumnLayout
    let selectedCommitID: String?
    let secondarySelectedCommitID: String?
    let showsBottomPanel: Bool
    let filesViewMode: CommitFilesViewMode
    let headSHA: String?
    let scrollRequest: ScrollRequest?
    let focusListToken: Int

    init(
        repoID: ObjectIdentifier? = nil,
        scrollOffset: ScrollOffsetBox? = nil,
        commits: [CommitRowModel],
        commitsVersion: Int,
        indexByID: [String: Int],
        uncommitted: UncommittedRowInfo?,
        columns: ColumnLayout,
        selectedCommitID: String?,
        secondarySelectedCommitID: String? = nil,
        showsBottomPanel: Bool = false,
        filesViewMode: CommitFilesViewMode = .tree,
        headSHA: String?,
        scrollRequest: ScrollRequest?,
        focusListToken: Int
    ) {
        self.repoID = repoID
        self.scrollOffset = scrollOffset
        self.commits = commits
        self.commitsVersion = commitsVersion
        self.indexByID = indexByID
        self.uncommitted = uncommitted
        self.columns = columns
        self.selectedCommitID = selectedCommitID
        self.secondarySelectedCommitID = secondarySelectedCommitID
        self.showsBottomPanel = showsBottomPanel
        self.filesViewMode = filesViewMode
        self.headSHA = headSHA
        self.scrollRequest = scrollRequest
        self.focusListToken = focusListToken
    }

    var hasUncommitted: Bool { uncommitted != nil }

    var bottomCommit: CommitRowModel? {
        guard showsBottomPanel, let selectedCommitID, let index = indexByID[selectedCommitID],
              commits.indices.contains(index) else { return nil }
        return commits[index]
    }

    var totalRowCount: Int {
        commits.count + (hasUncommitted ? 1 : 0)
    }

    func tableRow(forCommitID id: String) -> Int? {
        guard let idx = indexByID[id] else { return nil }
        return idx + (hasUncommitted ? 1 : 0)
    }

    func commit(atTableRow row: Int) -> CommitRowModel? {
        let idx = row - (hasUncommitted ? 1 : 0)
        guard idx >= 0, idx < commits.count else { return nil }
        return commits[idx]
    }
}

enum BranchBadgeAction {
    case checkout, worktree, merge, rebase, compare, rename, push, delete
}

struct CommitGraphTableActions {
    let onSelectUncommitted: () -> Void
    let onClickCommit: (String) -> Void
    let onCommandClickCommit: (String) -> Void
    let onMoveSelection: (String) -> Void
    let onToggleInspectorOrSelectFirst: () -> Void
    let onEscape: () -> Bool
    let onCheckoutDetached: (Commit) -> Void
    let onCheckoutBadge: (RefBadge, Commit) -> Void
    let onBranchBadgeAction: (BranchBadgeAction, GitRef) -> Void
    let onCreateBranch: (String) -> Void
    let onCreateTag: (String) -> Void
    let onCherryPick: (Commit) -> Void
    let onRevert: (Commit) -> Void
    let onReset: (Commit, String) -> Void
    let onHardReset: (Commit) -> Void
    let onUndoLastCommit: () -> Void
    let onInteractiveRebase: (Commit) -> Void
    let onRewordCommit: (Commit) -> Void
    let onSquashCommit: (Commit) -> Void
    let onDropCommit: (Commit) -> Void
    let onRebaseOnto: (Commit) -> Void
    /// `true` copies `git format-patch` output, `false` a bare diff.
    let onCopyPatch: (Commit, Bool) -> Void
    let onSavePatch: (Commit) -> Void
    let onSavePatchSeries: (Commit) -> Void
    let onCompareTwoCommits: (String, String) -> Void
    let onCompareWithHead: (Commit) -> Void
    let onCompareWithWorkingTree: (Commit) -> Void
    let onCopy: (String) -> Void
    let onCloseBottomPanel: () -> Void
    let onSelectParent: (String) -> Void
    let browser: CommitBrowser?
    let onToggleFilesViewMode: () -> Void
    let cachedCommitFiles: (String) -> [CommitFile]?
    let loadCommitFiles: (String) async throws -> [CommitFile]
    /// The repository state a drag is judged against; nil turns drag and drop off.
    let dropContext: () -> GraphDropContext?
    let dropFacts: (GraphDragItem, GraphDropTarget) async -> GraphDropFacts
    let onDropAction: (GraphDropAction) -> Void

    init(
        onSelectUncommitted: @escaping () -> Void,
        onClickCommit: @escaping (String) -> Void,
        onCommandClickCommit: @escaping (String) -> Void = { _ in },
        onMoveSelection: @escaping (String) -> Void,
        onToggleInspectorOrSelectFirst: @escaping () -> Void,
        onEscape: @escaping () -> Bool,
        onCheckoutDetached: @escaping (Commit) -> Void,
        onCheckoutBadge: @escaping (RefBadge, Commit) -> Void,
        onBranchBadgeAction: @escaping (BranchBadgeAction, GitRef) -> Void = { _, _ in },
        onCreateBranch: @escaping (String) -> Void,
        onCreateTag: @escaping (String) -> Void,
        onCherryPick: @escaping (Commit) -> Void,
        onRevert: @escaping (Commit) -> Void,
        onReset: @escaping (Commit, String) -> Void,
        onHardReset: @escaping (Commit) -> Void,
        onUndoLastCommit: @escaping () -> Void,
        onInteractiveRebase: @escaping (Commit) -> Void = { _ in },
        onRewordCommit: @escaping (Commit) -> Void = { _ in },
        onSquashCommit: @escaping (Commit) -> Void = { _ in },
        onDropCommit: @escaping (Commit) -> Void = { _ in },
        onRebaseOnto: @escaping (Commit) -> Void = { _ in },
        onCopyPatch: @escaping (Commit, Bool) -> Void = { _, _ in },
        onSavePatch: @escaping (Commit) -> Void = { _ in },
        onSavePatchSeries: @escaping (Commit) -> Void = { _ in },
        onCompareTwoCommits: @escaping (String, String) -> Void = { _, _ in },
        onCompareWithHead: @escaping (Commit) -> Void = { _ in },
        onCompareWithWorkingTree: @escaping (Commit) -> Void = { _ in },
        onCopy: @escaping (String) -> Void,
        onCloseBottomPanel: @escaping () -> Void = {},
        onSelectParent: @escaping (String) -> Void = { _ in },
        browser: CommitBrowser? = nil,
        onToggleFilesViewMode: @escaping () -> Void = {},
        cachedCommitFiles: @escaping (String) -> [CommitFile]? = { _ in nil },
        loadCommitFiles: @escaping (String) async throws -> [CommitFile] = { _ in [] },
        dropContext: @escaping () -> GraphDropContext? = { nil },
        dropFacts: @escaping (GraphDragItem, GraphDropTarget) async -> GraphDropFacts = { _, _ in .unknown },
        onDropAction: @escaping (GraphDropAction) -> Void = { _ in }
    ) {
        self.dropContext = dropContext
        self.dropFacts = dropFacts
        self.onDropAction = onDropAction
        self.onSelectUncommitted = onSelectUncommitted
        self.onClickCommit = onClickCommit
        self.onCommandClickCommit = onCommandClickCommit
        self.onMoveSelection = onMoveSelection
        self.onToggleInspectorOrSelectFirst = onToggleInspectorOrSelectFirst
        self.onEscape = onEscape
        self.onCheckoutDetached = onCheckoutDetached
        self.onCheckoutBadge = onCheckoutBadge
        self.onBranchBadgeAction = onBranchBadgeAction
        self.onCreateBranch = onCreateBranch
        self.onCreateTag = onCreateTag
        self.onCherryPick = onCherryPick
        self.onRevert = onRevert
        self.onReset = onReset
        self.onHardReset = onHardReset
        self.onUndoLastCommit = onUndoLastCommit
        self.onInteractiveRebase = onInteractiveRebase
        self.onRewordCommit = onRewordCommit
        self.onSquashCommit = onSquashCommit
        self.onDropCommit = onDropCommit
        self.onRebaseOnto = onRebaseOnto
        self.onCopyPatch = onCopyPatch
        self.onSavePatch = onSavePatch
        self.onSavePatchSeries = onSavePatchSeries
        self.onCompareTwoCommits = onCompareTwoCommits
        self.onCompareWithHead = onCompareWithHead
        self.onCompareWithWorkingTree = onCompareWithWorkingTree
        self.onCopy = onCopy
        self.onCloseBottomPanel = onCloseBottomPanel
        self.onSelectParent = onSelectParent
        self.browser = browser
        self.onToggleFilesViewMode = onToggleFilesViewMode
        self.cachedCommitFiles = cachedCommitFiles
        self.loadCommitFiles = loadCommitFiles
    }
}

// MARK: - SwiftUI Bridge

/// The panel is a sibling of the scroll view. Changing selection never resizes a row.
final class CommitHistoryContainer: NSSplitView, NSSplitViewDelegate {
    let scrollView = NSScrollView()
    private let upperPane = NSView()
    private var previewHost: NSHostingView<CommitPreviewPane>?
    private(set) var panel: BottomCommitDetailView?
    private static let heightKey = "graph.commitDetails.bottomHeight"
    private let defaults: UserDefaults
    private var preferredHeight: CGFloat

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let saved = defaults.double(forKey: Self.heightKey)
        preferredHeight = saved > 0 ? saved : GraphMetrics.bottomPanelHeight
        super.init(frame: .zero)
        isVertical = false
        dividerStyle = .thin
        delegate = self
        addSubview(upperPane)
        scrollView.autoresizingMask = [.width, .height]
        upperPane.addSubview(scrollView)
    }

    // Keep the table mounted so returning from a preview preserves selection and scroll position.
    func showPreview(_ request: DiffWindowRequest?, browser: CommitBrowser?) {
        guard let request, let browser, panel != nil else {
            guard let previewHost else { return }
            previewHost.removeFromSuperview()
            self.previewHost = nil
            scrollView.isHidden = false
            return
        }
        let pane = CommitPreviewPane(store: browser.store, request: request)
        if let previewHost {
            if previewHost.rootView.request != request || previewHost.rootView.store !== browser.store {
                previewHost.rootView = pane
            }
            return
        }
        let host = NSHostingView(rootView: pane)
        host.sizingOptions = []
        host.frame = upperPane.bounds
        host.autoresizingMask = [.width, .height]
        scrollView.isHidden = true
        upperPane.addSubview(host)
        previewHost = host
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func setPanelVisible(_ visible: Bool) {
        guard visible != (panel != nil) else { return }
        if visible {
            let view = BottomCommitDetailView()
            panel = view
            addSubview(view)
        } else {
            showPreview(nil, browser: nil)
            panel?.removeFromSuperview()
            panel = nil
        }
        layoutPanes()
    }

    // Keep room for both panes, even when the window is shorter than their usual minimums.
    private var availableHeight: CGFloat { max(0, bounds.height - dividerThickness) }
    private var minimumHistory: CGFloat { min(5 * GraphMetrics.rowHeight, floor(availableHeight / 2)) }
    private var minimumPanel: CGFloat { min(150, floor(availableHeight / 2)) }

    func splitView(_ splitView: NSSplitView, constrainMinCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        minimumHistory
    }

    func splitView(_ splitView: NSSplitView, constrainMaxCoordinate proposed: CGFloat, ofSubviewAt index: Int) -> CGFloat {
        availableHeight - minimumPanel
    }

    func splitView(_ splitView: NSSplitView, resizeSubviewsWithOldSize oldSize: NSSize) {
        layoutPanes()
    }

    private var panelHeight: CGFloat {
        min(max(preferredHeight, minimumPanel), availableHeight - minimumHistory)
    }

    private func layoutPanes() {
        guard let panel else {
            upperPane.frame = bounds
            return
        }
        let height = panelHeight
        let historyHeight = availableHeight - height
        upperPane.frame = CGRect(x: 0, y: 0, width: bounds.width, height: historyHeight)
        panel.frame = CGRect(x: 0, y: historyHeight + dividerThickness, width: bounds.width, height: height)
    }

    func splitViewDidResizeSubviews(_ notification: Notification) {
        // A temporary clamp during a window resize must not overwrite the user's choice.
        guard let panel, panel.frame.height > 0,
              abs(scrollView.frame.height + panel.frame.height - availableHeight) < 0.5,
              abs(panel.frame.height - panelHeight) > 0.5
        else { return }
        preferredHeight = panel.frame.height
        defaults.set(Double(preferredHeight), forKey: Self.heightKey)
    }
}

/// Virtualized AppKit table view for the commit graph.
/// Recycles a small fixed pool of `CommitGraphCellView` instances (sized to the visible viewport) and renders each
/// row directly with CoreGraphics, so scrolling, selection, hover and resizing stay O(visible) regardless of history size.
struct CommitGraphTableView: NSViewRepresentable {
    let snapshot: CommitGraphTableSnapshot
    let actions: CommitGraphTableActions
    var preview: DiffWindowRequest?

    func makeCoordinator() -> Coordinator {
        Coordinator(snapshot: snapshot, actions: actions)
    }

    func makeNSView(context: Context) -> CommitHistoryContainer {
        let container = CommitHistoryContainer()
        let scrollView = container.scrollView
        scrollView.drawsBackground = false
        scrollView.backgroundColor = .clear
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 12, right: 0)
        scrollView.contentView.drawsBackground = false
        scrollView.contentView.postsBoundsChangedNotifications = true

        let tableView = GraphTableView()
        tableView.style = .plain
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.intercellSpacing = .zero
        tableView.rowHeight = GraphMetrics.rowHeight
        tableView.selectionHighlightStyle = .none
        tableView.gridStyleMask = []
        tableView.focusRingType = .none
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        let column = NSTableColumn(identifier: CommitGraphCellView.columnIdentifier)
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        let coordinator = context.coordinator
        coordinator.attach(container: container, tableView: tableView)
        tableView.dataSource = coordinator
        tableView.delegate = coordinator
        tableView.onRowClick = { [weak coordinator] row, point, width, clickCount in
            coordinator?.handleRowClick(row, at: point, rowWidth: width, clickCount: clickCount, isCommand: false)
        }
        tableView.onCommandRowClick = { [weak coordinator] row, point, width, clickCount in
            coordinator?.handleRowClick(row, at: point, rowWidth: width, clickCount: clickCount, isCommand: true)
        }
        tableView.onArrowMove = { [weak coordinator] delta, isRepeat in coordinator?.handleArrowMove(delta, isRepeat: isRepeat) }
        tableView.onArrowEnd = { [weak coordinator] in coordinator?.flushLocalSelection() }
        tableView.onReturnOrSpace = { [weak coordinator] in
            coordinator?.flushLocalSelection()
            coordinator?.actions.onToggleInspectorOrSelectFirst()
        }
        tableView.onEscape = { [weak coordinator] in
            coordinator?.flushLocalSelection()
            return coordinator?.actions.onEscape() ?? false
        }
        tableView.onBuildContextMenu = { [weak coordinator] row, point, width in
            coordinator?.buildContextMenu(forTableRow: row, at: point, rowWidth: width)
        }
        coordinator.drag.table = tableView
        tableView.registerForDraggedTypes([.graphObject])
        tableView.onBeginDrag = { [weak coordinator] row, point, width in
            guard let coordinator else { return nil }
            return coordinator.drag.begin(row: row, point: point, rowWidth: width,
                                          snapshot: coordinator.snapshot, actions: coordinator.actions)
        }
        tableView.onDragEntered = { [weak coordinator] in
            guard let coordinator else { return }
            coordinator.drag.enter(actions: coordinator.actions)
        }
        tableView.onDragExited = { [weak coordinator] in coordinator?.drag.exit() }
        tableView.onDragUpdate = { [weak coordinator] payload, row, point, width in
            guard let coordinator else { return nil }
            return coordinator.drag.update(payload: payload, row: row, point: point, rowWidth: width,
                                           snapshot: coordinator.snapshot, actions: coordinator.actions)
        }
        tableView.onPerformDrop = { [weak coordinator] payload, target, point in
            guard let coordinator else { return }
            coordinator.drag.perform(payload: payload, target: target, at: point, actions: coordinator.actions)
        }
        tableView.onToolTip = { [weak coordinator] row, point, width in
            coordinator?.toolTip(forTableRow: row, at: point, rowWidth: width) ?? ""
        }

        scrollView.documentView = tableView
        coordinator.updateBottomPanel()
        tableView.reloadData()

        if let req = snapshot.scrollRequest {
            coordinator.handleScrollRequest(req)
        } else {
            coordinator.restoreSavedScrollOffset()
        }
        return container
    }

    func updateNSView(_ container: CommitHistoryContainer, context: Context) {
        context.coordinator.apply(snapshot: snapshot, actions: actions, preview: preview)
    }

    static func dismantleNSView(_ nsView: CommitHistoryContainer, coordinator: Coordinator) {
        coordinator.detach()
    }

    // MARK: Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        private(set) var snapshot: CommitGraphTableSnapshot
        var actions: CommitGraphTableActions
        let drag = GraphDragController()

        private weak var container: CommitHistoryContainer?
        private var scrollView: NSScrollView? { container?.scrollView }
        private weak var tableView: GraphTableView?
        private var boundsObserver: NSObjectProtocol?
        private var lastScrollToken: UUID?
        private var lastFocusListToken: Int
        private var pendingScrollRequest: ScrollRequest?
        private var pendingSavedScrollRestore = false
        private var isRestoringScroll = false
        private var menuActions: [Int: () -> Void] = [:]
        private var panelFilesCommitID: String?
        private var panelFilesState: CommitPanelFilesState = .loading
        private var panelFilesTask: Task<Void, Never>?

        // Keyboard skimming. Arrow keys move the highlight here, in AppKit, at once; the store (and with it every
        // SwiftUI view that depends on the selection) is told once the keys pause or are released. Pushing each step
        // through SwiftUI cost a full view-graph update per key repeat.
        /// Selection shown ahead of the store while the user is skimming.
        private var localSelectionID: String?
        /// Ids already handed to the store whose snapshot has not arrived yet. A late snapshot for one of them is stale.
        private var flushedSelectionIDs: Set<String> = []
        private var pendingFlush: Timer?
        /// Selection currently drawn as selected, to diff against when it changes.
        private var drawnSelection: Set<String> = []
        /// Quiet time after a single key press before the store follows.
        private static let tapCommitDelay: TimeInterval = 0.08
        /// While a key is held (auto-repeat) the store follows when the key is released. This is only the fallback for
        /// a release that is never seen (focus moved away mid-hold). A delay tied to the repeat interval would hand
        /// every step over as soon as one repeat ran late.
        private static let heldCommitFallback: TimeInterval = 0.6

        init(snapshot: CommitGraphTableSnapshot, actions: CommitGraphTableActions) {
            self.snapshot = snapshot
            self.actions = actions
            self.lastFocusListToken = snapshot.focusListToken
        }

        deinit {
            panelFilesTask?.cancel()
            pendingFlush?.invalidate()
        }

        func attach(container: CommitHistoryContainer, tableView: GraphTableView) {
            self.container = container
            let scrollView = container.scrollView
            self.tableView = tableView
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    guard let self else { return }
                    if !self.isRestoringScroll, let clip = self.scrollView?.contentView {
                        self.snapshot.scrollOffset?.y = max(0, clip.bounds.origin.y)
                    }
                    self.tableView?.refreshHoverFromMouseLocation()
                    self.flushPendingScrollIfReady()
                }
            }
        }

        func detach() {
            panelFilesTask?.cancel()
            panelFilesTask = nil
            pendingFlush?.invalidate()
            pendingFlush = nil
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
                self.boundsObserver = nil
            }
        }

        func apply(snapshot newSnapshot: CommitGraphTableSnapshot, actions newActions: CommitGraphTableActions,
                   preview: DiffWindowRequest? = nil) {
            let old = self.snapshot
            let repoChanged = old.repoID != newSnapshot.repoID
            if repoChanged, let clip = scrollView?.contentView, !isRestoringScroll {
                old.scrollOffset?.y = max(0, clip.bounds.origin.y)
            }
            self.snapshot = newSnapshot
            self.actions = newActions
            if repoChanged {
                menuActions.removeAll(keepingCapacity: true)
                tableView?.clearContextMenuRow()
                localSelectionID = nil
                flushedSelectionIDs.removeAll()
                pendingFlush?.invalidate()
                pendingFlush = nil
                pendingScrollRequest = nil
                panelFilesTask?.cancel()
                panelFilesTask = nil
                panelFilesCommitID = nil
                lastFocusListToken = newSnapshot.focusListToken
                lastScrollToken = newSnapshot.scrollRequest?.token
            }
            reconcileLocalSelection(with: newSnapshot)

            guard let tableView else { return }

            let structureChanged = repoChanged
                || old.commitsVersion != newSnapshot.commitsVersion
                || old.hasUncommitted != newSnapshot.hasUncommitted

            let openingPanel = container?.panel == nil && newSnapshot.bottomCommit != nil
            updateBottomPanel()
            container?.showPreview(preview, browser: actions.browser)

            if structureChanged {
                tableView.reloadData()
                drawnSelection = desiredSelection()
                if repoChanged {
                    restoreSavedScrollOffset()
                }
                tableView.refreshHoverFromMouseLocation()
            } else {
                // O(1) incremental updates without rebuilding the table.
                if old.uncommitted != newSnapshot.uncommitted, let info = newSnapshot.uncommitted {
                    if let cell = cellView(at: 0) {
                        cell.configureUncommitted(info, columns: newSnapshot.columns, isHovered: tableView.isRowHighlighted(0))
                    }
                }
                if old.columns != newSnapshot.columns {
                    tableView.enumerateAvailableRowViews { [weak self] rowView, rowIndex in
                        guard let self else { return }
                        if let cell = rowView.view(atColumn: 0) as? CommitGraphCellView {
                            self.configureCell(cell, atRow: rowIndex)
                        }
                    }
                }
                refreshSelectionHighlight()

                if openingPanel, let id = newSnapshot.selectedCommitID,
                   let row = newSnapshot.tableRow(forCommitID: id), newSnapshot.scrollRequest?.token == lastScrollToken {
                    container?.layoutSubtreeIfNeeded()
                    tableView.scrollRowToVisible(row)
                }
            }

            if newSnapshot.focusListToken != lastFocusListToken {
                lastFocusListToken = newSnapshot.focusListToken
                tableView.window?.makeFirstResponder(tableView)
            }

            if let req = newSnapshot.scrollRequest, req.token != lastScrollToken {
                handleScrollRequest(req)
            }
        }

        func updateBottomPanel() {
            let row = snapshot.bottomCommit
            container?.setPanelVisible(row != nil)
            guard let sha = row?.id else {
                panelFilesTask?.cancel()
                panelFilesTask = nil
                panelFilesCommitID = nil
                panelFilesState = .loading
                return
            }
            defer { configureBottomPanel() }
            if panelFilesCommitID == sha { return }

            panelFilesTask?.cancel()
            panelFilesCommitID = sha

            if let cached = actions.cachedCommitFiles(sha) {
                panelFilesState = .loaded(cached)
                return
            }

            panelFilesState = .loading

            let loader = actions.loadCommitFiles
            panelFilesTask = Task { @MainActor [weak self] in
                do {
                    let files = try await loader(sha)
                    guard !Task.isCancelled, let self, self.panelFilesCommitID == sha else { return }
                    self.panelFilesState = .loaded(files)
                    self.configureBottomPanel()
                } catch {
                    guard !Task.isCancelled, let self, self.panelFilesCommitID == sha else { return }
                    self.panelFilesState = .failed(error.localizedDescription)
                    self.configureBottomPanel()
                }
            }
        }

        private func cellView(at row: Int) -> CommitGraphCellView? {
            guard let tableView, row >= 0, row < snapshot.totalRowCount, row < tableView.numberOfRows else { return nil }
            return tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? CommitGraphCellView
        }

        private func configureCell(_ cell: CommitGraphCellView, atRow row: Int) {
            guard let tableView else { return }
            let highlighted = tableView.isRowHighlighted(row)
            if snapshot.hasUncommitted && row == 0, let info = snapshot.uncommitted {
                cell.configureUncommitted(info, columns: snapshot.columns, isHovered: highlighted)
            } else if let commitRow = snapshot.commit(atTableRow: row) {
                let isSelected = isDrawnSelected(commitRow.id)
                cell.configureCommit(commitRow, columns: snapshot.columns, isSelected: isSelected, isHovered: highlighted)
            }
        }

        private func configureBottomPanel() {
            guard let cell = container?.panel, let commitRow = snapshot.bottomCommit else { return }
            let callbacks = CommitPanelCallbacks(
                onClose: { [weak self] in self?.actions.onCloseBottomPanel() },
                onCopySHA: { [weak self] sha in self?.actions.onCopy(sha) },
                onSelectParent: { [weak self] sha in self?.actions.onSelectParent(sha) },
                browser: actions.browser,
                onToggleFilesViewMode: { [weak self] in self?.actions.onToggleFilesViewMode() }
            )
            cell.configure(
                row: commitRow,
                columns: snapshot.columns,
                filesState: panelFilesState,
                filesViewMode: snapshot.filesViewMode,
                callbacks: callbacks
            )
        }

        // MARK: NSTableViewDataSource / Delegate

        func numberOfRows(in tableView: NSTableView) -> Int {
            snapshot.totalRowCount
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let cell: CommitGraphCellView
            if let reused = tableView.makeView(withIdentifier: CommitGraphCellView.reuseIdentifier, owner: self) as? CommitGraphCellView {
                cell = reused
            } else {
                cell = CommitGraphCellView()
                cell.identifier = CommitGraphCellView.reuseIdentifier
            }
            configureCell(cell, atRow: row)
            return cell
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            let rowView: TransparentTableRowView
            if let reused = tableView.makeView(withIdentifier: TransparentTableRowView.reuseIdentifier, owner: self) as? TransparentTableRowView {
                rowView = reused
            } else {
                rowView = TransparentTableRowView()
                rowView.identifier = TransparentTableRowView.reuseIdentifier
            }
            return rowView
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            false
        }

        // MARK: Interaction

        /// Ref badges are their own target: a single click on one does nothing (so the inspector stays as it is) and a
        /// double click checks the ref out. A click anywhere else on the row selects the commit.
        func handleRowClick(_ row: Int, at pointInRow: CGPoint, rowWidth: CGFloat, clickCount: Int, isCommand: Bool = false) {
            flushLocalSelection()
            discardLocalSelection()
            if snapshot.hasUncommitted && row == 0 {
                actions.onSelectUncommitted()
                return
            }
            guard let commitRow = snapshot.commit(atTableRow: row) else { return }
            switch CommitGraphRowRenderer.badgeHit(at: pointInRow, row: commitRow, columns: snapshot.columns, rowWidth: rowWidth) {
            case .badge(let badge):
                if clickCount == 2 { actions.onCheckoutBadge(badge, commitRow.commit) }
            case .remote(_, let badge):
                if clickCount == 2 { actions.onCheckoutBadge(badge, commitRow.commit) }
            case .overflow:
                break
            case nil:
                if isCommand {
                    actions.onCommandClickCommit(commitRow.id)
                } else {
                    actions.onClickCommit(commitRow.id)
                }
            }
        }

        func handleArrowMove(_ delta: Int, isRepeat: Bool = false) {
            let commits = snapshot.commits
            guard !commits.isEmpty else { return }
            let currentID = localSelectionID ?? snapshot.selectedCommitID
            let currentIdx = currentID.flatMap { snapshot.indexByID[$0] }
            let nextIdx = currentIdx.map { min(max($0 + delta, 0), commits.count - 1) } ?? 0
            let nextID = commits[nextIdx].id

            if nextID != currentID || localSelectionID == nil && snapshot.secondarySelectedCommitID != nil {
                localSelectionID = nextID
                refreshSelectionHighlight()
                if let targetRow = snapshot.tableRow(forCommitID: nextID) {
                    scrollRowIntoView(targetRow, centered: false, animated: false)
                }
            }
            if localSelectionID != nil { scheduleFlush(after: isRepeat ? Self.heldCommitFallback : Self.tapCommitDelay) }
        }

        // MARK: Skimming selection

        /// The ids that should be drawn as selected: the skimmed-to commit while skimming, else the store's selection.
        private func desiredSelection() -> Set<String> {
            if let localSelectionID { return [localSelectionID] }
            return Set([snapshot.selectedCommitID, snapshot.secondarySelectedCommitID].compactMap { $0 })
        }

        private func isDrawnSelected(_ id: String) -> Bool {
            if let localSelectionID { return id == localSelectionID }
            return id == snapshot.selectedCommitID || id == snapshot.secondarySelectedCommitID
        }

        /// Draws `desiredSelection()` on the visible rows, touching only rows whose state changed.
        private func refreshSelectionHighlight() {
            let desired = desiredSelection()
            guard desired != drawnSelection else { return }
            for id in drawnSelection.subtracting(desired) {
                if let r = snapshot.tableRow(forCommitID: id) { cellView(at: r)?.setRowSelected(false) }
            }
            for id in desired.subtracting(drawnSelection) {
                if let r = snapshot.tableRow(forCommitID: id) { cellView(at: r)?.setRowSelected(true) }
            }
            drawnSelection = desired
        }

        private func scheduleFlush(after delay: TimeInterval) {
            pendingFlush?.invalidate()
            // A run-loop timer in the common modes: it still fires while a menu or a scroll tracks events.
            let timer = Timer(timeInterval: delay, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.flushLocalSelection() }
            }
            RunLoop.main.add(timer, forMode: .common)
            pendingFlush = timer
        }

        /// Hands the skimmed-to commit to the store. The local selection stays until the store's snapshot catches up,
        /// so the highlight does not jump back in between.
        func flushLocalSelection() {
            pendingFlush?.invalidate()
            pendingFlush = nil
            guard let id = localSelectionID, !flushedSelectionIDs.contains(id) else { return }
            flushedSelectionIDs.insert(id)
            actions.onMoveSelection(id)
        }

        /// Forgets the skimmed-to commit without telling the store (the selection is being cleared or replaced).
        func discardLocalSelection() {
            pendingFlush?.invalidate()
            pendingFlush = nil
            localSelectionID = nil
            flushedSelectionIDs.removeAll()
            refreshSelectionHighlight()
        }

        /// Called with every new snapshot: decides whether the store has caught up with the local selection, is
        /// still behind it, or was changed by someone else.
        private func reconcileLocalSelection(with new: CommitGraphTableSnapshot) {
            guard let local = localSelectionID else { return }
            // The commit is gone (search, reload): the store's view wins.
            guard new.indexByID[local] != nil else {
                discardLocalSelection()
                return
            }
            if pendingFlush != nil { return }   // still skimming; the store is behind on purpose
            if new.selectedCommitID == local {
                localSelectionID = nil
                flushedSelectionIDs.removeAll()
            } else if let selected = new.selectedCommitID, flushedSelectionIDs.contains(selected) {
                return                          // a snapshot from before our last flush
            } else if flushedSelectionIDs.isEmpty {
                return                          // nothing handed over yet, keep showing it
            } else {
                // Selection changed from somewhere else (sidebar, bottom panel, command-click).
                localSelectionID = nil
                flushedSelectionIDs.removeAll()
            }
        }

        // MARK: Scrolling

        func restoreSavedScrollOffset() {
            guard let scrollOffset = snapshot.scrollOffset else { return }
            guard let scrollView, let tableView, scrollView.contentView.bounds.height > 1 else {
                pendingSavedScrollRestore = true
                DispatchQueue.main.async { [weak self] in
                    self?.flushPendingScrollIfReady()
                }
                return
            }
            pendingSavedScrollRestore = false
            let clipView = scrollView.contentView
            let contentHeight = tableView.frame.height + scrollView.contentInsets.bottom
            let maxY = max(0, contentHeight - clipView.bounds.height)
            let targetY = min(max(0, scrollOffset.y), maxY)
            isRestoringScroll = true
            clipView.setBoundsOrigin(NSPoint(x: 0, y: targetY))
            scrollView.reflectScrolledClipView(clipView)
            isRestoringScroll = false
        }

        func handleScrollRequest(_ req: ScrollRequest) {
            lastScrollToken = req.token
            pendingSavedScrollRestore = false
            guard let scrollView, scrollView.contentView.bounds.height > 1 else {
                pendingScrollRequest = req
                DispatchQueue.main.async { [weak self] in
                    self?.flushPendingScrollIfReady()
                }
                return
            }
            pendingScrollRequest = nil
            if let row = snapshot.tableRow(forCommitID: req.id) {
                scrollRowIntoView(row, centered: req.centered, animated: true)
            }
        }

        func flushPendingScrollIfReady() {
            guard let scrollView, scrollView.contentView.bounds.height > 1 else { return }
            if let req = pendingScrollRequest {
                pendingScrollRequest = nil
                pendingSavedScrollRestore = false
                if let row = snapshot.tableRow(forCommitID: req.id) {
                    scrollRowIntoView(row, centered: req.centered, animated: true)
                }
            } else if pendingSavedScrollRestore {
                restoreSavedScrollOffset()
            }
        }

        private func scrollRowIntoView(_ row: Int, centered: Bool, animated: Bool) {
            guard let scrollView, let tableView, row >= 0, row < snapshot.totalRowCount, row < tableView.numberOfRows else { return }
            let clipView = scrollView.contentView
            let visible = clipView.bounds
            let rowRect = tableView.rect(ofRow: row)
            guard !rowRect.isEmpty else { return }

            let contentHeight = tableView.frame.height + scrollView.contentInsets.bottom
            let maxY = max(0, contentHeight - visible.height)
            let rawY: CGFloat
            if centered {
                rawY = rowRect.midY - visible.height * 0.5
            } else {
                if rowRect.minY < visible.minY {
                    rawY = rowRect.minY
                } else if rowRect.maxY > visible.maxY {
                    rawY = rowRect.maxY - visible.height
                } else {
                    return
                }
            }
            let clampedY = min(max(0, rawY), maxY)
            guard abs(clampedY - visible.origin.y) > 0.5 else { return }

            if animated {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.25
                    ctx.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    clipView.animator().setBoundsOrigin(NSPoint(x: 0, y: clampedY))
                } completionHandler: { [weak scrollView, weak clipView] in
                    Task { @MainActor in
                        guard let scrollView, let clipView else { return }
                        scrollView.reflectScrolledClipView(clipView)
                    }
                }
            } else {
                clipView.scroll(to: NSPoint(x: 0, y: clampedY))
                scrollView.reflectScrolledClipView(clipView)
            }
        }

        // MARK: Tooltips

        func toolTip(forTableRow row: Int, at pointInRow: CGPoint, rowWidth: CGFloat) -> String {
            if snapshot.hasUncommitted && row == 0 {
                return "Show uncommitted changes"
            }
            guard let commitRow = snapshot.commit(atTableRow: row) else { return "" }
            return CommitGraphRowRenderer.toolTip(
                at: pointInRow,
                row: commitRow,
                columns: snapshot.columns,
                rowWidth: rowWidth
            ) ?? ""
        }

        // MARK: Context menu

        func buildContextMenu(forTableRow row: Int, at point: CGPoint, rowWidth: CGFloat) -> NSMenu? {
            guard let commitRow = snapshot.commit(atTableRow: row) else { return nil }
            menuActions.removeAll(keepingCapacity: true)
            let menu = NSMenu()
            menu.delegate = self
            let hit = CommitGraphRowRenderer.badgeHit(at: point, row: commitRow, columns: snapshot.columns,
                                                      rowWidth: rowWidth, rowHeight: GraphMetrics.rowHeight)
            if let ref = hit?.branch(in: commitRow.commit.refs) {
                populateBranchMenu(menu, ref: ref, sha: commitRow.id)
            } else {
                populateCommitMenu(menu, commit: commitRow.commit)
            }
            return menu
        }

        private func item(_ title: String, symbol: String? = nil, action: @escaping () -> Void) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: #selector(handleMenuAction(_:)), keyEquivalent: "")
            item.target = self
            item.tag = menuActions.count + 1
            if let symbol {
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            }
            menuActions[item.tag] = action
            return item
        }

        private func populateBranchMenu(_ menu: NSMenu, ref: GitRef, sha: String) {
            func add(_ title: String, symbol: String, action: BranchBadgeAction) {
                menu.addItem(item(title, symbol: symbol) { [weak self] in
                    self?.actions.onBranchBadgeAction(action, ref)
                })
            }

            menu.addItem(item("Copy Branch Name", symbol: "doc.on.doc") { [weak self] in
                self?.actions.onCopy(ref.name)
            })
            menu.addItem(item("Copy Commit SHA", symbol: "number") { [weak self] in
                self?.actions.onCopy(sha)
            })
            menu.addItem(.separator())

            if !ref.isCurrent {
                if ref.isCheckedOutElsewhere {
                    add("Open Worktree", symbol: "folder", action: .worktree)
                } else {
                    add("Check Out Branch", symbol: "arrow.uturn.right", action: .checkout)
                    let worktreeTitle = ref.kind == .remoteBranch ? "Review in New Worktree…" : "Check Out in New Worktree…"
                    add(worktreeTitle, symbol: "folder.badge.plus", action: .worktree)
                }
                add("Merge into Current", symbol: "arrow.triangle.merge", action: .merge)
                add("Rebase Current onto This", symbol: "arrow.up.arrow.down", action: .rebase)
                if snapshot.headSHA != nil {
                    add("Compare with HEAD", symbol: "arrow.left.arrow.right", action: .compare)
                }
                menu.addItem(.separator())
            }

            menu.addItem(item("Create Branch from Here…", symbol: "arrow.triangle.branch") { [weak self] in
                self?.actions.onCreateBranch(sha)
            })
            if ref.kind == .localBranch {
                add("Rename Branch…", symbol: "pencil", action: .rename)
                add("Push (Set Upstream)", symbol: "arrow.up.circle", action: .push)
            }
            if !ref.isCurrent && !ref.isCheckedOutElsewhere {
                let title = ref.kind == .remoteBranch ? "Delete Remote Branch…" : "Delete Branch…"
                menu.addItem(.separator())
                add(title, symbol: "trash", action: .delete)
            }
        }

        private func populateCommitMenu(_ menu: NSMenu, commit: Commit) {
            let sha = commit.id

            if let first = snapshot.selectedCommitID,
               let second = snapshot.secondarySelectedCommitID,
               (sha == first || sha == second), first != second {
                menu.addItem(item("Compare Selected Commits", symbol: "arrow.left.arrow.right") { [weak self] in
                    self?.actions.onCompareTwoCommits(first, second)
                })
                menu.addItem(.separator())
            } else {
                if let head = snapshot.headSHA, sha != head {
                    menu.addItem(item("Compare with HEAD", symbol: "arrow.left.arrow.right") { [weak self] in
                        self?.actions.onCompareWithHead(commit)
                    })
                }
                menu.addItem(item("Compare with Working Copy", symbol: "doc.text.magnifyingglass") { [weak self] in
                    self?.actions.onCompareWithWorkingTree(commit)
                })
                menu.addItem(.separator())
            }

            menu.addItem(item("Checkout (Detached)…", symbol: "arrow.uturn.right") { [weak self] in
                self?.actions.onCheckoutDetached(commit)
            })
            menu.addItem(.separator())
            menu.addItem(item("Create Branch Here…", symbol: "arrow.triangle.branch") { [weak self] in
                self?.actions.onCreateBranch(sha)
            })
            menu.addItem(item("Create Tag Here…", symbol: "tag") { [weak self] in
                self?.actions.onCreateTag(sha)
            })
            menu.addItem(.separator())
            menu.addItem(item("Cherry-pick", symbol: "arrow.triangle.pull") { [weak self] in
                self?.actions.onCherryPick(commit)
            })
            menu.addItem(item("Revert", symbol: "arrow.uturn.backward") { [weak self] in
                self?.actions.onRevert(commit)
            })

            let resetMenu = NSMenu()
            resetMenu.addItem(item("Soft (Keep Changes Staged)") { [weak self] in
                self?.actions.onReset(commit, "--soft")
            })
            resetMenu.addItem(item("Mixed (Keep Changes)") { [weak self] in
                self?.actions.onReset(commit, "--mixed")
            })
            resetMenu.addItem(item("Hard (Discard Changes)…") { [weak self] in
                self?.actions.onHardReset(commit)
            })
            let resetParent = NSMenuItem(title: "Reset Current Branch to Here", action: nil, keyEquivalent: "")
            resetParent.image = NSImage(systemSymbolName: "arrow.counterclockwise", accessibilityDescription: nil)
            resetParent.submenu = resetMenu
            menu.addItem(resetParent)

            if commit.id == snapshot.headSHA {
                menu.addItem(item("Undo Last Commit", symbol: "arrow.uturn.backward.circle") { [weak self] in
                    self?.actions.onUndoLastCommit()
                })
            }

            let rebaseMenu = NSMenu()
            rebaseMenu.addItem(item("Interactive Rebase from Here…", symbol: "arrow.up.arrow.down") { [weak self] in
                self?.actions.onInteractiveRebase(commit)
            })
            rebaseMenu.addItem(.separator())
            rebaseMenu.addItem(item("Reword Commit…", symbol: "pencil") { [weak self] in
                self?.actions.onRewordCommit(commit)
            })
            if !commit.parents.isEmpty {
                rebaseMenu.addItem(item("Squash into Parent…", symbol: "arrow.turn.left.up") { [weak self] in
                    self?.actions.onSquashCommit(commit)
                })
            }
            rebaseMenu.addItem(item("Drop Commit…", symbol: "trash") { [weak self] in
                self?.actions.onDropCommit(commit)
            })
            rebaseMenu.addItem(.separator())
            rebaseMenu.addItem(item("Rebase Commits After This onto…", symbol: "arrow.triangle.swap") { [weak self] in
                self?.actions.onRebaseOnto(commit)
            })
            let rebaseParent = NSMenuItem(title: "Rewrite History", action: nil, keyEquivalent: "")
            rebaseParent.image = NSImage(systemSymbolName: "wand.and.stars", accessibilityDescription: nil)
            rebaseParent.submenu = rebaseMenu
            menu.addItem(rebaseParent)

            menu.addItem(.separator())
            menu.addItem(item("Copy SHA", symbol: "doc.on.doc") { [weak self] in
                self?.actions.onCopy(sha)
            })
            menu.addItem(item("Copy Short SHA", symbol: "number") { [weak self] in
                self?.actions.onCopy(String(sha.prefix(7)))
            })
            menu.addItem(item("Copy Message", symbol: "text.quote") { [weak self] in
                self?.actions.onCopy(commit.fullMessage)
            })

            let patchMenu = NSMenu()
            let copyFormatPatch = item("Copy as Patch (format-patch)") { [weak self] in
                self?.actions.onCopyPatch(commit, true)
            }
            let copyDiff = item("Copy as Diff") { [weak self] in
                self?.actions.onCopyPatch(commit, false)
            }
            let savePatch = item("Save Patch File…") { [weak self] in
                self?.actions.onSavePatch(commit)
            }
            for patchItem in [copyFormatPatch, copyDiff, savePatch] {
                // A merge has no single patch; `format-patch` would print nothing.
                if commit.isMerge {
                    patchItem.action = nil
                    patchItem.toolTip = "A merge commit can’t be exported as a single patch."
                }
                patchMenu.addItem(patchItem)
            }
            patchMenu.addItem(.separator())
            patchMenu.addItem(item("Export Patches from Here to HEAD…") { [weak self] in
                self?.actions.onSavePatchSeries(commit)
            })
            let patchParent = NSMenuItem(title: "Patch", action: nil, keyEquivalent: "")
            patchParent.image = NSImage(systemSymbolName: "doc.badge.arrow.up", accessibilityDescription: nil)
            patchParent.submenu = patchMenu
            menu.addItem(patchParent)
        }

        @objc private func handleMenuAction(_ sender: NSMenuItem) {
            menuActions[sender.tag]?()
        }

        func menuDidClose(_ menu: NSMenu) {
            tableView?.clearContextMenuRow()
        }
    }
}

// MARK: - AppKit TableView

final class GraphTableView: NSTableView, NSViewToolTipOwner {
    /// Row, point in row coordinates, row width, click count.
    var onRowClick: ((Int, CGPoint, CGFloat, Int) -> Void)?
    var onCommandRowClick: ((Int, CGPoint, CGFloat, Int) -> Void)?
    var onArrowMove: ((Int, Bool) -> Void)?
    /// An arrow key was released: the keyboard skim is over.
    var onArrowEnd: (() -> Void)?
    var onReturnOrSpace: (() -> Void)?
    var onEscape: (() -> Bool)?
    var onBuildContextMenu: ((Int, CGPoint, CGFloat) -> NSMenu?)?
    var onToolTip: ((Int, CGPoint, CGFloat) -> String)?

    // Drag and drop. A drag starts only once the pointer has moved past `dragThreshold` from a press, so clicks,
    // double-clicks and ⌘-clicks behave exactly as before.
    var onBeginDrag: ((Int, CGPoint, CGFloat) -> GraphDragStart?)?
    var onDragEntered: (() -> Void)?
    var onDragExited: (() -> Void)?
    var onDragUpdate: ((GraphDragPayload, Int, CGPoint, CGFloat) -> GraphDropHit?)?
    var onPerformDrop: ((GraphDragPayload, GraphDropTarget, CGPoint) -> Void)?
    static let dragThreshold: CGFloat = 5
    private var dragOrigin: (point: CGPoint, row: Int)?
    private var isDragging = false
    private var dropPayload: (sequence: Int, payload: GraphDragPayload?)?
    private var currentDrop: GraphDropTarget?
    private let dropHighlight = GraphDropHighlightView()

    private var hoverTrackingArea: NSTrackingArea?
    private var registeredToolTipBounds: CGRect = .zero
    private var hoveredRow: Int = -1
    private var contextMenuRow: Int = -1

    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }

    func isRowHighlighted(_ row: Int) -> Bool {
        row >= 0 && (row == hoveredRow || row == contextMenuRow)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverTrackingArea { removeTrackingArea(hoverTrackingArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverTrackingArea = area

        if registeredToolTipBounds != bounds {
            removeAllToolTips()
            registeredToolTipBounds = bounds
            if !bounds.isEmpty {
                addToolTip(bounds, owner: self, userData: nil)
            }
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        setHoveredRow(row(at: pt))
    }

    override func mouseExited(with event: NSEvent) {
        setHoveredRow(-1)
    }

    func refreshHoverFromMouseLocation() {
        guard let window, window.isKeyWindow else {
            setHoveredRow(-1)
            return
        }
        let pt = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if visibleRect.contains(pt) {
            setHoveredRow(row(at: pt))
        } else {
            setHoveredRow(-1)
        }
    }

    func clearContextMenuRow() {
        let old = contextMenuRow
        contextMenuRow = -1
        updateHighlight(forRow: old)
    }

    private func setHoveredRow(_ newRow: Int) {
        let newRow = isDragging ? -1 : newRow
        guard newRow != hoveredRow else { return }
        let old = hoveredRow
        hoveredRow = newRow
        updateHighlight(forRow: old)
        updateHighlight(forRow: newRow)
    }

    private func updateHighlight(forRow row: Int) {
        guard row >= 0, row < numberOfRows else { return }
        guard let cell = view(atColumn: 0, row: row, makeIfNecessary: false) as? CommitGraphCellView else { return }
        cell.setHovered(isRowHighlighted(row))
    }

    override func mouseDown(with event: NSEvent) {
        dragOrigin = nil
        let pt = convert(event.locationInWindow, from: nil)
        let r = row(at: pt)
        if r >= 0 {
            let rowPt = point(pt, inRow: r)
            window?.makeFirstResponder(self)
            // Only a plain single press can become a drag.
            let plain = event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty
            dragOrigin = plain && event.clickCount == 1 ? (pt, r) : nil
            if event.modifierFlags.contains(.command) {
                onCommandRowClick?(r, rowPt, bounds.width, event.clickCount)
            } else {
                onRowClick?(r, rowPt, bounds.width, event.clickCount)
            }
        } else {
            dragOrigin = nil
            window?.makeFirstResponder(self)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let origin = dragOrigin, !isDragging else { return }
        let pt = convert(event.locationInWindow, from: nil)
        guard hypot(pt.x - origin.point.x, pt.y - origin.point.y) >= Self.dragThreshold else { return }
        dragOrigin = nil
        guard origin.row < numberOfRows,
              let start = onBeginDrag?(origin.row, point(origin.point, inRow: origin.row), bounds.width),
              let data = try? JSONEncoder().encode(start.payload) else { return }
        let pasteboardItem = NSPasteboardItem()
        pasteboardItem.setData(data, forType: .graphObject)
        pasteboardItem.setString(start.payload.item.plainText, forType: .string)
        let item = NSDraggingItem(pasteboardWriter: pasteboardItem)
        let size = start.image.size
        item.setDraggingFrame(NSRect(x: origin.point.x - 14, y: origin.point.y - size.height / 2,
                                     width: size.width, height: size.height), contents: start.image)
        isDragging = true
        setHoveredRow(-1)
        let session = beginDraggingSession(with: [item], event: event, source: self)
        session.animatesToStartingPositionsOnCancelOrFail = true
        session.draggingFormation = .none
    }

    override func mouseUp(with event: NSEvent) {
        dragOrigin = nil
        super.mouseUp(with: event)
    }

    // MARK: Drag source

    override func draggingSession(_ session: NSDraggingSession,
                                  sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // Inside Graph the drop menu decides; other apps get text.
        context == .withinApplication ? [.generic, .copy] : .copy
    }

    override func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        isDragging = false
        clearDropHighlight()
        refreshHoverFromMouseLocation()
    }

    // MARK: Drop destination

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        dropPayload = nil
        onDragEntered?()
        return draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let pt = convert(sender.draggingLocation, from: nil)
        autoscrollDuringDrag(at: pt)
        let r = row(at: pt)
        guard r >= 0, let payload = payload(of: sender),
              let hit = onDragUpdate?(payload, r, point(pt, inRow: r), bounds.width) else {
            clearDropHighlight()
            return []
        }
        showDropHighlight(hit, row: r)
        guard hit.accepted else { return [] }
        return sender.draggingSourceOperationMask.contains(.generic) ? .generic : .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        clearDropHighlight()
        onDragExited?()
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { currentDrop != nil }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let target = currentDrop, let payload = payload(of: sender) else { return false }
        let pt = convert(sender.draggingLocation, from: nil)
        clearDropHighlight()
        // After the drag session has ended: a menu can't track while the drag still does.
        DispatchQueue.main.async { [weak self] in self?.onPerformDrop?(payload, target, pt) }
        return true
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {}

    override func draggingEnded(_ sender: NSDraggingInfo) {
        clearDropHighlight()
    }

    override func wantsPeriodicDraggingUpdates() -> Bool { true }

    /// Decoded once per drag.
    private func payload(of sender: NSDraggingInfo) -> GraphDragPayload? {
        if let cached = dropPayload, cached.sequence == sender.draggingSequenceNumber { return cached.payload }
        let payload = sender.draggingPasteboard.data(forType: .graphObject)
            .flatMap { try? JSONDecoder().decode(GraphDragPayload.self, from: $0) }
        dropPayload = (sender.draggingSequenceNumber, payload)
        return payload
    }

    private func showDropHighlight(_ hit: GraphDropHit, row: Int) {
        currentDrop = hit.accepted ? hit.target : nil
        // Above row views, which the table adds while scrolling.
        if subviews.last !== dropHighlight { addSubview(dropHighlight, positioned: .above, relativeTo: nil) }
        let frame = rect(ofRow: row)
        if dropHighlight.frame != frame { dropHighlight.frame = frame; dropHighlight.needsDisplay = true }
        if dropHighlight.highlightMinX != hit.minX || dropHighlight.highlightMaxX != hit.maxX {
            dropHighlight.highlightMinX = hit.minX
            dropHighlight.highlightMaxX = hit.maxX
            dropHighlight.needsDisplay = true
        }
        dropHighlight.hint = hit.hint
        dropHighlight.accepted = hit.accepted
    }

    /// Updates the action shown next to the target once git has said which one is the default.
    func setDropHint(_ hint: String) {
        guard currentDrop != nil, dropHighlight.accepted else { return }
        dropHighlight.hint = hint
    }

    private func clearDropHighlight() {
        currentDrop = nil
        dropHighlight.removeFromSuperview()
    }

    /// Scrolls while a drag is held near the top or bottom edge, faster closer to it.
    private func autoscrollDuringDrag(at pt: CGPoint) {
        let visible = visibleRect, zone: CGFloat = 32
        var dy: CGFloat = 0
        if pt.y < visible.minY + zone { dy = -(zone - (pt.y - visible.minY)) }
        else if pt.y > visible.maxY - zone { dy = zone - (visible.maxY - pt.y) }
        guard dy != 0 else { return }
        let target = CGPoint(x: visible.minX, y: min(max(0, visible.minY + dy * 0.6), max(0, bounds.height - visible.height)))
        if target.y != visible.minY { scroll(target) }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let pt = convert(event.locationInWindow, from: nil)
        let r = row(at: pt)
        guard r >= 0 else { return nil }
        let rowPt = point(pt, inRow: r)
        guard let menu = onBuildContextMenu?(r, rowPt, bounds.width) else { return nil }
        let old = contextMenuRow
        contextMenuRow = r
        updateHighlight(forRow: old)
        updateHighlight(forRow: r)
        return menu
    }

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        guard mods.isEmpty else {
            super.keyDown(with: event)
            return
        }
        switch event.keyCode {
        case 125: // Down arrow
            onArrowMove?(1, event.isARepeat)
        case 126: // Up arrow
            onArrowMove?(-1, event.isARepeat)
        case 36, 76, 49: // Return, Numpad Enter, Space
            onReturnOrSpace?()
        case 53: // Escape
            if onEscape?() != true {
                super.keyDown(with: event)
            }
        default:
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 125 || event.keyCode == 126 {
            onArrowEnd?()
        } else {
            super.keyUp(with: event)
        }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        let r = row(at: point)
        guard r >= 0 else { return "" }
        let rowPt = self.point(point, inRow: r)
        return onToolTip?(r, rowPt, bounds.width) ?? ""
    }

    private func point(_ point: CGPoint, inRow row: Int) -> CGPoint {
        let origin = rect(ofRow: row).origin
        return CGPoint(x: point.x - origin.x, y: point.y - origin.y)
    }
}

private final class TransparentTableRowView: NSTableRowView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("CommitGraphRowView")

    override var isOpaque: Bool { false }
    override func drawBackground(in dirtyRect: NSRect) {}
    override func drawSelection(in dirtyRect: NSRect) {}
    override func drawSeparator(in dirtyRect: NSRect) {}
}

// MARK: - Recycled Cell View

final class CommitGraphCellView: NSView {
    static let columnIdentifier = NSUserInterfaceItemIdentifier("CommitGraphColumn")
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("CommitGraphCell")

    private enum Content: Equatable {
        case empty
        case uncommitted(UncommittedRowInfo)
        case commit(CommitRowModel)
    }

    private var content: Content = .empty
    private var columns = ColumnLayout(showGraph: true, graphWidth: 56, showDate: true, showAuthor: true)
    private var isRowSelected = false
    private var isHovered = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        NotificationCenter.default.addObserver(self, selector: #selector(avatarsDidChange), name: .avatarsDidChange, object: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    @objc private func avatarsDidChange(_ note: Notification) {
        guard case .commit(let row) = content else { return }
        if let email = note.object as? String, email != AvatarSource.normalize(row.commit.authorEmail) { return }
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { needsDisplay = true }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func configureCommit(_ row: CommitRowModel, columns: ColumnLayout, isSelected: Bool, isHovered: Bool) {
        let newContent = Content.commit(row)
        if content == newContent && self.columns == columns && isRowSelected == isSelected && self.isHovered == isHovered {
            return
        }
        content = newContent
        self.columns = columns
        isRowSelected = isSelected
        self.isHovered = isHovered
        needsDisplay = true
    }

    func configureUncommitted(_ info: UncommittedRowInfo, columns: ColumnLayout, isHovered: Bool) {
        let newContent = Content.uncommitted(info)
        if content == newContent && self.columns == columns && !isRowSelected && self.isHovered == isHovered {
            return
        }
        content = newContent
        self.columns = columns
        isRowSelected = false
        self.isHovered = isHovered
        needsDisplay = true
    }

    func setRowSelected(_ selected: Bool) {
        guard isRowSelected != selected else { return }
        isRowSelected = selected
        needsDisplay = true
    }

    func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        switch content {
        case .empty:
            break
        case .uncommitted(let info):
            CommitGraphRowRenderer.drawUncommitted(
                info,
                columns: columns,
                isHovered: isHovered,
                in: ctx,
                bounds: bounds
            )
        case .commit(let row):
            CommitGraphRowRenderer.drawCommit(
                row,
                columns: columns,
                isSelected: isRowSelected,
                isHovered: isHovered,
                scale: scale,
                in: ctx,
                bounds: bounds
            )
        }
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .row }
    override func isAccessibilitySelected() -> Bool { isRowSelected }

    override func accessibilityLabel() -> String? {
        switch content {
        case .empty:
            return nil
        case .uncommitted(let info):
            return "Uncommitted Changes (\(info.count))"
        case .commit(let row):
            return "\(row.commit.subject), \(row.commit.authorName), \(row.commit.shortID)"
        }
    }
}

// MARK: - CoreGraphics Row Renderer

@MainActor
enum CommitGraphRowRenderer {
    private static let maxBadges = 3
    private static let trailingPadding: CGFloat = 14
    private static let colorSpace = CGColorSpaceCreateDeviceRGB()

    // Cached fonts (allocated once).
    private static let rowFont = NSFont.systemFont(ofSize: AppFont.row.size, weight: .regular)
    private static let rowBoldFont = NSFont.systemFont(ofSize: AppFont.row.size, weight: .bold)
    private static let rowItalicFont: NSFont = {
        let base = NSFont.systemFont(ofSize: AppFont.row.size, weight: .regular)
        return NSFontManager.shared.convert(base, toHaveTrait: .italicFontMask)
    }()
    private static let detailMonoFont = NSFont.monospacedSystemFont(ofSize: AppFont.detail.size, weight: .regular)
    private static let captionSemiboldFont = NSFont.systemFont(ofSize: AppFont.caption.size, weight: .semibold)
    private static let captionBoldFont = NSFont.systemFont(ofSize: AppFont.caption.size, weight: .bold)
    private static let microMediumFont = NSFont.systemFont(ofSize: AppFont.micro.size, weight: .medium)
    private static let labelSemiboldFont = NSFont.systemFont(ofSize: AppFont.label.size, weight: .semibold)
    private static let avatarFont = NSFont.systemFont(ofSize: 16 * 0.4, weight: .semibold)

    private static let middleStyle: NSParagraphStyle = {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingMiddle
        return p
    }()

    private static let badgeIconConfig = NSImage.SymbolConfiguration(pointSize: AppFont.mini.size, weight: .bold)
    private static let uncommittedIconConfig = NSImage.SymbolConfiguration(pointSize: AppFont.caption.size, weight: .regular)

    // Small bounded cache of pre-rendered 16pt circular avatars.
    private struct AvatarKey: Hashable {
        let initials: String
        let colorIndex: Int
        let scale: Int
        let picture: ObjectIdentifier?
    }
    private static var avatarCache: [AvatarKey: CGImage] = [:]

    // Cached base SF Symbols (re-tinted via palette config).
    private static var symbolCache: [String: NSImage] = [:]

    private struct ColumnFrames {
        let descX: CGFloat
        let descMaxX: CGFloat
        let dateX: CGFloat
        let authorX: CGFloat
        let commitX: CGFloat
    }

    private static func columnFrames(columns: ColumnLayout, width: CGFloat) -> ColumnFrames {
        let rightEdge = width - trailingPadding
        let commitX = rightEdge - GraphMetrics.commitWidth
        let authorX = columns.showAuthor ? commitX - GraphMetrics.authorWidth : commitX
        let dateX = columns.showDate ? authorX - GraphMetrics.dateWidth : authorX
        let descX: CGFloat = columns.showGraph ? columns.graphWidth + 4 : 14
        return ColumnFrames(descX: descX, descMaxX: dateX, dateX: dateX, authorX: authorX, commitX: commitX)
    }

    // MARK: Background

    private static func drawRowBackground(isSelected: Bool, isHovered: Bool, in ctx: CGContext, bounds: CGRect) {
        guard isSelected || isHovered else { return }
        let color: NSColor = isSelected
            ? NSColor.controlAccentColor.withAlphaComponent(0.22)
            : NSColor.labelColor.withAlphaComponent(0.05)
        let rect = CGRect(x: 4, y: 0, width: max(0, bounds.width - 8), height: bounds.height)
        guard rect.width > 0 else { return }
        let path = CGPath(roundedRect: rect, cornerWidth: Radius.chip, cornerHeight: Radius.chip, transform: nil)
        ctx.saveGState()
        ctx.setFillColor(color.cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.restoreGState()
    }

    // MARK: Uncommitted row

    static func drawUncommitted(
        _ info: UncommittedRowInfo,
        columns: ColumnLayout,
        isHovered: Bool,
        in ctx: CGContext,
        bounds: CGRect
    ) {
        drawRowBackground(isSelected: false, isHovered: isHovered, in: ctx, bounds: bounds)

        let h = bounds.height
        let mid = h * 0.5

        if columns.showGraph {
            let graphRect = CGRect(x: 0, y: 0, width: columns.graphWidth, height: h)
            ctx.saveGState()
            ctx.clip(to: graphRect)
            ctx.beginTransparencyLayer(in: graphRect, auxiliaryInfo: nil)

            let x = GraphMetrics.x(info.headLane)
            let laneColor = Palette.laneNSColor(info.colorIndex)

            if info.connectsToHead {
                ctx.saveGState()
                ctx.setStrokeColor(laneColor.withAlphaComponent(0.7).cgColor)
                ctx.setLineWidth(2)
                ctx.setLineCap(.butt)
                ctx.setLineDash(phase: 0, lengths: [3, 3])
                ctx.move(to: CGPoint(x: x, y: mid))
                ctx.addLine(to: CGPoint(x: x, y: h + 0.5))
                ctx.strokePath()
                ctx.restoreGState()
            }

            let nodeRect = CGRect(x: x - 4.5, y: mid - 4.5, width: 9, height: 9)
            ctx.saveGState()
            ctx.setBlendMode(.clear)
            ctx.fillEllipse(in: nodeRect)
            ctx.restoreGState()

            ctx.setStrokeColor(laneColor.cgColor)
            ctx.setLineWidth(1.75)
            ctx.setLineDash(phase: 0, lengths: [2.2, 2])
            ctx.strokeEllipse(in: nodeRect)

            ctx.endTransparencyLayer()
            ctx.restoreGState()
        }

        let startX: CGFloat = columns.showGraph ? columns.graphWidth + 4 : 14
        let secondary = NSColor.secondaryLabelColor
        var cursorX = startX

        if let img = tintedSymbol("pencil.and.list.clipboard", config: uncommittedIconConfig, color: secondary) {
            let iconSize = img.size
            let iconRect = CGRect(x: cursorX, y: floor((h - iconSize.height) * 0.5), width: iconSize.width, height: iconSize.height)
            img.draw(in: iconRect)
            cursorX += iconSize.width + 6
        }

        let title = "Uncommitted Changes (\(info.count))"
        let availableW = max(0, bounds.width - trailingPadding - cursorX)
        drawSingleLine(title, font: rowItalicFont, color: secondary, x: cursorX, width: availableW, rowHeight: h, in: ctx)
    }

    // MARK: Commit row

    static func drawCommit(
        _ row: CommitRowModel,
        columns: ColumnLayout,
        isSelected: Bool,
        isHovered: Bool,
        scale: CGFloat,
        in ctx: CGContext,
        bounds: CGRect,
        drawBackground: Bool = true,
        drawGraph: Bool = true
    ) {
        if drawBackground {
            drawRowBackground(isSelected: isSelected, isHovered: isHovered, in: ctx, bounds: bounds)
        }

        let h = bounds.height
        let frames = columnFrames(columns: columns, width: bounds.width)

        // 1. Graph lane column
        if drawGraph && columns.showGraph {
            drawGraphColumn(row.layout, isHead: row.isHead, width: columns.graphWidth, height: h, in: ctx)
        }

        // 2. Description column (badges + subject)
        if frames.descMaxX > frames.descX {
            ctx.saveGState()
            ctx.clip(to: CGRect(x: frames.descX, y: 0, width: frames.descMaxX - frames.descX, height: h))
            var cursorX = frames.descX
            if !row.badges.isEmpty {
                cursorX = drawBadges(row.badges, laneColorIndex: row.layout.colorIndex, startX: cursorX, maxX: frames.descMaxX, rowHeight: h, in: ctx)
            }
            let subjectWidth = max(0, frames.descMaxX - cursorX - 6)
            if subjectWidth > 2 {
                drawSingleLine(
                    row.commit.subject,
                    font: row.isHead ? rowBoldFont : rowFont,
                    color: NSColor.labelColor,
                    x: cursorX,
                    width: subjectWidth,
                    rowHeight: h,
                    in: ctx
                )
            }
            ctx.restoreGState()
        }

        let secondary = NSColor.secondaryLabelColor

        // 3. Date column
        if columns.showDate {
            drawSingleLine(row.dateText, font: rowFont, color: secondary, x: frames.dateX, width: GraphMetrics.dateWidth - 6, rowHeight: h, in: ctx)
        }

        // 4. Author column
        if columns.showAuthor {
            let avatarSize: CGFloat = 16
            let avatarY = floor((h - avatarSize) * 0.5)
            let avatarRect = CGRect(x: frames.authorX, y: avatarY, width: avatarSize, height: avatarSize)
            if let avatarImage = cachedAvatar(email: row.commit.authorEmail, initials: row.authorInitials, colorIndex: row.authorColorIndex, scale: scale) {
                ctx.saveGState()
                ctx.translateBy(x: 0, y: avatarRect.minY + avatarRect.maxY)
                ctx.scaleBy(x: 1, y: -1)
                ctx.draw(avatarImage, in: avatarRect)
                ctx.restoreGState()
            }
            let nameX = frames.authorX + avatarSize + 6
            let nameW = max(0, GraphMetrics.authorWidth - avatarSize - 12)
            drawSingleLine(row.commit.authorName, font: rowFont, color: secondary, x: nameX, width: nameW, rowHeight: h, in: ctx)
        }

        // 5. Commit SHA column
        drawSingleLine(row.commit.shortID, font: detailMonoFont, color: secondary, x: frames.commitX, width: GraphMetrics.commitWidth, rowHeight: h, in: ctx)
    }

    // MARK: Graph column

    static func drawGraphColumn(_ row: GraphRow, isHead: Bool, width: CGFloat, height h: CGFloat, in ctx: CGContext) {
        let mid = h * 0.5
        let graphRect = CGRect(x: 0, y: 0, width: width, height: h)
        let needsPunchHole = isHead || row.isMerge

        ctx.saveGState()
        ctx.clip(to: graphRect)
        if needsPunchHole {
            ctx.beginTransparencyLayer(in: graphRect, auxiliaryInfo: nil)
        }

        ctx.setLineWidth(2)
        ctx.setLineCap(.butt)
        ctx.setLineJoin(.round)

        for seg in row.segments {
            // Keep crossings. A segment entirely to the right cannot contribute to this clipped column.
            if GraphMetrics.x(min(seg.fromLane, seg.toLane)) > width + 2 { continue }
            let laneColor = Palette.laneNSColor(seg.colorIndex)
            let start: CGPoint
            let end: CGPoint
            switch seg.part {
            case .full:
                start = CGPoint(x: GraphMetrics.x(seg.fromLane), y: -0.5)
                end = CGPoint(x: GraphMetrics.x(seg.toLane), y: h + 0.5)
            case .upper:
                start = CGPoint(x: GraphMetrics.x(seg.fromLane), y: -0.5)
                end = CGPoint(x: GraphMetrics.x(seg.toLane), y: mid)
            case .lower:
                start = CGPoint(x: GraphMetrics.x(seg.fromLane), y: mid)
                end = CGPoint(x: GraphMetrics.x(seg.toLane), y: h + 0.5)
            }

            let path = CGMutablePath()
            path.move(to: start)
            if start.x == end.x {
                path.addLine(to: end)
            } else {
                let d = (end.y - start.y) * 0.6
                path.addCurve(
                    to: end,
                    control1: CGPoint(x: start.x, y: start.y + d),
                    control2: CGPoint(x: end.x, y: end.y - d)
                )
            }

            if seg.fades {
                ctx.saveGState()
                ctx.addPath(path)
                ctx.replacePathWithStrokedPath()
                ctx.clip()
                let colors = [laneColor.cgColor, laneColor.withAlphaComponent(0).cgColor] as CFArray
                if let gradient = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 1]) {
                    ctx.drawLinearGradient(
                        gradient,
                        start: CGPoint(x: start.x, y: mid),
                        end: CGPoint(x: start.x, y: h),
                        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                    )
                }
                ctx.restoreGState()
            } else {
                ctx.addPath(path)
                ctx.setStrokeColor(laneColor.cgColor)
                ctx.strokePath()
            }
        }

        let nodeColor = Palette.laneNSColor(row.colorIndex).cgColor
        let cx = GraphMetrics.x(row.nodeLane)
        if isHead {
            let ring = CGRect(x: cx - 5.5, y: mid - 5.5, width: 11, height: 11)
            ctx.saveGState()
            ctx.setBlendMode(.clear)
            ctx.fillEllipse(in: ring)
            ctx.restoreGState()
            ctx.setStrokeColor(nodeColor)
            ctx.setLineWidth(2.5)
            ctx.strokeEllipse(in: ring)
        } else {
            let dot = CGRect(x: cx - 3.5, y: mid - 3.5, width: 7, height: 7)
            ctx.setFillColor(nodeColor)
            ctx.fillEllipse(in: dot)
            if row.isMerge {
                let hole = CGRect(x: cx - 1.5, y: mid - 1.5, width: 3, height: 3)
                ctx.saveGState()
                ctx.setBlendMode(.clear)
                ctx.fillEllipse(in: hole)
                ctx.restoreGState()
            }
        }

        if needsPunchHole {
            ctx.endTransparencyLayer()
        }
        ctx.restoreGState()
    }

    // MARK: Badges & Tooltip hit-testing

    private static func drawBadges(
        _ badges: [RefBadge],
        laneColorIndex: Int,
        startX: CGFloat,
        maxX: CGFloat,
        rowHeight h: CGFloat,
        in ctx: CGContext
    ) -> CGFloat {
        let laneColor = Palette.laneNSColor(laneColorIndex)
        var x = startX

        for badge in badges.prefix(maxBadges) {
            if x >= maxX { break }

            let fg = badgeForeground(for: badge)
            let bg = badgeBackground(for: badge, laneColor: laneColor)
            let stroke = badgeStroke(for: badge, laneColor: laneColor)
            let font = badge.isCurrent ? captionBoldFont : captionSemiboldFont

            let labelAttrs: [NSAttributedString.Key: Any] = [
                .font: font,
                .foregroundColor: fg,
                .paragraphStyle: middleStyle,
            ]
            let labelStr = badge.label as NSString
            let rawSize = labelStr.size(withAttributes: labelAttrs)
            let textW = min(ceil(rawSize.width), Sizing.refBadgeMaxWidth)
            let textH = ceil(rawSize.height)

            let icon = tintedSymbol(badgeIconName(for: badge), config: badgeIconConfig, color: fg)
            let iconW = icon?.size.width ?? 10
            let iconH = icon?.size.height ?? 10

            let pillW = 7 + iconW + 4 + textW + 7
            let pillH = max(textH, iconH) + 5
            let pillY = floor((h - pillH) * 0.5)
            let pillRect = CGRect(x: x, y: pillY, width: pillW, height: pillH)
            let radius = pillH * 0.5

            // Fill capsule
            let fillPath = CGPath(roundedRect: pillRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
            ctx.saveGState()
            ctx.setFillColor(bg.cgColor)
            ctx.addPath(fillPath)
            ctx.fillPath()

            // Stroke border (inset by half lineWidth to match SwiftUI strokeBorder)
            let strokeRect = pillRect.insetBy(dx: 0.375, dy: 0.375)
            let strokeRadius = strokeRect.height * 0.5
            let strokePath = CGPath(roundedRect: strokeRect, cornerWidth: strokeRadius, cornerHeight: strokeRadius, transform: nil)
            ctx.setStrokeColor(stroke.cgColor)
            ctx.setLineWidth(0.75)
            ctx.addPath(strokePath)
            ctx.strokePath()
            ctx.restoreGState()

            if let icon {
                let iconRect = CGRect(
                    x: x + 7,
                    y: pillY + floor((pillH - iconH) * 0.5),
                    width: iconW,
                    height: iconH
                )
                icon.draw(in: iconRect)
            }

            let textRect = CGRect(
                x: x + 7 + iconW + 4,
                y: pillY + floor((pillH - textH) * 0.5),
                width: textW,
                height: textH
            )
            labelStr.draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: labelAttrs, context: nil)

            x += pillW

            // Secondary remote pills (e.g. "origin")
            for remote in badge.remotes {
                x += 4
                if x >= maxX { break }
                let remoteAttrs: [NSAttributedString.Key: Any] = [
                    .font: microMediumFont,
                    .foregroundColor: NSColor.secondaryLabelColor,
                ]
                let remoteStr = remote as NSString
                let rSize = remoteStr.size(withAttributes: remoteAttrs)
                let rw = ceil(rSize.width) + 10
                let rh = ceil(rSize.height) + 3
                let ry = floor((h - rh) * 0.5)
                let rRect = CGRect(x: x, y: ry, width: rw, height: rh)

                let rPath = CGPath(roundedRect: rRect, cornerWidth: rh * 0.5, cornerHeight: rh * 0.5, transform: nil)
                ctx.saveGState()
                ctx.setFillColor(NSColor.secondaryLabelColor.withAlphaComponent(0.14).cgColor)
                ctx.addPath(rPath)
                ctx.fillPath()
                ctx.restoreGState()

                remoteStr.draw(
                    at: CGPoint(x: x + 5, y: ry + floor((rh - ceil(rSize.height)) * 0.5)),
                    withAttributes: remoteAttrs
                )
                x += rw
            }

            x += 6
        }

        if badges.count > maxBadges && x < maxX {
            let overflow = "+\(badges.count - maxBadges)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: labelSemiboldFont,
                .foregroundColor: NSColor.secondaryLabelColor,
            ]
            let size = overflow.size(withAttributes: attrs)
            overflow.draw(at: CGPoint(x: x, y: floor((h - ceil(size.height)) * 0.5)), withAttributes: attrs)
            x += ceil(size.width) + 6
        }

        return x
    }

    /// The part of a row's badge strip under a point.
    enum BadgeHit: Equatable {
        case badge(RefBadge)
        /// A secondary remote pill (e.g. "origin") attached to a local branch badge.
        case remote(String, of: RefBadge)
        /// The "+N" counter for badges that didn't fit.
        case overflow

        func branch(in refs: [GitRef]) -> GitRef? {
            switch self {
            case .badge(let badge) where badge.kind == .local || badge.kind == .remote:
                refs.first { $0.id == badge.id }
            case .remote(let remote, let badge):
                refs.first { $0.kind == .remoteBranch && $0.name == "\(remote)/\(badge.label)" }
            default:
                nil
            }
        }
    }

    /// Mirrors the horizontal layout of `drawBadges`.
    static func badgeHit(at point: CGPoint, row: CommitRowModel, columns: ColumnLayout,
                         rowWidth: CGFloat, rowHeight: CGFloat? = nil) -> BadgeHit? {
        badgeHitSpan(at: point, row: row, columns: columns, rowWidth: rowWidth, rowHeight: rowHeight)?.hit
    }

    /// The part of the badge strip under a point and its horizontal extent in the row, for drop highlights.
    static func badgeHitSpan(at point: CGPoint, row: CommitRowModel, columns: ColumnLayout,
                             rowWidth: CGFloat, rowHeight: CGFloat? = nil) -> (hit: BadgeHit, minX: CGFloat, maxX: CGFloat)? {
        guard !row.badges.isEmpty else { return nil }
        let frames = columnFrames(columns: columns, width: rowWidth)
        guard point.x >= frames.descX && point.x <= frames.descMaxX else { return nil }

        func containsY(_ height: CGFloat) -> Bool {
            guard let rowHeight else { return true }
            let top = floor((rowHeight - height) * 0.5)
            return point.y >= top && point.y < top + height
        }

        var x = frames.descX
        for badge in row.badges.prefix(maxBadges) {
            if x >= frames.descMaxX { break }
            let font = badge.isCurrent ? captionBoldFont : captionSemiboldFont
            let rawSize = (badge.label as NSString).size(withAttributes: [.font: font])
            let textW = min(ceil(rawSize.width), Sizing.refBadgeMaxWidth)
            let iconSize = baseSymbol(badgeIconName(for: badge), config: badgeIconConfig)?.size ?? CGSize(width: 10, height: 10)
            let pillW = 7 + iconSize.width + 4 + textW + 7
            if point.x >= x && point.x <= x + pillW {
                guard containsY(max(ceil(rawSize.height), iconSize.height) + 5) else { return nil }
                return (.badge(badge), x, min(x + pillW, frames.descMaxX))
            }
            x += pillW

            for remote in badge.remotes {
                x += 4
                if x >= frames.descMaxX { break }
                let rSize = (remote as NSString).size(withAttributes: [.font: microMediumFont])
                let rw = ceil(rSize.width) + 10
                if point.x >= x && point.x <= x + rw {
                    guard containsY(ceil(rSize.height) + 3) else { return nil }
                    return (.remote(remote, of: badge), x, min(x + rw, frames.descMaxX))
                }
                x += rw
            }
            x += 6
        }

        if row.badges.count > maxBadges && x < frames.descMaxX {
            let overflow = "+\(row.badges.count - maxBadges)" as NSString
            let size = overflow.size(withAttributes: [.font: labelSemiboldFont])
            if point.x >= x && point.x <= x + ceil(size.width) { return (.overflow, x, x + ceil(size.width)) }
        }
        return nil
    }

    static func toolTip(at point: CGPoint, row: CommitRowModel, columns: ColumnLayout, rowWidth: CGFloat) -> String? {
        switch badgeHit(at: point, row: row, columns: columns, rowWidth: rowWidth) {
        case .badge(let badge):
            badge.kind == .head || badge.isCurrent ? nil : "Double-click to check out “\(badge.label)”"
        case .remote(let remote, _):
            "Also on remote “\(remote)”"
        case .overflow:
            row.badges.dropFirst(maxBadges).map(\.label).joined(separator: "\n")
        case nil:
            nil
        }
    }

    // MARK: Helpers

    private static func drawSingleLine(
        _ string: String,
        font: NSFont,
        color: NSColor,
        x: CGFloat,
        width: CGFloat,
        rowHeight: CGFloat,
        truncation: CTLineTruncationType = .end,
        in ctx: CGContext
    ) {
        guard width > 0, !string.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
        ]
        let fullLine = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attrs))
        let lineWidth = CTLineGetTypographicBounds(fullLine, nil, nil, nil)
        let line: CTLine
        if lineWidth > width {
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attrs))
            line = CTLineCreateTruncatedLine(fullLine, Double(width), truncation, ellipsis) ?? fullLine
        } else {
            line = fullLine
        }
        // Optical vertical center in a flipped CoreGraphics context.
        let baselineY = floor(rowHeight * 0.5 + (font.ascender + font.descender) * 0.5)
        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: x, y: baselineY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private static func badgeIconName(for badge: RefBadge) -> String {
        switch badge.kind {
        case .local: badge.isCurrent ? "checkmark" : "arrow.triangle.branch"
        case .remote: "cloud.fill"
        case .tag: "tag.fill"
        case .head: "location.fill"
        }
    }

    private static func badgeForeground(for badge: RefBadge) -> NSColor {
        switch badge.kind {
        case .local, .head: .white
        case .remote: NSColor.white.withAlphaComponent(0.92)
        case .tag: NSColor.labelColor.withAlphaComponent(0.85)
        }
    }

    private static func badgeBackground(for badge: RefBadge, laneColor: NSColor) -> NSColor {
        switch badge.kind {
        case .local, .head: laneColor
        case .remote: laneColor.withAlphaComponent(0.62)
        case .tag: NSColor.systemYellow.withAlphaComponent(0.28)
        }
    }

    private static func badgeStroke(for badge: RefBadge, laneColor: NSColor) -> NSColor {
        switch badge.kind {
        case .local, .head: NSColor.white.withAlphaComponent(0.18)
        case .remote: laneColor.withAlphaComponent(0.9)
        case .tag: NSColor.systemYellow.withAlphaComponent(0.55)
        }
    }

    private static func baseSymbol(_ name: String, config: NSImage.SymbolConfiguration) -> NSImage? {
        let key = "\(name):\(config.hashValue)"
        if let cached = symbolCache[key] { return cached }
        guard let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(config) else { return nil }
        symbolCache[key] = img
        return img
    }

    private static func tintedSymbol(_ name: String, config: NSImage.SymbolConfiguration, color: NSColor) -> NSImage? {
        guard let base = baseSymbol(name, config: config) else { return nil }
        let palette = NSImage.SymbolConfiguration(paletteColors: [color])
        return base.withSymbolConfiguration(palette) ?? base
    }

    private static func cachedAvatar(email: String, initials: String, colorIndex: Int, scale: CGFloat) -> CGImage? {
        let intScale = max(1, Int(scale.rounded()))
        let paletteCount = Palette.laneNSColors.count
        let wrappedColor = ((colorIndex % paletteCount) + paletteCount) % paletteCount
        let picture = AvatarStore.shared.image(for: email)
        let key = AvatarKey(initials: initials, colorIndex: wrappedColor, scale: intScale,
                            picture: picture.map(ObjectIdentifier.init))
        if let cached = avatarCache[key] { return cached }

        let size: CGFloat = 16
        let px = Int(size) * intScale
        guard let ctx = CGContext(
            data: nil,
            width: px,
            height: px,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ) else { return nil }

        // Draw in standard bottom-up CG coordinates (we flip on blit in our flipped view).
        ctx.scaleBy(x: CGFloat(intScale), y: CGFloat(intScale))
        let circle = CGRect(x: 0, y: 0, width: size, height: size)
        ctx.addEllipse(in: circle)
        ctx.clip()

        if let picture {
            ctx.interpolationQuality = .high
            ctx.draw(picture, in: circle)
            guard let img = ctx.makeImage() else { return nil }
            if avatarCache.count >= 256 { avatarCache.removeAll(keepingCapacity: true) }
            avatarCache[key] = img
            return img
        }

        let lane = Palette.laneNSColor(wrappedColor)
        let colors = [lane.withAlphaComponent(0.9).cgColor, lane.withAlphaComponent(0.6).cgColor] as CFArray
        if let grad = CGGradient(colorsSpace: colorSpace, colors: colors, locations: [0, 1]) {
            // Top (y = size) is 0.9, bottom (y = 0) is 0.6 in CG bottom-up coordinates.
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: size * 0.5, y: size),
                end: CGPoint(x: size * 0.5, y: 0),
                options: []
            )
        }

        let prev = NSGraphicsContext.current
        let nsCtx = NSGraphicsContext(cgContext: ctx, flipped: false)
        NSGraphicsContext.current = nsCtx
        let str = initials as NSString
        let attrs: [NSAttributedString.Key: Any] = [
            .font: avatarFont,
            .foregroundColor: NSColor.white,
        ]
        let textSize = str.size(withAttributes: attrs)
        str.draw(
            at: CGPoint(x: (size - textSize.width) * 0.5, y: (size - textSize.height) * 0.5),
            withAttributes: attrs
        )
        NSGraphicsContext.current = prev

        guard let img = ctx.makeImage() else { return nil }
        if avatarCache.count >= 256 { avatarCache.removeAll(keepingCapacity: true) }
        avatarCache[key] = img
        return img
    }
}
