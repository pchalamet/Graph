import SwiftUI
import AppKit

// MARK: - Metrics / models

enum GraphMetrics {
    static let rowHeight: CGFloat = 26
    static let laneWidth: CGFloat = 14
    static let padding: CGFloat = 10
    static let maxVisibleLanes = 14
    static let dateWidth: CGFloat = 132
    static let authorWidth: CGFloat = 150
    static let commitWidth: CGFloat = 78

    static func graphWidth(lanes: Int) -> CGFloat {
        max(56, padding * 2 + CGFloat(min(max(lanes, 1), maxVisibleLanes)) * laneWidth)
    }
    static func x(_ lane: Int) -> CGFloat { padding + (CGFloat(lane) + 0.5) * laneWidth }
}

/// Everything a row needs, computed once per history reload (no per-row formatting or filtering at scroll time).
struct CommitRowModel: Identifiable, Equatable, Sendable {
    var id: String { commit.id }
    let commit: Commit
    let layout: GraphRow
    let dateText: String
    let badges: [RefBadge]
    let isHead: Bool
    let searchKey: String
    let authorInitials: String
    let authorColorIndex: Int

    var laneColor: Color { Palette.lane(layout.colorIndex) }

    /// Derived fields (`searchKey`, `authorInitials`, `authorColorIndex`) are determined by `commit`,
    /// so they are omitted from equality checks.
    static func == (a: CommitRowModel, b: CommitRowModel) -> Bool {
        a.commit == b.commit && a.layout == b.layout && a.isHead == b.isHead
            && a.dateText == b.dateText && a.badges == b.badges
    }
}

/// Coarse list width, so column visibility changes at thresholds instead of every resize frame.
private enum ListTier {
    case narrow, medium, wide
    init(width: CGFloat) { self = width > 700 ? .wide : width > 520 ? .medium : .narrow }
}

private struct WidthTiers: Equatable {
    let list: ListTier
    let header: Int
}

private struct NamePrompt {
    enum Kind { case branch, tag }
    let kind: Kind
    let sha: String
    var title: String { kind == .branch ? "Create Branch" : "Create Tag" }
    var message: String { "At commit \(sha.prefix(8))" }
}

/// Display-ready history of one repository (row models, lane layout, id index). Built off the main thread and
/// cached on `RepositoryStore`, so a tab that is switched back to shows its rows in the first frame.
struct HistoryModel: Sendable {
    var rows: [CommitRowModel] = []
    var maxLanes = 1
    var indexByID: [String: Int] = [:]
    /// HEAD the rows were built for (it decides which row carries the HEAD badge).
    var head: String?

    static let empty = HistoryModel()

    static func build(commits: [Commit], head: String?, paletteSize: Int) -> HistoryModel {
        let layout = GraphLayout.compute(commits, paletteSize: paletteSize)
        // A local formatter: `DateFormatter` is not thread-safe to share, and this runs off the main thread.
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM yyyy HH:mm"
        var models: [CommitRowModel] = []
        models.reserveCapacity(commits.count)
        var index: [String: Int] = [:]
        index.reserveCapacity(commits.count)
        for (i, c) in commits.enumerated() {
            let isHead = c.id == head
            models.append(CommitRowModel(
                commit: c,
                layout: layout.rows[i],
                dateText: formatter.string(from: c.date),
                badges: RefBadge.make(from: c.refs, isHead: isHead),
                isHead: isHead,
                searchKey: "\(c.subject) \(c.authorName) \(c.authorEmail) \(c.id)".lowercased(),
                authorInitials: AvatarView.initials(for: c.authorName),
                authorColorIndex: AvatarView.colorIndex(for: c.authorName)))
            index[c.id] = i
        }
        return HistoryModel(rows: models, maxLanes: layout.maxLanes, indexByID: index, head: head)
    }
}

// MARK: - Main view

struct CommitGraphView: View {
    @Bindable var store: RepositoryStore

    @State private var scrollRequest: ScrollRequest?
    /// Which selection this view itself made. A plain reference, not `@State`: it is written on every selection change
    /// and nothing renders it, so it must not invalidate `body`.
    @State private var selectionMemo = SelectionMemo()
    @State private var pendingTarget: String?
    @State private var focusListToken = 0

    @State private var namePrompt: NamePrompt?
    @State private var nameInput = ""
    @State private var showNamePrompt = false
    @State private var hardResetTarget: Commit?
    @State private var showHardReset = false
    /// A drop that moves a branch off commits it holds: confirmed first.
    @State private var pendingBranchMove: BranchMove?
    @State private var detachTarget: Commit?
    @State private var showDetachConfirm = false
    @State private var showSearchFilters = false

    /// Width tiers, updated only when a threshold is crossed (never per resize frame).
    @State private var listTier = ListTier.wide
    @State private var headerTier = 0
    @AppStorage(CommitInspectorStyle.storageKey) private var inspectorStyle = CommitInspectorStyle.rightPanel

    @FocusState private var searchFocused: Bool

    private var internalSelection: String? {
        get { selectionMemo.id }
        nonmutating set { selectionMemo.id = newValue }
    }
    private var rows: [CommitRowModel] { store.history.rows }
    private var maxLanes: Int { store.history.maxLanes }
    private var indexByID: [String: Int] { store.history.indexByID }

    var body: some View {
        let isServerMode = store.historySearch.requiresServerSearch
        let projection = store.sessionState.history.resolveProjection(
            history: store.history,
            historyVersion: store.historyVersion,
            searchText: store.searchText,
            serverHistory: isServerMode ? (store.serverSearchHistory ?? .empty) : nil,
            serverVersion: store.serverSearchVersion
        )
        let cols = columns(isSearching: projection.isSearching || isServerMode)

        VStack(spacing: 0) {
            headerBar(displayedCount: projection.commits.count, totalCount: rows.count, isSearching: projection.isSearching || isServerMode)
            if isServerMode || (!store.searchText.trimmingCharacters(in: .whitespaces).isEmpty && rows.count >= HistorySettings.limit()) {
                Divider()
                activeSearchBar(displayedCount: projection.commits.count, totalCount: rows.count, isServerMode: isServerMode)
            }
            SelectedPairHost(store: store) { first, second in
                Divider()
                compareSelectionBar(first: first, second: second)
            }
            Divider()
            VStack(spacing: 0) {
                if let preview = store.commitPreview {
                    previewHeader(preview)
                } else {
                    columnHeader(cols)
                }
                Divider()
                content(projection: projection, cols: cols)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: WidthTiers.self) {
            WidthTiers(list: ListTier(width: $0.size.width), header: Self.headerTier(for: $0.size.width))
        } action: { tiers in
            // Hop out of the layout pass before touching observable state.
            Task { @MainActor in
                listTier = tiers.list
                headerTier = tiers.header
            }
        }
        .background(Palette.surface)
        .task {
            selectionMemo.id = store.selectedCommitID
            historyDidChange()
            handleSidebar(store.sidebarSelection)
        }
        .onChange(of: store.id) { _, _ in
            pendingTarget = nil
            scrollRequest = nil
            selectionMemo.id = store.selectedCommitID
            historyDidChange()
            handleSidebar(store.sidebarSelection)
        }
        .onChange(of: store.historyVersion) { _, _ in historyDidChange() }
        .background {
            // Keep `selectedCommitID` and `sidebarSelection` observation out of `CommitGraphView.body` so
            // selecting commits or switching History ↔ Changes never re-evaluates the header bar or column header.
            SelectionWatcher(store: store) { id in
                syncInspectorAccent()
                guard let id else { return }
                if id == internalSelection { return }
                scrollRequest = ScrollRequest(id: id)
            }
            SidebarSelectionWatcher(store: store) { sel in
                handleSidebar(sel)
            }
        }
        .onChange(of: store.branchFilter) { _, _ in Task { await store.reloadCommits() } }
        .onChange(of: store.showRemoteBranches) { _, _ in Task { await store.reloadCommits() } }
        .onChange(of: store.focusSearchToken) { _, _ in searchFocused = true }
        .onChange(of: store.jumpToHeadToken) { _, _ in if let head = store.headSHA { reveal(head) } }
        .onChange(of: store.refs) { _, refs in
            if let f = store.branchFilter, !refs.contains(where: { $0.kind == .localBranch && $0.name == f }) {
                store.branchFilter = nil
            }
        }
        .alert(namePrompt?.title ?? "", isPresented: $showNamePrompt) {
            TextField("Name", text: $nameInput)
            Button("Create") { commitNamePrompt() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(namePrompt?.message ?? "")
        }
        .alert("Check Out Commit?", isPresented: $showDetachConfirm) {
            Button("Check Out") {
                if let c = detachTarget { Task { await store.checkout(.detached(c.id)) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This detaches HEAD at \(detachTarget?.shortID ?? ""). Commits you make there belong to no branch until you create one.")
        }
        .alert("Hard Reset?", isPresented: $showHardReset) {
            Button("Reset Hard", role: .destructive) {
                if let c = hardResetTarget {
                    Task { await store.reset(to: c.id, mode: "--hard") }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This moves the current branch to \(hardResetTarget?.shortID ?? "") and discards all uncommitted changes. You can recover the previous commit from Reflog.")
        }
        .modifier(BranchMoveConfirmation(pending: $pendingBranchMove, store: store))
    }

    // MARK: Header bar

    private func headerBar(displayedCount: Int, totalCount: Int, isSearching: Bool) -> some View {
        headerRow(
            showLabel: headerTier == 0,
            showCount: headerTier <= 1,
            searchWidth: [250, 200, 160, nil][min(headerTier, 3)],
            compactToggle: headerTier >= 3,
            displayedCount: displayedCount,
            totalCount: totalCount,
            isSearching: isSearching
        )
        .padding(.leading, Spacing.xl)
        .padding(.trailing, Spacing.xxl)
        .padding(.vertical, Spacing.s)
        .background(Palette.surface)
        .fixedSize(horizontal: false, vertical: true)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
    }

    private static func headerTier(for width: CGFloat) -> Int {
        width >= 920 ? 0 : width >= 740 ? 1 : width >= 620 ? 2 : 3
    }

    private func headerRow(
        showLabel: Bool,
        showCount: Bool,
        searchWidth: CGFloat?,
        compactToggle: Bool,
        displayedCount: Int,
        totalCount: Int,
        isSearching: Bool
    ) -> some View {
        HStack(spacing: Spacing.m) {
            BranchFilterMenu(store: store)

            RemoteBranchesButton(
                isOn: $store.showRemoteBranches,
                disabled: store.branchFilter != nil,
                showLabel: showLabel,
                compact: compactToggle
            )

            Spacer(minLength: Spacing.m)

            if (store.isLoading || !store.hasLoadedOnce) && totalCount == 0 {
                ProgressView().controlSize(.small)
            } else if showCount {
                let countText: String = if store.historySearch.requiresServerSearch {
                    store.isSearchingHistory ? "Searching…" : "\(displayedCount) match\(displayedCount == 1 ? "" : "es")"
                } else {
                    isSearching ? "\(displayedCount) of \(totalCount)" : "\(totalCount) commits"
                }
                Text(verbatim: countText)
                    .appFont(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .fixedSize()
            }

            searchField(width: searchWidth)

            filterButton
            InspectorStyleToggle(current: $inspectorStyle) {
                if !store.showCommitInspector || !store.hasSelectedCommit { store.toggleRightInspector() }
            }
        }
    }

    private func searchField(width: CGFloat?) -> some View {
        let mode = store.historySearch.mode
        return HStack(spacing: Spacing.s) {
            Menu {
                ForEach(HistorySearchMode.allCases) { option in
                    Button {
                        store.setHistorySearchMode(option)
                        searchFocused = true
                    } label: {
                        if option == mode {
                            Label(option.title, systemImage: "checkmark")
                        } else {
                            Label(option.title, systemImage: option.symbol)
                        }
                    }
                }
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: mode.symbol)
                        .appFont(.caption)
                        .foregroundStyle(mode.isServerOnly ? Palette.accent : .secondary)
                    if mode.isServerOnly {
                        Text(mode.shortBadge)
                            .appFont(.micro, .semibold, design: mode == .content || mode == .regex ? .monospaced : .default)
                            .foregroundStyle(Palette.accent)
                            .fixedSize()
                    }
                    Image(systemName: "chevron.down")
                        .appFont(.nano, .semibold)
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .pointingHandCursor()
            .help("Search Mode: \(mode.title)")

            TextField(mode.placeholder, text: $store.searchText)
                .textFieldStyle(.plain)
                .appFont(.control)
                .focused($searchFocused)
                .onSubmit {
                    store.triggerFullHistorySearch()
                }
                .onKeyPress(.escape) {
                    if store.historySearch.isActive || store.historySearch.mode != .quick {
                        store.clearHistorySearch()
                    } else {
                        searchFocused = false
                        focusListToken &+= 1
                    }
                    return .handled
                }

            if store.isSearchingHistory {
                ProgressView()
                    .controlSize(.mini)
                    .scaleEffect(0.75)
            } else if !store.searchText.isEmpty || mode != .quick {
                Button { store.clearHistorySearch() } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .pointingHandCursor()
            }
        }
        .padding(.horizontal, Spacing.l).padding(.vertical, 5)
        .frame(width: width.map { $0 + (mode.isServerOnly ? 32 : 12) })
        .frame(minWidth: width == nil ? 140 : nil)
        .glassCapsule()
        .help("Search commits (⌘F). Press Return to search full Git history.")
    }

    private var filterButton: some View {
        let count = store.historySearch.activeFilterCount
        return Button {
            showSearchFilters.toggle()
        } label: {
            HStack(spacing: Spacing.xxs) {
                Image(systemName: count > 0 ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
                    .appFont(.control)
                    .foregroundStyle(count > 0 ? Palette.accent : .secondary)
                if count > 0 {
                    Text("\(count)")
                        .appFont(.micro, .semibold)
                        .monospacedDigit()
                        .foregroundStyle(Palette.accent)
                }
            }
            .padding(.horizontal, Spacing.s)
            .padding(.vertical, Spacing.xs + 1)
            .background(count > 0 ? Palette.accent.opacity(0.14) : Color.primary.opacity(0.06), in: Capsule())
            .overlay(Capsule().strokeBorder(count > 0 ? Palette.accent.opacity(0.32) : Color.primary.opacity(0.10), lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .pointingHandCursor()
        .help("History Search Filters (author, path, date range)")
        .popover(isPresented: $showSearchFilters, arrowEdge: .bottom) {
            HistorySearchFilterPopover(store: store, onDismiss: { showSearchFilters = false })
        }
    }

    private func activeSearchBar(displayedCount: Int, totalCount: Int, isServerMode: Bool) -> some View {
        let q = store.historySearch
        return HStack(spacing: Spacing.m) {
            if isServerMode {
                ScrollView(.horizontal) {
                    HStack(spacing: Spacing.s) {
                        Label(q.mode == .quick ? "Full History" : q.mode.title, systemImage: q.mode.symbol)
                            .appFont(.micro, .semibold)
                            .foregroundStyle(Palette.accent)
                            .padding(.horizontal, Spacing.m)
                            .padding(.vertical, Spacing.xxs)
                            .background(Palette.accent.opacity(0.14), in: Capsule())

                        if !q.trimmedAuthor.isEmpty {
                            removableFilterChip("Author: \(q.trimmedAuthor)") {
                                store.historySearch.authorFilter = ""
                                store.scheduleHistorySearch(immediate: true)
                            }
                        }
                        if !q.trimmedPath.isEmpty {
                            removableFilterChip("Path: \(q.trimmedPath)") {
                                store.historySearch.pathFilter = ""
                                store.scheduleHistorySearch(immediate: true)
                            }
                        }
                        if let since = q.sinceDate {
                            removableFilterChip("After: \(since.shortGraphDate)") {
                                store.historySearch.sinceDate = nil
                                store.scheduleHistorySearch(immediate: true)
                            }
                        }
                        if let until = q.untilDate {
                            removableFilterChip("Before: \(until.shortGraphDate)") {
                                store.historySearch.untilDate = nil
                                store.scheduleHistorySearch(immediate: true)
                            }
                        }
                        if q.caseSensitive {
                            removableFilterChip("Case Sensitive") {
                                store.historySearch.caseSensitive = false
                                store.scheduleHistorySearch(immediate: true)
                            }
                        }
                    }
                }
                .scrollIndicators(.never)

                Spacer(minLength: Spacing.s)

                if let err = store.historySearchError {
                    Text(err)
                        .appFont(.caption)
                        .foregroundStyle(Palette.critical)
                        .lineLimit(1)
                } else if store.isSearchingHistory {
                    Text("Searching full repository history…")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text(displayedCount >= q.limit
                         ? "Showing first \(displayedCount) matches"
                         : "\(displayedCount) match\(displayedCount == 1 ? "" : "es") in full history")
                        .appFont(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }

                Button("Clear") {
                    store.clearHistorySearch()
                }
                .glassButtonStyle()
                .controlSize(.small)
                .pointingHandCursor()
            } else {
                Text("Searching \(totalCount) loaded commits")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button {
                    store.triggerFullHistorySearch()
                } label: {
                    Label("Search Full History (↵)", systemImage: "sparkle.magnifyingglass")
                        .appFont(.caption, .medium)
                }
                .glassButtonStyle()
                .controlSize(.small)
                .pointingHandCursor()
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.s)
        .background(Palette.surface)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
    }

    private func removableFilterChip(_ label: String, onRemove: @escaping () -> Void) -> some View {
        HStack(spacing: Spacing.xs) {
            Text(label)
                .appFont(.micro, .medium)
                .lineLimit(1)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .appFont(.nano, .bold)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.xxs)
        .background(Color.primary.opacity(0.07), in: Capsule())
    }

    // MARK: Columns

    private func columns(isSearching: Bool) -> ColumnLayout {
        ColumnLayout(showGraph: !isSearching,
                     graphWidth: GraphMetrics.graphWidth(lanes: maxLanes),
                     showDate: listTier != .narrow,
                     showAuthor: listTier == .wide)
    }

    private func previewHeader(_ request: DiffWindowRequest) -> some View {
        HStack(spacing: 10) {
            Button {
                store.commitPreview = nil
                focusListToken += 1
            } label: {
                Label("History", systemImage: "chevron.left")
            }
            .help("Back to History (Esc)")
            .keyboardShortcut(store.isShowingHistory ? .cancelAction : nil)
            Divider().frame(height: 14)
            Text(request.source.path).appFont(.control, .medium).lineLimit(1).truncationMode(.middle)
            Spacer()
            Button { store.diffRequest = request } label: { Image(systemName: "arrow.up.forward.app") }
                .help("Open in Separate Window")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 12)
        .frame(height: GraphMetrics.rowHeight)
    }

    private func columnHeader(_ cols: ColumnLayout) -> some View {
        HStack(spacing: 0) {
            if cols.showGraph { headerCell("Graph").frame(width: cols.graphWidth, alignment: .leading).padding(.leading, 0) }
            headerCell("Description").padding(.leading, cols.showGraph ? 4 : 14).frame(maxWidth: .infinity, alignment: .leading)
            if cols.showDate { headerCell("Date").frame(width: GraphMetrics.dateWidth, alignment: .leading) }
            if cols.showAuthor { headerCell("Author").frame(width: GraphMetrics.authorWidth, alignment: .leading) }
            headerCell("Commit").frame(width: GraphMetrics.commitWidth, alignment: .leading)
        }
        .padding(.trailing, 14)
        .frame(height: 24)
        .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
        .clipped()
        .background(Palette.surface)
    }

    private func headerCell(_ title: String) -> some View {
        Text(title)
            .appFont(.caption, .semibold)
            .foregroundStyle(.secondary)
            .padding(.leading, title == "Graph" ? 12 : 0)
    }

    // MARK: List

    @ViewBuilder
    private func content(projection: CommitGraphProjection, cols: ColumnLayout) -> some View {
        if rows.isEmpty {
            if store.isLoading || !store.hasLoadedOnce {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("No Commits", systemImage: "point.topleft.down.to.point.bottomright.curvepath",
                                       description: Text("This repository has no commits yet."))
            }
        } else if let error = store.historySearchError {
            ContentUnavailableView("Search Failed", systemImage: "exclamationmark.triangle",
                                   description: Text(error))
        } else if store.isSearchingHistory && projection.commits.isEmpty {
            VStack(spacing: Spacing.m) {
                ProgressView()
                Text("Searching repository history…")
                    .appFont(.control)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if projection.commits.isEmpty {
            ContentUnavailableView {
                Label("No Matching Commits", systemImage: "magnifyingglass")
            } description: {
                if store.historySearch.requiresServerSearch {
                    Text("No commits matched your search across the repository history.")
                } else {
                    Text("No matches for “\(store.searchText)” in the \(rows.count) loaded commits.")
                }
            } actions: {
                if !store.historySearch.requiresServerSearch && !store.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                    Button("Search Full History") {
                        store.triggerFullHistorySearch()
                    }
                    .glassButtonStyle(prominent: true)
                    .pointingHandCursor()
                }
                Button("Clear Search") {
                    store.clearHistorySearch()
                }
                .glassButtonStyle()
                .pointingHandCursor()
            }
        } else {
            CommitGraphListHost(
                store: store,
                projection: projection,
                columns: cols,
                scrollRequest: scrollRequest,
                focusListToken: focusListToken,
                actions: tableActions(commits: projection.commits)
            )
        }
    }

    private func tableActions(commits: [CommitRowModel]) -> CommitGraphTableActions {
        CommitGraphTableActions(
            onSelectUncommitted: { store.sidebarSelection = .changes },
            onClickCommit: { id in
                if inspectorStyle == .bottomPanel && store.selectedCommitID == id && store.showCommitInspector {
                    store.secondarySelectedCommitID = nil
                    store.showCommitInspector = false
                } else {
                    select(id)
                }
            },
            onCommandClickCommit: { commandSelect($0) },
            onMoveSelection: { id in
                store.secondarySelectedCommitID = nil
                internalSelection = id
                store.selectedCommitID = id
            },
            onToggleInspectorOrSelectFirst: {
                if store.selectedCommitID == nil, let first = commits.first {
                    select(first.id)
                } else {
                    store.showCommitInspector.toggle()
                }
            },
            onEscape: {
                if store.commitPreview != nil {
                    store.commitPreview = nil
                    return true
                }
                if store.secondarySelectedCommitID != nil {
                    store.secondarySelectedCommitID = nil
                    return true
                }
                if store.showCommitInspector {
                    store.showCommitInspector = false
                    return true
                }
                guard store.selectedCommitID != nil else { return false }
                store.selectedCommitID = nil
                return true
            },
            onCheckoutDetached: { commit in
                detachTarget = commit
                showDetachConfirm = true
            },
            onCheckoutBadge: { checkout($0, on: $1) },
            onBranchBadgeAction: { performBranchBadgeAction($0, on: $1) },
            onCreateBranch: { prompt(.branch, $0) },
            onCreateTag: { prompt(.tag, $0) },
            onCherryPick: { commit in
                let sha = commit.id
                run("Cherry-picking…", success: "Cherry-picked \(commit.shortID)") { try await $0.cherryPick(sha) }
            },
            onRevert: { commit in
                let sha = commit.id
                run("Reverting…", success: "Reverted \(commit.shortID)") { try await $0.revert(sha) }
            },
            onReviewMerge: { store.presentMergeReview(.commit($0.id)) },
            onReset: { commit, mode in
                Task { await store.reset(to: commit.id, mode: mode) }
            },
            onHardReset: { commit in
                hardResetTarget = commit
                showHardReset = true
            },
            onUndoLastCommit: {
                Task { await store.undoLastCommit() }
            },
            onInteractiveRebase: { commit in
                startInteractiveRebase(for: commit, mode: .interactive)
            },
            onRewordCommit: { commit in
                startInteractiveRebase(for: commit, mode: .reword)
            },
            onSquashCommit: { commit in
                startInteractiveRebase(for: commit, mode: .squash)
            },
            onDropCommit: { commit in
                startInteractiveRebase(for: commit, mode: .drop)
            },
            onRebaseOnto: { commit in
                store.presentRebaseOnto(upstream: commit.id)
            },
            onCopyPatch: { commit, mailbox in
                Task { await store.copyPatch(for: commit, style: mailbox ? .mailbox : .diff) }
            },
            onSavePatch: { commit in
                Task { await store.savePatch(for: commit) }
            },
            onSavePatchSeries: { commit in
                Task { await store.savePatchSeries(from: commit) }
            },
            onCompareTwoCommits: { a, b in compareCommits(a, b) },
            onCompareWithHead: { commit in
                guard let head = store.headSHA else { return }
                let headLabel = store.status.branch ?? String(head.prefix(8))
                store.openCompare(baseRef: commit.id, baseLabel: commit.shortID, targetRef: head, targetLabel: headLabel)
            },
            onCompareWithWorkingTree: { commit in
                store.openCompare(baseRef: commit.id, baseLabel: commit.shortID, targetRef: "", targetLabel: "Working Copy")
            },
            onCopy: { copy($0) },
            browser: CommitBrowser(store: store),
            dropContext: { store.graphDropContext },
            dropFacts: { item, target in await store.graphDropFacts(for: item, on: target) },
            onDropAction: { performDrop($0) }
        )
    }

    // MARK: Drag and drop

    /// Runs what was picked in the drop menu, through the same store calls as the context menus.
    private func performDrop(_ action: GraphDropAction) {
        switch action.kind {
        case let .merge(source, into, checkoutFirst, noFastForward):
            Task {
                if checkoutFirst {
                    await store.checkoutThen(into) { await store.merge(source, noFastForward: noFastForward) }
                } else {
                    await store.merge(source, noFastForward: noFastForward)
                }
            }
        case .fastForwardCurrent(let source):
            Task { await store.merge(source, fastForwardOnly: true) }
        case let .fastForwardBranch(name, toSHA, fromSHA, sourceLabel):
            Task { await store.moveBranch(name, to: toSHA, from: fromSHA, success: "Fast-forwarded \(name) to \(sourceLabel)") }
        case let .rebase(branch, onto, checkoutFirst):
            Task {
                if checkoutFirst {
                    await store.checkoutThen(branch) { await store.rebase(onto: onto) }
                } else {
                    await store.rebase(onto: onto)
                }
            }
        case let .moveBranch(name, toSHA, fromSHA, losesCommits):
            if losesCommits {
                pendingBranchMove = BranchMove(name: name, toSHA: toSHA, fromSHA: fromSHA)
            } else {
                Task { await store.moveBranch(name, to: toSHA, from: fromSHA) }
            }
        case let .resetCurrent(sha, mode):
            if mode == "--hard" {
                guard let commit = store.commits.first(where: { $0.id == sha }) else { return }
                hardResetTarget = commit
                showHardReset = true
            } else {
                Task { await store.reset(to: sha, mode: mode) }
            }
        case let .cherryPick(sha, onto, checkoutFirst):
            Task {
                if checkoutFirst, let onto {
                    await store.checkoutThen(onto) { await store.cherryPick(sha) }
                } else {
                    await store.cherryPick(sha)
                }
            }
        case .revert(let sha):
            Task { await store.revert(sha) }
        case let .push(branch, remote):
            Task { await store.push(branch: branch, to: remote) }
        case let .compare(a, b):
            compareCommits(a, b)
        case .note:
            break
        }
    }

    // MARK: Checkout

    /// Double click on a ref badge. Tags detach HEAD, so they go through the same confirmation as the context menu.
    private func checkout(_ badge: RefBadge, on commit: Commit) {
        switch badge.kind {
        case .local:
            if !badge.isCurrent { Task { await store.checkout(.local(badge.label)) } }
        case .remote:
            if let ref = commit.refs.first(where: { $0.id == badge.id }) {
                Task { await store.checkoutRemoteBranch(ref) }
            }
        case .tag:
            detachTarget = commit
            showDetachConfirm = true
        case .head:
            break
        }
    }

    private func performBranchBadgeAction(_ action: BranchBadgeAction, on branch: GitRef) {
        guard let ref = store.refs.first(where: { $0.id == branch.id }) else { return }
        let name = ref.name
        switch action {
        case .checkout:
            if ref.kind == .remoteBranch {
                Task { await store.checkoutRemoteBranch(ref) }
            } else if !ref.isCurrent {
                Task { await store.checkout(.local(name)) }
            }
        case .worktree:
            if ref.kind == .remoteBranch {
                store.reviewInNewWorktree(ref)
            } else if ref.isCheckedOutElsewhere, let path = ref.worktreePath {
                store.openWorktree(at: path)
            } else if !ref.isCurrent {
                store.presentNewWorktree(.branch(name))
            }
        case .merge:
            guard !ref.isCurrent else { return }
            Task { await store.merge(name) }
        case .previewMerge:
            store.presentMergePreview(source: ref.fullName)
        case .rebase:
            guard !ref.isCurrent else { return }
            Task { await store.rebase(onto: name) }
        case .compare:
            guard let head = store.headSHA else { return }
            store.openCompare(baseRef: ref.fullName, baseLabel: name, targetRef: "HEAD",
                              targetLabel: store.status.branch ?? String(head.prefix(8)), mode: .threeDot)
        case .rename:
            store.presentRenameBranch(ref)
        case .push:
            Task { await store.push(setUpstream: name) }
        case .delete:
            guard !ref.isCurrent, !ref.isCheckedOutElsewhere else { return }
            store.branchToDelete = ref
        }
    }

    // MARK: Selection / navigation

    private func select(_ id: String) {
        store.secondarySelectedCommitID = nil
        internalSelection = id
        store.selectedCommitID = id
        store.showCommitInspector = true
    }

    private func commandSelect(_ id: String) {
        if store.selectedCommitID == nil {
            select(id)
            return
        }
        if store.selectedCommitID == id {
            if let second = store.secondarySelectedCommitID {
                store.selectedCommitID = second
                store.secondarySelectedCommitID = nil
            } else {
                store.selectedCommitID = nil
            }
            return
        }
        if store.secondarySelectedCommitID == id {
            store.secondarySelectedCommitID = nil
        } else {
            store.secondarySelectedCommitID = id
        }
    }

    private enum RebaseShortcutMode { case interactive, reword, squash, drop }

    private func startInteractiveRebase(for commit: Commit, mode: RebaseShortcutMode) {
        guard let head = store.headSHA else { return }
        Task {
            let isAnc = (try? await store.repo.isAncestor(commit.id, of: head)) ?? false
            guard isAnc else {
                store.info("Select a commit on the current branch’s history to rebase.")
                return
            }
            switch mode {
            case .interactive:
                // When user picks HEAD itself, start from its parent so HEAD is included in the list.
                let base = commit.id == head ? commit.parents.first : commit.id
                store.presentInteractiveRebase(.interactive(baseSHA: base))
            case .reword:
                store.presentInteractiveRebase(.reword(commitSHA: commit.id, baseSHA: commit.parents.first))
            case .squash:
                guard let parent = commit.parents.first else {
                    store.info("The root commit has no parent to squash into.")
                    return
                }
                let grandParent = try? await store.repo.commit(parent)?.parents.first
                store.presentInteractiveRebase(.squash(commitSHA: commit.id, baseSHA: grandParent))
            case .drop:
                store.presentInteractiveRebase(.drop(commitSHA: commit.id, baseSHA: commit.parents.first))
            }
        }
    }

    private func compareCommits(_ first: String, _ second: String) {
        // Order older commit as A (base) and newer commit as B (target) using history row order (newest is index 0).
        let idxA = indexByID[first] ?? 0
        let idxB = indexByID[second] ?? 0
        let (base, target) = idxA > idxB ? (first, second) : (second, first)
        store.openCompare(
            baseRef: base,
            baseLabel: String(base.prefix(8)),
            targetRef: target,
            targetLabel: String(target.prefix(8))
        )
    }

    private func compareSelectionBar(first: String, second: String) -> some View {
        let idxA = indexByID[first] ?? 0
        let idxB = indexByID[second] ?? 0
        let (base, target) = idxA > idxB ? (first, second) : (second, first)
        return HStack(spacing: Spacing.m) {
            Image(systemName: "arrow.left.arrow.right")
                .appFont(.caption, .semibold)
                .foregroundStyle(Palette.accent)
            Text("2 commits selected:")
                .appFont(.control, .medium)
            Text("\(String(base.prefix(8))) → \(String(target.prefix(8)))")
                .appFont(.control, .semibold, design: .monospaced)
            Spacer()
            Button("Clear") { store.secondarySelectedCommitID = nil }
                .glassButtonStyle()
                .controlSize(.small)
                .pointingHandCursor()
            Button("Compare Files") { compareCommits(first, second) }
                .glassButtonStyle(prominent: true)
                .controlSize(.small)
                .pointingHandCursor()
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.s)
        .background(Palette.accent.opacity(0.08))
    }

    /// The inspector lives in `RepositoryContentView` (so it spans the full height up to the toolbar, beside the tab
    /// strip); the lane colour only this view knows is handed over through the store.
    private func syncInspectorAccent() {
        store.selectedCommitAccent = store.selectedCommitID
            .flatMap { indexByID[$0] }
            .map { rows[$0].laneColor } ?? Palette.accent
    }

    private func handleSidebar(_ sel: SidebarItem?) {
        switch sel {
        case .branch(let ref), .tag(let ref):
            if indexByID[ref.target] != nil { reveal(ref.target) }
            else { pendingTarget = ref.target }
        default:
            break
        }
    }

    private func reveal(_ sha: String) {
        pendingTarget = nil
        if !store.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
            store.searchText = ""
        }
        internalSelection = sha
        store.selectedCommitID = sha
        store.showCommitInspector = true
        scrollRequest = ScrollRequest(id: sha)
    }

    // MARK: Data

    /// The rows themselves are built by the store; this only reacts to a fresh set arriving.
    private func historyDidChange() {
        syncInspectorAccent()
        if let target = pendingTarget, indexByID[target] != nil { reveal(target) }
    }

    // MARK: Prompt & actions

    private func prompt(_ kind: NamePrompt.Kind, _ sha: String) {
        namePrompt = NamePrompt(kind: kind, sha: sha)
        nameInput = ""
        showNamePrompt = true
    }

    private func commitNamePrompt() {
        let name = nameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let p = namePrompt, !name.isEmpty else { return }
        let sha = p.sha
        switch p.kind {
        case .branch:
            run("Creating branch…", success: "Created branch \(name)") { try await $0.createBranch(name, from: sha, checkout: true) }
        case .tag:
            run("Creating tag…", success: "Created tag \(name)") { try await $0.createTag(name, at: sha) }
        }
    }

    private func run(_ label: String, success: String, _ op: @escaping @Sendable (GitRepository) async throws -> Void) {
        Task { await store.perform(label, success: success, op) }
    }

    private func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}

/// A branch move picked in the drop menu that would take commits off the branch.
struct BranchMove: Equatable {
    let name: String
    let toSHA: String
    let fromSHA: String
}

private struct BranchMoveConfirmation: ViewModifier {
    @Binding var pending: BranchMove?
    let store: RepositoryStore

    func body(content: Content) -> some View {
        let name = pending?.name ?? ""
        let target = pending.map { String($0.toSHA.prefix(8)) } ?? ""
        return content.alert("Move “\(name)”?", isPresented: Binding(get: { pending != nil }, set: { if !$0 { pending = nil } })) {
            Button("Move Branch", role: .destructive) {
                if let move = pending {
                    Task { await store.moveBranch(move.name, to: move.toSHA, from: move.fromSHA) }
                }
                pending = nil
            }
            Button("Cancel", role: .cancel) { pending = nil }
        } message: {
            Text("Commits on “\(name)” that \(target) doesn't contain will no longer be on the branch. You can undo this right after, or find them in Reflog.")
        }
    }
}

private final class SelectionMemo {
    var id: String?
}

/// Reports selection changes without making the view that hosts it depend on the selection.
private struct SelectionWatcher: View {
    let store: RepositoryStore
    let onChange: (String?) -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: store.selectedCommitID) { _, id in onChange(id) }
    }
}

/// Reports sidebar selection changes without making `CommitGraphView.body` depend on `store.sidebarSelection`.
private struct SidebarSelectionWatcher: View {
    let store: RepositoryStore
    let onChange: (SidebarItem?) -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: store.sidebarSelection) { _, sel in onChange(sel) }
    }
}

/// Isolated branch filter pill that builds its native `NSMenu` lazily on click instead of constructing
/// hundreds of SwiftUI `Button`s inside a `Menu` on every tab switch or ref reload.
private struct BranchFilterMenu: View {
    let store: RepositoryStore
    @State private var searching = false

    var body: some View {
        let isFiltered = store.branchFilter != nil
        Button {
            if store.sidebarRefs.locals.count > RefNameList.menuLimit { searching = true }
            else { presentMenu() }
        } label: {
            HStack(spacing: Spacing.s) {
                Image(systemName: "arrow.triangle.branch")
                    .appFont(.caption)
                    .foregroundStyle(isFiltered ? Palette.accent : .secondary)
                Text(store.branchFilter ?? "All Branches")
                    .appFont(.control, isFiltered ? .semibold : .medium)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .fixedSize()
                Image(systemName: "chevron.up.chevron.down")
                    .appFont(.nano, .semibold)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, Spacing.xs + 1)
            .background(isFiltered ? Palette.accent.opacity(0.14) : Color.primary.opacity(0.06), in: Capsule())
            .overlay(Capsule().strokeBorder(isFiltered ? Palette.accent.opacity(0.32) : Color.primary.opacity(0.10), lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .pointingHandCursor()
        .popover(isPresented: $searching) {
            RefNameList(names: store.sidebarRefs.locals.map(\.ref.name), selected: store.branchFilter,
                        clearTitle: "All Branches") { name in
                store.branchFilter = name
                searching = false
            }
        }
        .help("Filter by branch")
    }

    private func presentMenu() {
        let menu = NSMenu()
        let coordinator = BranchFilterMenuTarget(store: store)
        let allItem = NSMenuItem(title: "All Branches", action: #selector(BranchFilterMenuTarget.selectAll), keyEquivalent: "")
        allItem.target = coordinator
        allItem.state = store.branchFilter == nil ? .on : .off
        menu.addItem(allItem)

        let locals = store.sidebarRefs.locals
        if !locals.isEmpty {
            menu.addItem(.separator())
            for entry in locals {
                let item = NSMenuItem(title: entry.ref.name, action: #selector(BranchFilterMenuTarget.selectBranch(_:)), keyEquivalent: "")
                item.target = coordinator
                item.representedObject = entry.ref.name
                item.state = store.branchFilter == entry.ref.name ? .on : .off
                menu.addItem(item)
            }
        }

        withExtendedLifetime(coordinator) {
            if let event = NSApp.currentEvent, let view = event.window?.contentView {
                let point = view.convert(event.locationInWindow, from: nil)
                menu.popUp(positioning: nil, at: NSPoint(x: point.x, y: point.y - 12), in: view)
            } else {
                menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
            }
        }
    }
}

@MainActor
private final class BranchFilterMenuTarget: NSObject {
    let store: RepositoryStore
    init(store: RepositoryStore) { self.store = store }

    @objc func selectAll() {
        store.branchFilter = nil
    }

    @objc func selectBranch(_ sender: NSMenuItem) {
        if let name = sender.representedObject as? String {
            store.branchFilter = name
        }
    }
}

/// The compare bar: shown while two different commits are selected. Reads both selections itself so that moving a
/// single selection does not re-evaluate the history header.
private struct SelectedPairHost<Content: View>: View {
    let store: RepositoryStore
    @ViewBuilder let content: (String, String) -> Content

    var body: some View {
        if let first = store.selectedCommitID, let second = store.secondarySelectedCommitID, first != second {
            content(first, second)
        }
    }
}

/// Isolates observation of `store.selectedCommitID`, `store.status`, and `store.headSHA` from the outer
/// `CommitGraphView`, so selecting commits or staging files never re-evaluates the header bar or column header.
private struct CommitGraphListHost: View {
    @Bindable var store: RepositoryStore
    let projection: CommitGraphProjection
    let columns: ColumnLayout
    let scrollRequest: ScrollRequest?
    let focusListToken: Int
    let actions: CommitGraphTableActions

    private var uncommittedInfo: UncommittedRowInfo? {
        guard !projection.isSearching, !store.status.isClean else { return nil }
        guard store.branchFilter == nil || store.branchFilter == store.status.branch else { return nil }
        let count = Set((store.status.staged + store.status.unstaged + store.status.conflicted).map(\.path)).count
        let first = store.history.rows.first
        let connectsToHead = first?.isHead == true
        return UncommittedRowInfo(
            count: count,
            headLane: connectsToHead ? (first?.layout.nodeLane ?? 0) : 0,
            colorIndex: first?.layout.colorIndex ?? 0,
            connectsToHead: connectsToHead
        )
    }

    @AppStorage(CommitInspectorStyle.storageKey) private var inspectorStyle = CommitInspectorStyle.rightPanel
    @AppStorage("graph.commitDetails.bottomHeight") private var savedHeight = 266.0
    @State private var dragOffset: CGFloat = 0

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                table.frame(minHeight: 0, maxHeight: .infinity)
                if inspectorStyle == .bottomPanel, store.showCommitInspector, let commit = store.selectedCommit {
                    let available = max(0, geometry.size.height - 1)
                    let minimum = min(150, available / 2)
                    let maximum = available - min(5 * GraphMetrics.rowHeight, available / 2)
                    let height = min(maximum, max(minimum, savedHeight))
                    InspectorDivider(axis: .vertical) { delta in
                        dragOffset = delta
                    } ended: { delta in
                        dragOffset = 0
                        if height - delta < minimum / 2 {
                            store.showCommitInspector = false
                        } else {
                            savedHeight = min(maximum, max(minimum, height - delta))
                        }
                    }
                    .frame(height: 9).padding(.vertical, -4).zIndex(1)
                    CommitDetailView(store: store, commit: commit, accent: store.selectedCommitAccent, bottom: true)
                        .frame(height: min(maximum, max(minimum, height - dragOffset)))
                        .clipped()
                }
            }
        }
    }

    private var table: some View {
        CommitGraphTableView(
            snapshot: CommitGraphTableSnapshot(
                repoID: store.id,
                scrollOffset: store.sessionState.history.scroll,
                commits: projection.commits,
                commitsVersion: projection.commitsVersion,
                indexByID: projection.indexByID,
                uncommitted: uncommittedInfo,
                columns: columns,
                selectedCommitID: store.selectedCommitID,
                secondarySelectedCommitID: store.secondarySelectedCommitID,
                headSHA: store.headSHA,
                scrollRequest: scrollRequest,
                focusListToken: focusListToken
            ),
            actions: actions,
            preview: store.commitPreview
        )
    }
}

/// Compact Liquid Glass capsule toggle for choosing between Right Panel and Bottom Panel commit details.
private struct InspectorStyleToggle: View {
    @Binding var current: CommitInspectorStyle
    let show: () -> Void
    @State private var hovered: CommitInspectorStyle?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(CommitInspectorStyle.allCases) { option in
                let isSelected = current == option
                let isHovered = hovered == option
                Button {
                    current = option
                    show()
                } label: {
                    Image(systemName: option.symbol)
                        .appFont(.caption, isSelected ? .semibold : .regular)
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary.opacity(0.75))
                        .frame(width: 24, height: 20)
                        .background(
                            isSelected
                                ? Color.primary.opacity(0.14)
                                : (isHovered ? Color.primary.opacity(0.06) : .clear),
                            in: Capsule()
                        )
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? option : (hovered == option ? nil : hovered) }
                .pointingHandCursor()
                .help("Commit Details: \(option.title)")
                .accessibilityIdentifier("commit-placement:\(option.rawValue)")
                .accessibilityLabel("Commit Details: \(option.title)")
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(3)
        .glassCapsule()
        .fixedSize()
    }
}

private struct RemoteBranchesButton: View {
    @Binding var isOn: Bool
    let disabled: Bool
    let showLabel: Bool
    let compact: Bool

    @State private var hovering = false

    private var active: Bool { isOn && !disabled }

    var body: some View {
        Button { isOn.toggle() } label: {
            HStack(spacing: Spacing.xs) {
                Image(systemName: "cloud").appFont(.caption)
                if !compact {
                    Text(showLabel ? "Remote Branches" : "Remotes")
                        .appFont(.control, .medium)
                        .lineLimit(1)
                }
            }
            .foregroundStyle(active ? Color.primary : Color.secondary.opacity(0.7))
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, Spacing.xs + 1)
            .background(
                active
                    ? Color.primary.opacity(hovering ? 0.12 : 0.08)
                    : (hovering ? Color.primary.opacity(0.05) : .clear),
                in: Capsule()
            )
            .overlay(Capsule().strokeBorder(Color.primary.opacity(active ? 0.14 : 0.09), lineWidth: 0.5))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { hovering = $0 }
        .disabled(disabled)
        .opacity(disabled ? 0.4 : 1)
        .help(disabled
              ? "Remote branches are hidden while filtering a local branch"
              : (isOn ? "Hide Remote Branches" : "Show Remote Branches"))
        .accessibilityLabel("Show Remote Branches")
        .accessibilityValue(isOn ? "On" : "Off")
    }
}
