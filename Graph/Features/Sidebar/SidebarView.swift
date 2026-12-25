import SwiftUI
import AppKit

// MARK: - Virtualized sidebar model

enum SidebarSection: String, Hashable, Sendable {
    case branches, worktrees, submodules, remotes, tags, stashes
}

enum SidebarList: Hashable, Sendable {
    case section(SidebarSection)
    case remote(String)

    static let previewCount = 5

    var isRemote: Bool {
        if case .remote = self { return true }
        return false
    }

    var id: String {
        switch self {
        case .section(let section): "section:\(section.rawValue)"
        case .remote(let name): "remote:\(name)"
        }
    }
}

struct SidebarExpansionState: Hashable, Sendable {
    var branches = true
    var worktrees = true
    var submodules = false
    var remotes = true
    var tags = false
    var stashes = true
    var expandedRemotes: Set<String> = []
    var unlimitedLists: Set<SidebarList> = []

    mutating func toggleListLimit(_ list: SidebarList) {
        if unlimitedLists.contains(list) { unlimitedLists.remove(list) }
        else { unlimitedLists.insert(list) }
    }

    func isExpanded(_ section: SidebarSection) -> Bool {
        switch section {
        case .branches: branches
        case .worktrees: worktrees
        case .submodules: submodules
        case .remotes: remotes
        case .tags: tags
        case .stashes: stashes
        }
    }

    mutating func toggle(_ section: SidebarSection) {
        switch section {
        case .branches: branches.toggle()
        case .worktrees: worktrees.toggle()
        case .submodules: submodules.toggle()
        case .remotes: remotes.toggle()
        case .tags: tags.toggle()
        case .stashes: stashes.toggle()
        }
    }

    mutating func toggleRemote(_ name: String) {
        if expandedRemotes.contains(name) { expandedRemotes.remove(name) }
        else { expandedRemotes.insert(name) }
    }
}

/// Flattened row rendered inside the sidebar's virtualized `LazyVStack`.
enum SidebarRow: Identifiable, Equatable, Sendable {
    case sectionHeader(SidebarSection, title: String, isExpanded: Bool)
    case localBranch(GitRef)
    case worktree(GitWorktree)
    case submodule(GitSubmodule)
    case remoteGroup(remote: GitRemote, isExpanded: Bool)
    case remoteBranch(ref: GitRef, shortName: String)
    case remoteEmptyHint(remoteName: String)
    case tag(GitRef)
    case stash(Stash)
    case emptyHint(SidebarSection, String)
    case listToggle(SidebarList, totalCount: Int, isShowingAll: Bool)

    var id: String {
        switch self {
        case .sectionHeader(let section, _, _): "section:\(section.rawValue)"
        case .localBranch(let ref): "local:\(ref.id)"
        case .worktree(let worktree): "worktree:\(worktree.path)"
        case .submodule(let submodule): "submodule:\(submodule.path)"
        case .remoteGroup(let remote, _): "remote-group:\(remote.name)"
        case .remoteBranch(let ref, _): "remote:\(ref.id)"
        case .remoteEmptyHint(let remoteName): "empty-remote:\(remoteName)"
        case .tag(let ref): "tag:\(ref.id)"
        case .stash(let stash): "stash:\(stash.id)"
        case .emptyHint(let section, _): "empty:\(section.rawValue)"
        case .listToggle(let list, _, _): "list-toggle:\(list.id)"
        }
    }

    var selectionItem: SidebarItem? {
        switch self {
        case .localBranch(let ref), .remoteBranch(let ref, _): .branch(ref)
        case .tag(let ref): .tag(ref)
        case .stash(let stash): .stash(stash)
        case .sectionHeader, .worktree, .submodule, .remoteGroup, .remoteEmptyHint, .emptyHint, .listToggle: nil
        }
    }
}

enum SidebarRowsBuilder {
    static func build(
        index: SidebarRefIndex,
        stashes: [Stash],
        worktrees: [GitWorktree] = [],
        submodules: [GitSubmodule] = [],
        filter: String,
        expansion: SidebarExpansionState,
        cancellable: Bool = false
    ) -> [SidebarRow] {
        let query = filter.trimmingCharacters(in: .whitespaces).lowercased()
        let isFiltering = !query.isEmpty
        let refQuery = RefNameQuery(query)

        var rows: [SidebarRow] = []

        func visibleCount(_ list: SidebarList, total: Int) -> Int {
            isFiltering || expansion.unlimitedLists.contains(list) ? total : min(total, SidebarList.previewCount)
        }

        func appendToggle(_ list: SidebarList, total: Int) {
            guard !isFiltering, total > SidebarList.previewCount else { return }
            rows.append(.listToggle(list, totalCount: total, isShowingAll: expansion.unlimitedLists.contains(list)))
        }

        // Filtering searches the full collection; ordinary browsing only materializes the preview.
        func appendList<Items: Collection>(
            _ items: Items,
            list: SidebarList,
            empty: SidebarRow,
            matches: (Items.Element) -> Bool = { _ in true },
            row: (Items.Element) -> SidebarRow
        ) -> Bool {
            let start = rows.count
            for (offset, item) in items.prefix(visibleCount(list, total: items.count)).enumerated() {
                if cancellable, offset.isMultiple(of: 256), Task.isCancelled { return false }
                guard !isFiltering || matches(item) else { continue }
                rows.append(row(item))
            }
            if rows.count == start { rows.append(empty) }
            appendToggle(list, total: items.count)
            return true
        }

        // Branches
        rows.append(.sectionHeader(.branches, title: "Branches", isExpanded: expansion.branches))
        if expansion.branches {
            guard appendList(index.locals, list: .section(.branches), empty: .emptyHint(.branches, "No branches"),
                             matches: { refQuery.matches($0.searchKey) }, row: { .localBranch($0.ref) }) else { return [] }
        }

        // Worktrees. The main one alone is just the repository, so it only shows next to linked ones.
        rows.append(.sectionHeader(.worktrees, title: "Worktrees", isExpanded: expansion.worktrees))
        if expansion.worktrees {
            let listed = worktrees.contains { !$0.isMain } ? worktrees.filter { !$0.isBare } : []
            guard appendList(listed, list: .section(.worktrees), empty: .emptyHint(.worktrees, "No linked worktrees"),
                             matches: { $0.name.lowercased().contains(query) || $0.refLabel.lowercased().contains(query) },
                             row: SidebarRow.worktree) else { return [] }
        }

        // Submodules
        rows.append(.sectionHeader(.submodules, title: "Submodules", isExpanded: expansion.submodules))
        if expansion.submodules {
            guard appendList(submodules, list: .section(.submodules), empty: .emptyHint(.submodules, "No submodules"),
                             matches: {
                                 $0.path.lowercased().contains(query)
                                     || $0.name.lowercased().contains(query)
                                     || $0.refLabel.lowercased().contains(query)
                             }, row: SidebarRow.submodule) else { return [] }
        }

        // Remotes: the remote list and each remote's branches have independent previews.
        rows.append(.sectionHeader(.remotes, title: "Remotes", isExpanded: expansion.remotes))
        if expansion.remotes {
            var emittedGroup = false
            for group in index.remoteGroups.prefix(visibleCount(.section(.remotes), total: index.remoteGroups.count)) {
                if isFiltering {
                    var found = false
                    for (offset, entry) in group.entries.enumerated() {
                        if cancellable, offset.isMultiple(of: 256), Task.isCancelled { return [] }
                        guard refQuery.matches(entry.searchKey) else { continue }
                        if !found {
                            rows.append(.remoteGroup(remote: group.remote, isExpanded: true))
                            found = true
                            emittedGroup = true
                        }
                        rows.append(.remoteBranch(ref: entry.ref, shortName: entry.shortName))
                    }
                    if !found {
                        guard group.entries.isEmpty && group.name.lowercased().contains(query) else { continue }
                        emittedGroup = true
                        rows.append(.remoteGroup(remote: group.remote, isExpanded: false))
                    }
                } else {
                    emittedGroup = true
                    let isOpen = expansion.expandedRemotes.contains(group.name)
                    rows.append(.remoteGroup(remote: group.remote, isExpanded: isOpen))
                    if isOpen {
                        guard appendList(group.entries, list: .remote(group.name), empty: .remoteEmptyHint(remoteName: group.name),
                                         row: { .remoteBranch(ref: $0.ref, shortName: $0.shortName) }) else { return [] }
                    }
                }
            }
            if !emittedGroup { rows.append(.emptyHint(.remotes, "No remotes")) }
            appendToggle(.section(.remotes), total: index.remoteGroups.count)
        }

        // Tags
        rows.append(.sectionHeader(.tags, title: "Tags", isExpanded: expansion.tags))
        if expansion.tags {
            guard appendList(index.tags, list: .section(.tags), empty: .emptyHint(.tags, "No tags"),
                             matches: { refQuery.matches($0.searchKey) }, row: { .tag($0.ref) }) else { return [] }
        }

        // Stashes retain their existing behavior while filtering branches and tags.
        rows.append(.sectionHeader(.stashes, title: "Stashes", isExpanded: expansion.stashes))
        if expansion.stashes {
            guard appendList(stashes, list: .section(.stashes), empty: .emptyHint(.stashes, "No stashes"),
                             row: SidebarRow.stash) else { return [] }
        }

        return rows
    }
}

// MARK: - Metrics

private enum SidebarMetrics {
    static let rowSpacing: CGFloat = 1
    static let workspaceRowHeight: CGFloat = 30
    static let itemRowHeight: CGFloat = 28
    static let sectionHeaderHeight: CGFloat = 34
    static let emptyHintHeight: CGFloat = 22
    static let iconSlot: CGFloat = 18
    static let chevronSlot: CGFloat = 12
    static let remoteChildIndent: CGFloat = 26
}

// MARK: - Sidebar view

/// Virtualized source-list sidebar: workspace, branches, remotes, tags and stashes.
struct SidebarView: View {
    @Bindable var store: RepositoryStore

    @State private var stashAction: StashAction?
    @State private var createFrom: GitRef?
    @State private var newBranchName = ""
    @State private var remoteToRemove: GitRemote?
    @State private var tagToDelete: GitRef?
    @State private var worktreeToRemove: GitWorktree?
    @State private var confirmPrune = false
    @State private var submoduleToDeinit: GitSubmodule?
    @State private var submoduleToRemove: GitSubmodule?
    @State private var batchRequest: SidebarBatchRequest?
    @FocusState private var filterFocused: Bool
    @FocusState private var listFocused: Bool

    struct StashAction: Identifiable {
        enum Kind { case drop }
        let id = UUID()
        let kind: Kind
        let stash: Stash
    }

    private var sidebarState: SidebarSessionState { store.sessionState.sidebar }

    private var currentRows: [SidebarRow] {
        sidebarState.rows(for: store)
    }

    private var actions: SidebarRowActions {
        let state = sidebarState
        return SidebarRowActions(
            focusList: { listFocused = true },
            toggleSection: { section in
                if section == .submodules { state.userToggledSubmodules = true }
                state.expansion.toggle(section)
            },
            toggleRemote: { state.expansion.toggleRemote($0) },
            toggleListLimit: { state.expansion.toggleListLimit($0) },
            createBranchFrom: { newBranchName = ""; createFrom = $0 },
            renameBranch: { store.presentRenameBranch($0) },
            deleteBranch: { store.branchToDelete = $0 },
            removeRemote: { remoteToRemove = $0 },
            deleteTag: { tagToDelete = $0 },
            removeWorktree: { worktreeToRemove = $0 },
            pruneWorktrees: { confirmPrune = true },
            deinitSubmodule: { submoduleToDeinit = $0 },
            removeSubmodule: { submoduleToRemove = $0 },
            dropStash: { stashAction = StashAction(kind: .drop, stash: $0) },
            run: { label, success, op in run(label, success: success, op) },
            copy: { copy($0) },
            click: { key, item in click(key, item: item) },
            requestBatch: { requestBatch($0) },
            selectAll: { kind, remote in selectAll(kind, remote: remote) },
            clearBatch: { sidebarState.batch.clear() }
        )
    }

    var body: some View {
        applyBatchDialog(to: applyBranchAndSubmoduleDialogs(to: sidebarListWithWorktreeDialogs))
    }

    private var sidebarList: some View {
        let key = sidebarState.key(for: store)
        let pending = sidebarState.needsPreparation(key, for: store)
        let rows = pending ? [] : currentRows
        // Build the action closures once per list update, not for every newly visible row.
        let rowActions = actions
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: SidebarMetrics.rowSpacing) {
                    WorkspaceSectionView(store: store, onFocus: {
                        listFocused = true
                        sidebarState.batch.clear()
                    })

                    if pending { ProgressView().controlSize(.small) }
                    ForEach(rows) { row in
                        SidebarRowHost(row: row, store: store, actions: rowActions)
                    }
                }
                .padding(.horizontal, Spacing.l)
                .padding(.top, Spacing.xs)
                .padding(.bottom, Spacing.m)
                .background(SidebarScrollBridge(repoID: store.id, scroll: sidebarState.scroll))
            }
            .scrollContentBackground(.hidden)
            .focusable()
            .focused($listFocused)
            .focusEffectDisabled()
            .onKeyPress(.downArrow) { moveSelection(1, rows: rows, proxy: proxy); return .handled }
            .onKeyPress(.upArrow) { moveSelection(-1, rows: rows, proxy: proxy); return .handled }
            .onKeyPress(.escape) {
                guard !sidebarState.batch.isEmpty else { return .ignored }
                sidebarState.batch.clear()
                return .handled
            }
            // ⌘⌫ deletes what is selected, after asking.
            .onKeyPress(keys: [.delete], phases: .down) { press in
                let batch = sidebarState.batch
                guard press.modifiers.contains(.command), let kind = batch.kind, !batch.isEmpty else { return .ignored }
                requestBatch(kind)
                return .handled
            }
        }
        .task(id: key) {
            if pending { await sidebarState.prepare(key, for: store) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                SidebarBatchBar(store: store, onRequest: { requestBatch($0) })
                SidebarUpdateNotice()
                filterField
            }
        }
        .onChange(of: store.submodulesVersion, initial: true) { _, _ in
            if !sidebarState.userToggledSubmodules {
                sidebarState.expansion.submodules = !store.submodules.isEmpty
            }
        }
        .onChange(of: store.id) { _, _ in
            if !sidebarState.userToggledSubmodules {
                sidebarState.expansion.submodules = !store.submodules.isEmpty
            }
        }
        .onChange(of: store.focusSidebarFilterToken) { _, _ in filterFocused = true }
    }

    private var sidebarListWithWorktreeDialogs: some View {
        sidebarList
        .confirmationDialog("Drop \(stashAction?.stash.ref ?? "stash")?",
                            isPresented: Binding(get: { stashAction != nil }, set: { if !$0 { stashAction = nil } }),
                            titleVisibility: .visible) {
            Button("Drop Stash", role: .destructive) {
                if let s = stashAction?.stash {
                    Task { await store.dropStash(s) }
                }
                stashAction = nil
            }
            Button("Cancel", role: .cancel) { stashAction = nil }
        } message: {
            Text("You can restore dropped stashes during this session from the toast or Reflog.")
        }
        .confirmationDialog("Remove remote “\(remoteToRemove?.name ?? "")”?",
                            isPresented: Binding(get: { remoteToRemove != nil }, set: { if !$0 { remoteToRemove = nil } }),
                            titleVisibility: .visible) {
            Button("Remove Remote", role: .destructive) {
                if let r = remoteToRemove {
                    let name = r.name
                    run("Removing remote…", success: "Removed remote \(name)") { try await $0.removeRemote(name) }
                }
                remoteToRemove = nil
            }
            Button("Cancel", role: .cancel) { remoteToRemove = nil }
        } message: {
            Text("Local branches are kept, but remote-tracking branches and upstream links for “\(remoteToRemove?.name ?? "")” will be removed.")
        }
        .confirmationDialog("Delete tag “\(tagToDelete?.name ?? "")”?",
                            isPresented: Binding(get: { tagToDelete != nil }, set: { if !$0 { tagToDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete Local Tag", role: .destructive) {
                if let t = tagToDelete {
                    let name = t.name
                    run("Deleting tag…", success: "Deleted tag \(name)") { try await $0.deleteTag(name, alsoRemote: false) }
                }
                tagToDelete = nil
            }
            Button("Delete Local & Remote", role: .destructive) {
                if let t = tagToDelete {
                    let name = t.name
                    run("Deleting tag…", success: "Deleted tag \(name) locally and on the remote") { try await $0.deleteTag(name, alsoRemote: true) }
                }
                tagToDelete = nil
            }
            Button("Cancel", role: .cancel) { tagToDelete = nil }
        } message: {
            Text("Deleting from the remote affects everyone who fetches it.")
        }
        .confirmationDialog("Remove worktree “\(worktreeToRemove?.name ?? "")”?",
                            isPresented: Binding(get: { worktreeToRemove != nil }, set: { if !$0 { worktreeToRemove = nil } }),
                            titleVisibility: .visible) {
            Button("Remove Worktree", role: .destructive) {
                if let w = worktreeToRemove { Task { await store.removeWorktree(w, force: false) } }
                worktreeToRemove = nil
            }
            Button("Force Remove", role: .destructive) {
                if let w = worktreeToRemove { Task { await store.removeWorktree(w, force: true) } }
                worktreeToRemove = nil
            }
            Button("Cancel", role: .cancel) { worktreeToRemove = nil }
        } message: {
            Text(removeWorktreeMessage)
        }
        .confirmationDialog("Prune missing worktrees?", isPresented: $confirmPrune, titleVisibility: .visible) {
            Button("Prune", role: .destructive) { Task { await store.pruneWorktrees() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Git forgets: \(store.worktrees.filter(\.isPrunable).map(\.path).joined(separator: ", ")). Branches are kept. If a folder is only on a disconnected drive, reconnect it instead.")
        }
    }

    private func applyBranchAndSubmoduleDialogs<V: View>(to view: V) -> some View {
        view
            .confirmationDialog("Deinitialize submodule “\(submoduleToDeinit?.path ?? "")”?",
                            isPresented: Binding(get: { submoduleToDeinit != nil }, set: { if !$0 { submoduleToDeinit = nil } }),
                            titleVisibility: .visible) {
            Button("Deinitialize", role: .destructive) {
                if let sub = submoduleToDeinit { Task { await store.deinitSubmodule(sub, force: false) } }
                submoduleToDeinit = nil
            }
            Button("Force Deinitialize", role: .destructive) {
                if let sub = submoduleToDeinit { Task { await store.deinitSubmodule(sub, force: true) } }
                submoduleToDeinit = nil
            }
            Button("Cancel", role: .cancel) { submoduleToDeinit = nil }
        } message: {
            Text(deinitSubmoduleMessage)
        }
        .confirmationDialog("Remove submodule “\(submoduleToRemove?.path ?? "")”?",
                            isPresented: Binding(get: { submoduleToRemove != nil }, set: { if !$0 { submoduleToRemove = nil } }),
                            titleVisibility: .visible) {
            Button("Remove Submodule", role: .destructive) {
                if let sub = submoduleToRemove { Task { await store.removeSubmodule(sub, force: false) } }
                submoduleToRemove = nil
            }
            Button("Force Remove", role: .destructive) {
                if let sub = submoduleToRemove { Task { await store.removeSubmodule(sub, force: true) } }
                submoduleToRemove = nil
            }
            Button("Cancel", role: .cancel) { submoduleToRemove = nil }
        } message: {
            Text(removeSubmoduleMessage)
        }
        .alert("Create Branch", isPresented: Binding(get: { createFrom != nil }, set: { if !$0 { createFrom = nil } })) {
            TextField("Branch name", text: $newBranchName)
            Button("Create & Checkout") {
                let name = newBranchName.trimmingCharacters(in: .whitespaces)
                let from = createFrom?.name
                if !name.isEmpty {
                    run("Creating branch…", success: "Created \(name)") { try await $0.createBranch(name, from: from, checkout: true) }
                }
                createFrom = nil
            }
            Button("Cancel", role: .cancel) { createFrom = nil }
        } message: {
            Text("New branch starting at \(createFrom?.name ?? "").")
        }
    }

    // MARK: - Pieces

    private var removeWorktreeMessage: String {
        guard let worktree = worktreeToRemove else { return "" }
        let changes = store.worktreeFlag(for: worktree.path).dirty == true ? "It has uncommitted changes. " : ""
        return "\(changes)Deletes the folder \(worktree.path). Its branch is kept. Force Remove also discards uncommitted and untracked files, which cannot be undone."
    }

    private var deinitSubmoduleMessage: String {
        guard let sub = submoduleToDeinit else { return "" }
        let dirty = sub.isDirty ? "It has uncommitted changes. " : ""
        return "\(dirty)Clears the working directory of “\(sub.path)” and unregisters it from .git/config, while keeping the entry in .gitmodules. Force Deinitialize discards local changes inside the submodule."
    }

    private var removeSubmoduleMessage: String {
        guard let sub = submoduleToRemove else { return "" }
        let dirty = sub.isDirty ? "It has uncommitted changes. " : ""
        return "\(dirty)Removes “\(sub.path)” from .gitmodules, the index, the working tree, and .git/modules. Unpushed commits or local edits inside it cannot be recovered after Force Remove."
    }

    private var filterField: some View {
        @Bindable var state = sidebarState
        return HStack(spacing: Spacing.s) {
            Image(systemName: "line.3.horizontal.decrease").foregroundStyle(.secondary).appFont(.caption)
            TextField("Filter branches & tags", text: $state.filter)
                .textFieldStyle(.plain)
                .appFont(.control)
                .focused($filterFocused)
                .onKeyPress(.escape) {
                    if !state.filter.isEmpty { state.filter = "" }
                    else { filterFocused = false }
                    return .handled
                }
            if !state.filter.isEmpty {
                Button { state.filter = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, Spacing.l).padding(.vertical, Spacing.s)
        .glassCapsule()
        .padding(.horizontal, Spacing.l).padding(.vertical, Spacing.m)
        .help("Filter branches & tags (⌥⌘F)")
    }

    // MARK: - Multi-selection

    /// Click picks one row, ⌘-click adds or removes one, ⇧-click picks a range. Only a plain click changes what the
    /// main area shows.
    private func click(_ key: SidebarBatchKey, item: SidebarItem?) {
        listFocused = true
        let state = sidebarState
        let flags = NSApp.currentEvent?.modifierFlags ?? []
        // Arrow keys move `sidebarSelection` without touching the batch: start from that row.
        func seedFromSingleSelection() {
            if state.batch.isEmpty, let current = store.sidebarSelection?.batchKey, current.kind == key.kind {
                state.batch.select(current)
            }
        }
        if flags.contains(.command) {
            seedFromSingleSelection()
            state.batch.toggle(key)
        } else if flags.contains(.shift) {
            seedFromSingleSelection()
            state.batch.extend(to: key, in: state.rows(for: store).compactMap(\.batchKey))
        } else {
            state.batch.select(key)
            if let item { store.sidebarSelection = item }
        }
    }

    /// Selects every row of `kind` the sidebar shows (so the filter narrows it), expanding its section first.
    private func selectAll(_ kind: SidebarBatchKind, remote: String?) {
        let state = sidebarState
        switch kind {
        case .localBranch:
            state.expansion.branches = true
            state.expansion.unlimitedLists.insert(.section(.branches))
        case .worktree:
            state.expansion.worktrees = true
            state.expansion.unlimitedLists.insert(.section(.worktrees))
        case .tag:
            state.expansion.tags = true
            state.expansion.unlimitedLists.insert(.section(.tags))
        case .stash:
            state.expansion.stashes = true
            state.expansion.unlimitedLists.insert(.section(.stashes))
        case .remoteBranch:
            state.expansion.remotes = true
            state.expansion.unlimitedLists.insert(.section(.remotes))
            let names = remote.map { [$0] } ?? store.sidebarRefs.remoteGroups.map(\.name)
            state.expansion.expandedRemotes.formUnion(names)
            state.expansion.unlimitedLists.formUnion(names.map { .remote($0) })
        }
        var keys = state.rows(for: store).compactMap(\.batchKey).filter { $0.kind == kind }
        if let remote { keys = keys.filter { $0.value.hasPrefix("refs/remotes/\(remote)/") } }
        state.batch.selectAll(keys)
        listFocused = true
    }

    /// Works out what a batch action on the selection will do and asks first.
    private func requestBatch(_ kind: SidebarBatchKind) {
        let selection = sidebarState.batch
        func names(_ list: [String]) -> String { SidebarBatchPlanner.nameList(list) + "." }
        switch kind {
        case .localBranch:
            let plan = SidebarBatchPlanner.deleteBranches(store.batchRefs(selection, kind: .localBranch))
            guard !plan.isEmpty else {
                store.info(SidebarBatchPlanner.skippedSentence(plan) ?? "No branches to delete.")
                return
            }
            let n = plan.eligible.count
            batchRequest = SidebarBatchRequest(
                action: .deleteBranches(plan.eligible),
                title: "Delete \(n) \(kind.noun(n))?",
                message: [names(plan.eligible.map(\.name)), SidebarBatchPlanner.skippedSentence(plan),
                          "Force Delete also removes branches with unmerged commits. Undo restores them all."]
                    .compactMap { $0 }.joined(separator: "\n\n"))
        case .remoteBranch:
            let refs = store.batchRefs(selection, kind: .remoteBranch)
            guard !refs.isEmpty else { return }
            batchRequest = SidebarBatchRequest(
                action: .deleteRemoteBranches(refs),
                title: "Delete \(refs.count) \(kind.noun(refs.count)) from the remote?",
                message: names(refs.map(\.name)) + "\n\nThey are removed from the server for everyone. Local branches are not affected.")
        case .tag:
            let refs = store.batchRefs(selection, kind: .tag)
            guard !refs.isEmpty else { return }
            batchRequest = SidebarBatchRequest(
                action: .deleteTags(refs),
                title: "Delete \(refs.count) \(kind.noun(refs.count))?",
                message: names(refs.map(\.name)) + "\n\nDeleting from the remote affects everyone who fetches it.")
        case .stash:
            let stashes = store.batchStashes(selection)
            guard !stashes.isEmpty else { return }
            batchRequest = SidebarBatchRequest(
                action: .dropStashes(stashes),
                title: "Drop \(stashes.count) \(kind.noun(stashes.count))?",
                message: names(stashes.map { $0.message.isEmpty ? $0.ref : $0.message })
                    + "\n\nUndo in the toast, or the Reflog, restores them during this session.")
        case .worktree:
            let plan = SidebarBatchPlanner.removeWorktrees(store.batchWorktrees(selection))
            guard !plan.isEmpty else {
                store.info(SidebarBatchPlanner.skippedSentence(plan) ?? "No worktrees to remove.")
                return
            }
            let n = plan.eligible.count
            let dirty = plan.eligible.filter { store.worktreeFlag(for: $0.path).dirty == true }.count
            let dirtyNote = dirty == 0 ? nil
                : "\(dirty) \(dirty == 1 ? "has" : "have") uncommitted changes and need Force Remove."
            batchRequest = SidebarBatchRequest(
                action: .removeWorktrees(plan.eligible),
                title: "Remove \(n) \(kind.noun(n))?",
                message: [names(plan.eligible.map(\.name)), SidebarBatchPlanner.skippedSentence(plan), dirtyNote,
                          "Their folders are deleted; branches are kept. Force Remove also discards uncommitted and untracked files, which cannot be undone."]
                    .compactMap { $0 }.joined(separator: "\n\n"))
        }
    }

    private func applyBatchDialog<V: View>(to view: V) -> some View {
        view.confirmationDialog(batchRequest?.title ?? "",
                                isPresented: Binding(get: { batchRequest != nil }, set: { if !$0 { batchRequest = nil } }),
                                titleVisibility: .visible,
                                presenting: batchRequest) { request in
            switch request.action {
            case .deleteBranches(let refs):
                Button("Delete \(refs.count) \(SidebarBatchKind.localBranch.noun(refs.count).capitalized)", role: .destructive) {
                    Task { await store.deleteBranches(refs, force: false) }
                }
                Button("Force Delete", role: .destructive) { Task { await store.deleteBranches(refs, force: true) } }
            case .deleteRemoteBranches(let refs):
                Button("Delete \(refs.count) \(SidebarBatchKind.remoteBranch.noun(refs.count).capitalized)", role: .destructive) {
                    Task { await store.deleteRemoteBranches(refs) }
                }
            case .deleteTags(let refs):
                Button("Delete Local \(SidebarBatchKind.tag.noun(refs.count).capitalized)", role: .destructive) {
                    Task { await store.deleteTags(refs, alsoRemote: false) }
                }
                Button("Delete Local & Remote", role: .destructive) { Task { await store.deleteTags(refs, alsoRemote: true) } }
            case .dropStashes(let stashes):
                Button("Drop \(stashes.count) \(SidebarBatchKind.stash.noun(stashes.count).capitalized)", role: .destructive) {
                    Task { await store.dropStashes(stashes) }
                }
            case .removeWorktrees(let worktrees):
                Button("Remove \(worktrees.count) \(SidebarBatchKind.worktree.noun(worktrees.count).capitalized)", role: .destructive) {
                    Task { await store.removeWorktrees(worktrees, force: false) }
                }
                Button("Force Remove", role: .destructive) { Task { await store.removeWorktrees(worktrees, force: true) } }
            }
            Button("Cancel", role: .cancel) {}
        } message: { request in
            Text(request.message)
        }
    }

    private func moveSelection(_ delta: Int, rows: [SidebarRow], proxy: ScrollViewProxy) {
        guard !rows.isEmpty else { return }
        let target = sidebarState.adjacent(to: store.sidebarSelection, delta: delta, rows: rows,
                                           conflicts: !store.status.conflicted.isEmpty)
        store.sidebarSelection = target.item
        proxy.scrollTo(target.id, anchor: nil)
    }

    private func run(_ label: String, success: String, _ op: @escaping @Sendable (GitRepository) async throws -> Void) {
        Task { await store.perform(label, success: success, op) }
    }

    private func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }
}

// MARK: - Placeholder

/// The sidebar while no repository is shown: the same sections, empty and disabled.
struct PlaceholderSidebarView: View {
    private let rows = SidebarRowsBuilder.build(index: .empty, stashes: [], filter: "", expansion: SidebarExpansionState())

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: SidebarMetrics.rowSpacing) {
                SidebarWorkspaceHeader()
                row("History", systemImage: "clock.arrow.circlepath")
                row("Changes", systemImage: "square.and.pencil")
                row("Reflog", systemImage: "clock.arrow.2.circlepath")

                ForEach(rows) { row in
                    switch row {
                    case .sectionHeader(_, let title, let isExpanded):
                        SidebarSectionHeaderRow(title: title, isExpanded: isExpanded, addHelp: nil,
                                                alwaysShowAdd: false, onToggle: {}, onAdd: nil)
                    case .emptyHint(_, let text):
                        SidebarEmptyHintRow(text: text)
                    default:
                        EmptyView()
                    }
                }
            }
            .padding(.horizontal, Spacing.l)
            .padding(.top, Spacing.xs)
            .padding(.bottom, Spacing.m)
        }
        .scrollContentBackground(.hidden)
        .disabled(true)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            SidebarUpdateNotice()
        }
    }

    private func row(_ title: String, systemImage: String) -> some View {
        WorkspaceRow(title: title, systemImage: systemImage, iconTint: nil, badge: 0,
                     isSelected: false, isWindowActive: false, shortcutHint: nil)
            .opacity(0.5)
    }
}

// MARK: - App update

private struct SidebarUpdateNotice: View {
    @AppStorage(UpdateChannel.storageKey) private var channel = UpdateChannel.stable

    var body: some View {
        let updater = AppUpdater.shared
        if let version = updater.availableVersion(for: channel) {
            HStack(spacing: Spacing.m) {
                Image(systemName: "arrow.down.to.line")
                    .appFont(.heading, .medium)
                    .foregroundStyle(.secondary)
                    .frame(width: 22)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: Spacing.xxs) {
                    Text("Update available")
                        .appFont(.control, .semibold)
                        .fixedSize(horizontal: false, vertical: true)

                    Text("Version \(version)")
                        .appFont(.caption)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .combine)

                Button("Update…", action: updater.checkForUpdates)
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .fixedSize()
                    .disabled(!updater.canCheckForUpdates)
                    .help("Open the updater for Graph \(version)")
            }
            .padding(Spacing.m)
            .glassCard(cornerRadius: Radius.card)
            .padding(.horizontal, Spacing.l)
            .padding(.top, Spacing.m)
            .padding(.bottom, Spacing.xs)
        }
    }
}

// MARK: - Workspace section (isolated from ref virtualization)

/// Observes `store.status` and `store.sidebarSelection` on its own so staging/unstaging files only updates
/// these 2–3 rows without touching the virtualized ref list below.
private struct WorkspaceSectionView: View {
    @Bindable var store: RepositoryStore
    let onFocus: () -> Void
    @Environment(\.controlActiveState) private var activeState
    @Environment(ShortcutHints.self) private var shortcutHints: ShortcutHints?

    private var isWindowActive: Bool { activeState != .inactive }

    private func hint(_ item: SidebarItem) -> String? {
        guard shortcutHints?.isVisible == true, let digit = item.shortcutDigit else { return nil }
        return "⌘\(digit)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: SidebarMetrics.rowSpacing) {
            SidebarWorkspaceHeader()

            WorkspaceRow(
                title: "History",
                systemImage: "clock.arrow.circlepath",
                iconTint: nil,
                badge: 0,
                isSelected: store.sidebarSelection == .history,
                isWindowActive: isWindowActive,
                shortcutHint: hint(.history)
            )
            .equatable()
            .id("workspace:history")
            .onTapGesture {
                onFocus()
                store.sidebarSelection = .history
            }

            WorkspaceRow(
                title: "Changes",
                systemImage: "square.and.pencil",
                iconTint: nil,
                badge: store.status.staged.count + store.status.unstaged.count,
                isSelected: store.sidebarSelection == .changes,
                isWindowActive: isWindowActive,
                shortcutHint: hint(.changes)
            )
            .equatable()
            .id("workspace:changes")
            .onTapGesture {
                onFocus()
                store.sidebarSelection = .changes
            }

            if !store.status.conflicted.isEmpty {
                WorkspaceRow(
                    title: "Conflicts",
                    systemImage: "exclamationmark.triangle.fill",
                    iconTint: Palette.conflict,
                    badge: store.status.conflicted.count,
                    isSelected: store.sidebarSelection == .conflicts,
                    isWindowActive: isWindowActive,
                    shortcutHint: hint(.conflicts)
                )
                .equatable()
                .id("workspace:conflicts")
                .onTapGesture {
                    onFocus()
                    store.sidebarSelection = .conflicts
                }
            }

            WorkspaceRow(
                title: "Reflog",
                systemImage: "clock.arrow.2.circlepath",
                iconTint: nil,
                badge: store.undoStack.items.count,
                isSelected: store.sidebarSelection == .reflog,
                isWindowActive: isWindowActive,
                shortcutHint: hint(.reflog)
            )
            .equatable()
            .id("workspace:reflog")
            .onTapGesture {
                onFocus()
                store.sidebarSelection = .reflog
            }
        }
    }
}

private struct SidebarWorkspaceHeader: View {
    var body: some View {
        Text("Workspace")
            .appFont(.caption, .semibold)
            .foregroundStyle(.secondary)
            .padding(.horizontal, Spacing.m)
            .padding(.top, Spacing.xs)
            .padding(.bottom, Spacing.xs)
    }
}

private struct WorkspaceRow: View, Equatable {
    let title: String
    let systemImage: String
    let iconTint: Color?
    let badge: Int
    let isSelected: Bool
    let isWindowActive: Bool
    /// Keycap shown in place of the count while ⌘ is held.
    let shortcutHint: String?

    @State private var hovering = false

    static func == (a: WorkspaceRow, b: WorkspaceRow) -> Bool {
        a.title == b.title && a.systemImage == b.systemImage && a.iconTint == b.iconTint
            && a.badge == b.badge && a.isSelected == b.isSelected && a.isWindowActive == b.isWindowActive
            && a.shortcutHint == b.shortcutHint
    }

    private var emphasized: Bool { isSelected && isWindowActive }

    var body: some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: systemImage)
                .appFont(.body)
                .foregroundStyle(emphasized ? Palette.onFill : (iconTint ?? .primary))
                .frame(width: SidebarMetrics.iconSlot, alignment: .center)
            Text(title)
                .appFont(.body, isSelected ? .medium : .regular)
                .foregroundStyle(emphasized ? Palette.onFill : .primary)
                .lineLimit(1)
            Spacer(minLength: Spacing.xs)
            ZStack(alignment: .trailing) {
                if let shortcutHint {
                    Text(shortcutHint)
                        .appFont(.caption, .semibold, design: .monospaced)
                        .foregroundStyle(emphasized ? Palette.onFill : .secondary)
                        .padding(.horizontal, Spacing.s).padding(.vertical, 1)
                        .background((emphasized ? Palette.onFill : Color.primary).opacity(0.14),
                                    in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
                        .fixedSize()
                        .transition(.opacity)
                } else if badge > 0 {
                    Text("\(badge)")
                        .appFont(.caption, .medium)
                        .monospacedDigit()
                        .foregroundStyle(emphasized ? Palette.onFill.opacity(0.9) : .secondary)
                }
            }
            .animation(.easeOut(duration: 0.12), value: shortcutHint)
        }
        .padding(.horizontal, Spacing.m)
        .frame(height: SidebarMetrics.workspaceRowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SidebarRowBackground(isSelected: isSelected, isWindowActive: isWindowActive, hovering: hovering))
        .contentShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Virtualized row host & cells

private struct SidebarRowActions {
    let focusList: () -> Void
    let toggleSection: (SidebarSection) -> Void
    let toggleRemote: (String) -> Void
    let toggleListLimit: (SidebarList) -> Void
    let createBranchFrom: (GitRef) -> Void
    let renameBranch: (GitRef) -> Void
    let deleteBranch: (GitRef) -> Void
    let removeRemote: (GitRemote) -> Void
    let deleteTag: (GitRef) -> Void
    let removeWorktree: (GitWorktree) -> Void
    let pruneWorktrees: () -> Void
    let deinitSubmodule: (GitSubmodule) -> Void
    let removeSubmodule: (GitSubmodule) -> Void
    let dropStash: (Stash) -> Void
    let run: (String, String, @escaping @Sendable (GitRepository) async throws -> Void) -> Void
    let copy: (String) -> Void
    /// A click on a selectable row; reads ⌘/⇧ from the current event.
    let click: (SidebarBatchKey, SidebarItem?) -> Void
    let requestBatch: (SidebarBatchKind) -> Void
    /// Selects all visible rows of a kind; the string narrows remote branches to one remote.
    let selectAll: (SidebarBatchKind, String?) -> Void
    let clearBatch: () -> Void
}

/// Per-visible-row wrapper that subscribes only materialized rows to `store.sidebarSelection` and window activity.
/// Because `SidebarView.body` does not read `store.sidebarSelection`, changing selection never re-diffs `ForEach(rows)`.
private struct SidebarRowHost: View {
    let row: SidebarRow
    let store: RepositoryStore
    let actions: SidebarRowActions
    @Environment(\.controlActiveState) private var activeState

    private var isWindowActive: Bool { activeState != .inactive }

    private var batch: SidebarMultiSelection { store.sessionState.sidebar.batch }

    /// While rows are picked for a batch they show as selected; otherwise the single selection does.
    private func isHighlighted(_ key: SidebarBatchKey, _ item: SidebarItem?) -> Bool {
        let batch = batch
        if !batch.isEmpty { return batch.contains(key) }
        return item.map { store.sidebarSelection == $0 } ?? false
    }

    /// Right-clicking a row inside a selection of several acts on all of them.
    private func inBatch(_ key: SidebarBatchKey) -> Bool {
        let batch = batch
        return batch.isBatch && batch.contains(key)
    }

    private static var selectionModifierHeld: Bool {
        !(NSApp.currentEvent?.modifierFlags ?? []).isDisjoint(with: [.command, .shift])
    }

    var body: some View {
        switch row {
        case .sectionHeader(let section, let title, let isExpanded):
            let isRemotes = section == .remotes
            let isWorktrees = section == .worktrees
            let isSubmodules = section == .submodules
            SidebarSectionHeaderRow(
                title: title,
                isExpanded: isExpanded,
                addHelp: isRemotes ? "Add Remote…" : isWorktrees ? "New Worktree…" : isSubmodules ? "Add Submodule…" : nil,
                alwaysShowAdd: isRemotes && store.remotes.isEmpty,
                onToggle: { actions.toggleSection(section) },
                onAdd: isRemotes ? { store.presentAddRemote() }
                    : isWorktrees ? { store.presentNewWorktree() }
                    : isSubmodules ? { store.presentAddSubmodule() }
                    : nil
            )
            .contextMenu {
                if section == .branches {
                    Button("Select All Branches") { actions.selectAll(.localBranch, nil) }
                        .disabled(store.sidebarRefs.locals.isEmpty)
                    Button("Select Branches Merged into \(store.status.branch ?? "HEAD")") {
                        Task { await store.selectMergedBranches() }
                    }
                    .disabled(store.sidebarRefs.locals.count < 2)
                }
                if section == .tags {
                    Button("Select All Tags") { actions.selectAll(.tag, nil) }
                }
                if section == .stashes {
                    Button("Select All Stashes") { actions.selectAll(.stash, nil) }
                        .disabled(store.stashes.isEmpty)
                }
                if isRemotes {
                    Button("Add Remote…") { store.presentAddRemote() }
                }
                if isWorktrees {
                    Button("New Worktree…") { store.presentNewWorktree() }
                    Button("Prune Missing Worktrees…") { actions.pruneWorktrees() }
                        .disabled(!store.worktrees.contains(where: \.isPrunable))
                    Divider()
                    Button("Select All Worktrees") { actions.selectAll(.worktree, nil) }
                        .disabled(!store.worktrees.contains(where: { !$0.isMain }))
                }
                if isSubmodules {
                    Button("Add Submodule…") { store.presentAddSubmodule() }
                    Divider()
                    Button("Init & Update All") { Task { await store.updateAllSubmodules(remote: false) } }
                        .disabled(store.submodules.isEmpty)
                    Button("Update All to Remote") { Task { await store.updateAllSubmodules(remote: true) } }
                        .disabled(store.submodules.isEmpty)
                    Button("Sync All") { Task { await store.syncSubmodules() } }
                        .disabled(store.submodules.isEmpty)
                }
            }

        case .localBranch(let ref):
            let item = SidebarItem.branch(ref)
            let key = SidebarBatchKey(kind: .localBranch, value: ref.fullName)
            LocalBranchRow(ref: ref, isSelected: isHighlighted(key, item), isWindowActive: isWindowActive)
                .equatable()
                .help(ref.isCheckedOutElsewhere ? "Checked out in \(ref.worktreePath ?? "")" : ref.name)
                .gesture(TapGesture(count: 2).onEnded {
                    if !ref.isCurrent, !Self.selectionModifierHeld { Task { await store.checkout(.local(ref.name)) } }
                })
                .simultaneousGesture(TapGesture().onEnded { actions.click(key, item) })
                .contextMenu {
                    if inBatch(key) { batchMenu(.localBranch) } else { branchMenu(ref) }
                }

        case .worktree(let worktree):
            let key = SidebarBatchKey(kind: .worktree, value: worktree.path)
            WorktreeRow(worktree: worktree,
                        isDirty: worktree.isCurrent ? !store.status.isClean : store.worktreeFlag(for: worktree.path).dirty == true,
                        isSelected: batch.contains(key),
                        isWindowActive: isWindowActive)
                .equatable()
                .help(worktreeHelp(worktree))
                .gesture(TapGesture(count: 2).onEnded {
                    if worktree.canOpen, !Self.selectionModifierHeld { store.openWorktree(at: worktree.path) }
                })
                .simultaneousGesture(TapGesture().onEnded { actions.click(key, nil) })
                .contextMenu {
                    if inBatch(key) { batchMenu(.worktree) } else { worktreeMenu(worktree) }
                }
                // Re-checked only when the worktree list changes or on explicit manual refresh.
                .task(id: store.worktreeCheckVersion) { await store.checkWorktreeChanges(worktree, reuseRecent: true) }

        case .submodule(let submodule):
            SubmoduleRow(submodule: submodule)
                .equatable()
                .help(submoduleHelp(submodule))
                .onTapGesture(count: 2) {
                    if submodule.canOpen {
                        store.openSubmodule(at: submodule.absolutePath)
                    } else if submodule.state == .uninitialized {
                        Task { await store.updateSubmodule(submodule, remote: false) }
                    }
                }
                .contextMenu { submoduleMenu(submodule) }

        case .remoteGroup(let remote, let isExpanded):
            RemoteGroupRow(remote: remote, isExpanded: isExpanded)
                .equatable()
                .help(remote.fetchURL.isEmpty ? remote.name : remote.fetchURL)
                .onTapGesture { actions.toggleRemote(remote.name) }
                .contextMenu { remoteGroupMenu(remote) }

        case .remoteBranch(let ref, let shortName):
            let item = SidebarItem.branch(ref)
            let key = SidebarBatchKey(kind: .remoteBranch, value: ref.fullName)
            RemoteBranchRow(shortName: shortName, isSelected: isHighlighted(key, item), isWindowActive: isWindowActive)
                .equatable()
                .gesture(TapGesture(count: 2).onEnded {
                    if !Self.selectionModifierHeld { Task { await store.checkoutRemoteBranch(ref) } }
                })
                .simultaneousGesture(TapGesture().onEnded { actions.click(key, item) })
                .contextMenu {
                    if inBatch(key) { batchMenu(.remoteBranch) } else { remoteMenu(ref) }
                }

        case .remoteEmptyHint:
            Text("No fetched branches")
                .appFont(.micro)
                .foregroundStyle(.tertiary)
                .padding(.leading, SidebarMetrics.remoteChildIndent)
                .padding(.trailing, Spacing.m)
                .frame(height: SidebarMetrics.emptyHintHeight)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .tag(let ref):
            let item = SidebarItem.tag(ref)
            let key = SidebarBatchKey(kind: .tag, value: ref.fullName)
            SimpleItemRow(
                title: ref.name,
                systemImage: "tag",
                isSelected: isHighlighted(key, item),
                isWindowActive: isWindowActive
            )
            .equatable()
            .onTapGesture { actions.click(key, item) }
            .contextMenu {
                if inBatch(key) { batchMenu(.tag) } else { tagMenu(ref) }
            }

        case .stash(let stash):
            let item = SidebarItem.stash(stash)
            let key = SidebarBatchKey(kind: .stash, value: stash.sha)
            SimpleItemRow(
                title: stash.message,
                systemImage: "tray",
                isSelected: isHighlighted(key, item),
                isWindowActive: isWindowActive
            )
            .equatable()
            .onTapGesture { actions.click(key, item) }
            .contextMenu {
                if inBatch(key) { batchMenu(.stash) } else { stashMenu(stash) }
            }

        case .listToggle(let list, let totalCount, let isShowingAll):
            Button { actions.toggleListLimit(list) } label: {
                Text(isShowingAll ? "Show less" : "Show all (\(totalCount))")
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.leading, list.isRemote ? SidebarMetrics.remoteChildIndent : Spacing.m)
                    .padding(.trailing, Spacing.m)
                    .frame(height: SidebarMetrics.itemRowHeight)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .accessibilityIdentifier("sidebar-list-toggle:\(list.id)")

        case .emptyHint(let section, let text):
            if section == .remotes && store.remotes.isEmpty {
                addHint("Add Remote…") { store.presentAddRemote() }
            } else if section == .worktrees && !store.worktrees.contains(where: { !$0.isMain }) {
                addHint("New Worktree…") { store.presentNewWorktree() }
            } else if section == .submodules && store.submodules.isEmpty {
                addHint("Add Submodule…") { store.presentAddSubmodule() }
            } else {
                SidebarEmptyHintRow(text: text)
            }
        }
    }

    private func addHint(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Spacing.xs) {
                Image(systemName: "plus")
                    .appFont(.mini, .semibold)
                Text(title)
                    .appFont(.micro, .medium)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, Spacing.m)
            .frame(height: SidebarMetrics.emptyHintHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
    }

    private func worktreeHelp(_ worktree: GitWorktree) -> String {
        var lines = [worktree.path]
        if let reason = worktree.lockReason { lines.append(reason.isEmpty ? "Locked" : "Locked: \(reason)") }
        if let reason = worktree.prunableReason { lines.append("Missing: \(reason)") }
        return lines.joined(separator: "\n")
    }

    private func submoduleHelp(_ submodule: GitSubmodule) -> String {
        var lines = [submodule.path]
        if !submodule.url.isEmpty { lines.append(submodule.url) }
        if let branch = submodule.branch, !branch.isEmpty { lines.append("Tracking branch: \(branch)") }
        if !submodule.shortSHA.isEmpty { lines.append("Commit: \(submodule.shortSHA)") }
        switch submodule.state {
        case .uninitialized: lines.append("Status: Not initialized (double-click to init & update)")
        case .commitChanged: lines.append("Status: Checked-out commit differs from parent")
        case .conflicted: lines.append("Status: Merge conflict")
        case .clean: break
        }
        if submodule.isDirty { lines.append("Working tree has uncommitted changes") }
        return lines.joined(separator: "\n")
    }

    @ViewBuilder
    private func submoduleMenu(_ submodule: GitSubmodule) -> some View {
        let url = URL(fileURLWithPath: submodule.absolutePath)
        let launcher = QuickLaunchStore.shared
        Button("Open in Tab") { store.openSubmodule(at: submodule.absolutePath) }
            .disabled(!submodule.canOpen)
        if submodule.isInitialized {
            Menu("Open With") {
                ForEach(launcher.terminals + launcher.editorAndCustomApps) { app in
                    Button(app.name) {
                        Task {
                            do { try await launcher.open(url, with: app) } catch { store.show(error) }
                        }
                    }
                }
            }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        Button("Copy Path") { actions.copy(submodule.path) }
        if !submodule.url.isEmpty {
            Button("Copy URL") {
                actions.copy(submodule.url)
                store.info("Copied URL")
            }
        }
        Divider()
        Button(submodule.isInitialized ? "Update" : "Init & Update") {
            Task { await store.updateSubmodule(submodule, remote: false) }
        }
        Button("Update to Remote") {
            Task { await store.updateSubmodule(submodule, remote: true) }
        }
        Button("Sync URL") {
            Task { await store.syncSubmodules(paths: [submodule.path]) }
        }
        if submodule.isDirect {
            Divider()
            Button("Edit Submodule…") { store.presentEditSubmodule(submodule) }
            if submodule.isInitialized {
                Button("Deinitialize…", role: .destructive) { actions.deinitSubmodule(submodule) }
            }
            Button("Remove Submodule…", role: .destructive) { actions.removeSubmodule(submodule) }
        }
    }

    @ViewBuilder
    private func worktreeMenu(_ worktree: GitWorktree) -> some View {
        let url = URL(fileURLWithPath: worktree.path)
        let launcher = QuickLaunchStore.shared
        Button("Open in Tab") { store.openWorktree(at: worktree.path) }
            .disabled(!worktree.canOpen)
        if !worktree.isPrunable {
            Menu("Open With") {
                ForEach(launcher.terminals + launcher.editorAndCustomApps) { app in
                    Button(app.name) {
                        Task {
                            do { try await launcher.open(url, with: app) } catch { store.show(error) }
                        }
                    }
                }
            }
            Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
        }
        Button("Copy Path") { actions.copy(worktree.path) }
        Divider()
        Button("New Worktree…") { store.presentNewWorktree() }
        if worktree.isPrunable {
            Button("Prune Missing Worktrees…") { actions.pruneWorktrees() }
        }
        if !worktree.isMain {
            Button(worktree.isLocked ? "Unlock" : "Lock") {
                Task { await store.setWorktreeLocked(worktree, !worktree.isLocked) }
            }
            Divider()
            Button("Remove Worktree…", role: .destructive) { actions.removeWorktree(worktree) }
                .disabled(!worktree.canRemove)
        }
    }

    @ViewBuilder
    private func branchMenu(_ ref: GitRef) -> some View {
        let name = ref.name
        if ref.isCheckedOutElsewhere, let path = ref.worktreePath {
            if store.worktrees.contains(where: { $0.path == path && $0.isPrunable }) {
                Button("Prune Missing Worktrees…") { actions.pruneWorktrees() }
            } else {
                Button("Open Worktree") { store.openWorktree(at: path) }
            }
        } else {
            Button("Checkout") { Task { await store.checkout(.local(name)) } }
                .disabled(ref.isCurrent)
            Button("Check Out in New Worktree…") { store.presentNewWorktree(.branch(name)) }
                .disabled(ref.isCurrent)
        }
        Button("Merge into Current") { actions.run("Merging…", "Merged \(name)") { try await $0.merge(name) } }
            .disabled(ref.isCurrent)
        Button("Preview Merge into Current…") { store.presentMergePreview(source: ref.fullName) }
            .disabled(ref.isCurrent)
        Button("Rebase Current onto This") { Task { await store.rebase(onto: name) } }
            .disabled(ref.isCurrent)
        Button("Rebase Current onto This (--onto)…") { store.presentRebaseOnto(newBase: name) }
            .disabled(ref.isCurrent)
        if !ref.isCurrent, let current = store.status.branch ?? store.headSHA.map({ String($0.prefix(8)) }) {
            Button("Compare with \(current)") {
                store.openCompare(baseRef: name, baseLabel: name, targetRef: store.status.branch ?? "HEAD", targetLabel: current, mode: .threeDot)
            }
        }
        Divider()
        Button("Create Branch from…") { actions.createBranchFrom(ref) }
        Button("Rename…") { actions.renameBranch(ref) }
        Divider()
        Button("Push (Set Upstream)") { Task { await store.push(setUpstream: name) } }
        Divider()
        Button("Copy Name") { actions.copy(name) }
        Button("Delete…", role: .destructive) { actions.deleteBranch(ref) }
            .disabled(ref.isCurrent || ref.isCheckedOutElsewhere)
    }

    @ViewBuilder
    private func remoteGroupMenu(_ remote: GitRemote) -> some View {
        Button("Fetch \(remote.name)") { Task { await store.fetch(remote: remote.name) } }
        Button("Edit Remote…") { store.presentEditRemote(remote) }
        if RemoteURL(remote.fetchURL)?.transport == .ssh {
            Button("SSH Key…") { store.presentSSHKey(for: remote) }
        }
        if RemoteURL(remote.fetchURL)?.transport == .http {
            Button("HTTPS Account…") { store.presentAccount(for: remote) }
        }
        if !remote.fetchURL.isEmpty {
            Button("Copy URL") {
                actions.copy(remote.fetchURL)
                store.info("Copied URL")
            }
        }
        Divider()
        Button("Select All Branches in \(remote.name)") { actions.selectAll(.remoteBranch, remote.name) }
            .disabled(!store.refs.contains { $0.kind == .remoteBranch && $0.remoteName == remote.name })
        Divider()
        Button("Remove Remote…", role: .destructive) { actions.removeRemote(remote) }
    }

    /// The context menu for a row inside a selection of several: every item acts on the whole selection.
    @ViewBuilder
    private func batchMenu(_ kind: SidebarBatchKind) -> some View {
        let batch = batch
        let n = batch.count
        let noun = kind.noun(n).capitalized
        switch kind {
        case .localBranch:
            let refs = store.batchRefs(batch, kind: .localBranch)
            Button("Copy \(n) Names") { actions.copy(refs.map(\.name).joined(separator: "\n")) }
            Divider()
            Button("Delete \(n) \(noun)…", role: .destructive) { actions.requestBatch(.localBranch) }
        case .remoteBranch:
            let refs = store.batchRefs(batch, kind: .remoteBranch)
            Button("Copy \(n) Names") { actions.copy(refs.map(\.name).joined(separator: "\n")) }
            Divider()
            Button("Delete \(n) \(noun)…", role: .destructive) { actions.requestBatch(.remoteBranch) }
        case .tag:
            let refs = store.batchRefs(batch, kind: .tag)
            Button("Push \(n) \(noun)") { Task { await store.pushTags(refs) } }
            Button("Copy \(n) Names") { actions.copy(refs.map(\.name).joined(separator: "\n")) }
            Divider()
            Button("Delete \(n) \(noun)…", role: .destructive) { actions.requestBatch(.tag) }
        case .stash:
            Button("Drop \(n) \(noun)…", role: .destructive) { actions.requestBatch(.stash) }
        case .worktree:
            let worktrees = store.batchWorktrees(batch)
            let lockable = worktrees.filter { !$0.isMain && !$0.isLocked }
            let unlockable = worktrees.filter(\.isLocked)
            if !lockable.isEmpty {
                Button("Lock \(lockable.count) \(kind.noun(lockable.count).capitalized)") {
                    Task { await store.setWorktreesLocked(lockable, true) }
                }
            }
            if !unlockable.isEmpty {
                Button("Unlock \(unlockable.count) \(kind.noun(unlockable.count).capitalized)") {
                    Task { await store.setWorktreesLocked(unlockable, false) }
                }
            }
            Button("Copy \(n) Paths") { actions.copy(worktrees.map(\.path).joined(separator: "\n")) }
            Divider()
            Button("Remove \(n) \(noun)…", role: .destructive) { actions.requestBatch(.worktree) }
        }
        Divider()
        Button("Clear Selection") { actions.clearBatch() }
    }

    @ViewBuilder
    private func remoteMenu(_ ref: GitRef) -> some View {
        let name = ref.name
        Button("Checkout as Local Tracking Branch") { Task { await store.checkoutRemoteBranch(ref) } }
        Button("Review in New Worktree…") { store.reviewInNewWorktree(ref) }
        Button("Merge into Current") { actions.run("Merging…", "Merged \(name)") { try await $0.merge(name) } }
        Button("Preview Merge into Current…") { store.presentMergePreview(source: ref.fullName) }
        Button("Rebase Current onto This") { Task { await store.rebase(onto: name) } }
        Button("Rebase Current onto This (--onto)…") { store.presentRebaseOnto(newBase: name) }
        if let current = store.status.branch ?? store.headSHA.map({ String($0.prefix(8)) }) {
            Button("Compare with \(current)") {
                store.openCompare(baseRef: name, baseLabel: name, targetRef: store.status.branch ?? "HEAD", targetLabel: current, mode: .threeDot)
            }
        }
        Button("Create Branch from…") { actions.createBranchFrom(ref) }
        Divider()
        Button("Copy Name") { actions.copy(name) }
        Divider()
        Button("Delete Remote Branch…", role: .destructive) { actions.deleteBranch(ref) }
    }

    @ViewBuilder
    private func tagMenu(_ ref: GitRef) -> some View {
        let name = ref.name
        Button("Push Tag") { actions.run("Pushing tag…", "Pushed tag \(name)") { try await $0.pushTag(name) } }
        if let head = store.headSHA {
            let headLabel = store.status.branch ?? String(head.prefix(8))
            Button("Compare with \(headLabel)") {
                store.openCompare(baseRef: name, baseLabel: name, targetRef: "HEAD", targetLabel: headLabel)
            }
        }
        Button("Create Branch from…") { actions.createBranchFrom(ref) }
        Divider()
        Button("Copy Name") { actions.copy(name) }
        Divider()
        Button("Delete Tag…", role: .destructive) { actions.deleteTag(ref) }
    }

    @ViewBuilder
    private func stashMenu(_ stash: Stash) -> some View {
        Button("Apply") { actions.run("Applying stash…", "Stash applied") { try await $0.stashApply(stash.ref) } }
        Button("Pop") { actions.run("Popping stash…", "Stash popped") { try await $0.stashPop(stash.ref) } }
        Divider()
        Button("Drop…", role: .destructive) { actions.dropStash(stash) }
    }
}

/// A batch action waiting for confirmation.
private struct SidebarBatchRequest: Identifiable {
    enum Action {
        case deleteBranches([GitRef])
        case deleteRemoteBranches([GitRef])
        case deleteTags([GitRef])
        case dropStashes([Stash])
        case removeWorktrees([GitWorktree])
    }

    let id = UUID()
    let action: Action
    let title: String
    let message: String
}

/// "5 branches selected · Delete… · ✕" above the filter while several rows are picked. Its own view, so only it
/// re-renders as the selection changes. It also keeps the selection honest: rows that disappear on reload leave it,
/// and moving the single selection elsewhere (arrow keys, ⌘1…) ends it.
private struct SidebarBatchBar: View {
    @Bindable var store: RepositoryStore
    let onRequest: (SidebarBatchKind) -> Void

    private var state: SidebarSessionState { store.sessionState.sidebar }

    var body: some View {
        let batch = state.batch
        VStack(spacing: 0) {
            // Always present, so the `onChange`s below keep running while the bar is hidden.
            Color.clear.frame(height: 0)
            if batch.isBatch, let kind = batch.kind {
                HStack(spacing: Spacing.s) {
                    Image(systemName: "checklist")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                    Text("\(batch.count) \(kind.noun(batch.count)) selected")
                        .appFont(.control, .medium)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: Spacing.xs)
                    Button(Self.verb(kind), role: .destructive) { onRequest(kind) }
                        .glassButtonStyle(prominent: false)
                        .controlSize(.small)
                        .help("\(Self.verb(kind)) (⌘⌫)")
                    Button { state.batch.clear() } label: {
                        Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear Selection (Esc)")
                    .accessibilityLabel("Clear Selection")
                }
                .padding(.leading, Spacing.l).padding(.trailing, Spacing.m).padding(.vertical, Spacing.xs)
                .glassCapsule()
                .padding(.horizontal, Spacing.l)
                .padding(.top, Spacing.m)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.18), value: batch.isBatch)
        .onChange(of: store.sidebarSelection) { _, item in
            guard !state.batch.isEmpty else { return }
            if let key = item?.batchKey, state.batch.contains(key) { return }
            state.batch.clear()
        }
        .onChange(of: store.sidebarRefsVersion) { _, _ in prune() }
        .onChange(of: store.stashesVersion) { _, _ in prune() }
        .onChange(of: store.worktreesVersion) { _, _ in prune() }
    }

    private func prune() {
        guard !state.batch.isEmpty else { return }
        state.batch.retain { store.batchKeyExists($0) }
    }

    static func verb(_ kind: SidebarBatchKind) -> String {
        switch kind {
        case .localBranch, .remoteBranch, .tag: "Delete…"
        case .stash: "Drop…"
        case .worktree: "Remove…"
        }
    }
}

private struct SidebarSectionHeaderRow: View {
    let title: String
    let isExpanded: Bool
    let addHelp: String?
    let alwaysShowAdd: Bool
    let onToggle: () -> Void
    let onAdd: (() -> Void)?
    @State private var hovering = false

    var body: some View {
        HStack(spacing: Spacing.xs) {
            Button(action: onToggle) {
                HStack(spacing: Spacing.xs) {
                    Image(systemName: "chevron.right")
                        .appFont(.mini, .semibold)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: SidebarMetrics.chevronSlot)
                    Text(title)
                        .appFont(.caption, .semibold)
                    Spacer(minLength: Spacing.xs)
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, minHeight: SidebarMetrics.itemRowHeight, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointingHandCursor()
            .help("\(isExpanded ? "Collapse" : "Expand") \(title)")
            .accessibilityLabel(title)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            .accessibilityIdentifier("sidebar-section:\(title)")

            if let onAdd {
                Button(action: onAdd) {
                    Image(systemName: "plus")
                        .appFont(.mini, .semibold)
                        .foregroundStyle(hovering ? .primary : .secondary)
                        .frame(width: SidebarMetrics.iconSlot, height: SidebarMetrics.iconSlot)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(hovering || alwaysShowAdd ? 1 : 0)
                .help(addHelp ?? "Add")
                .pointingHandCursor()
            }
        }
        .padding(.horizontal, Spacing.m)
        .frame(height: SidebarMetrics.sectionHeaderHeight, alignment: .bottom)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The whole row, gaps included, counts as hovered. Without this, crossing the gap before the add
        // button ends the hover and hides the button before the pointer reaches it.
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .accessibilityAddTraits(.isHeader)
    }
}

private struct SidebarEmptyHintRow: View {
    let text: String

    var body: some View {
        Text(text)
            .appFont(.micro)
            .foregroundStyle(.tertiary)
            .padding(.horizontal, Spacing.m)
            .frame(height: SidebarMetrics.emptyHintHeight)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct RemoteGroupRow: View, Equatable {
    let remote: GitRemote
    let isExpanded: Bool
    @State private var hovering = false

    static func == (a: RemoteGroupRow, b: RemoteGroupRow) -> Bool {
        a.remote == b.remote && a.isExpanded == b.isExpanded
    }

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: "chevron.right")
                .appFont(.mini, .semibold)
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: SidebarMetrics.chevronSlot, alignment: .center)
            Image(systemName: "cloud")
                .appFont(.row)
                .foregroundStyle(.primary)
                .frame(width: SidebarMetrics.iconSlot, alignment: .center)
            Text(remote.name)
                .appFont(.row)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Spacing.m)
        .frame(height: SidebarMetrics.itemRowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SidebarRowBackground(isSelected: false, isWindowActive: true, hovering: hovering))
        .contentShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .onHover { hovering = $0 }
    }
}

private struct LocalBranchRow: View, Equatable {
    let ref: GitRef
    let isSelected: Bool
    let isWindowActive: Bool
    @State private var hovering = false

    static func == (a: LocalBranchRow, b: LocalBranchRow) -> Bool {
        a.ref == b.ref && a.isSelected == b.isSelected && a.isWindowActive == b.isWindowActive
    }

    private var emphasized: Bool { isSelected && isWindowActive }

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: "arrow.triangle.branch")
                .appFont(.row)
                .foregroundStyle(emphasized ? Palette.onFill : .primary)
                .frame(width: SidebarMetrics.iconSlot, alignment: .center)
            Text(ref.name)
                .appFont(.row, ref.isCurrent ? .semibold : .regular)
                .foregroundStyle(emphasized ? Palette.onFill : .primary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            if ref.isCheckedOutElsewhere {
                Image(systemName: "square.on.square")
                    .appFont(.micro)
                    .foregroundStyle(emphasized ? Palette.onFill.opacity(0.85) : .secondary)
                    .accessibilityLabel("Checked out in another worktree")
            }
            if ref.ahead > 0 { counter("arrow.up", ref.ahead) }
            if ref.behind > 0 { counter("arrow.down", ref.behind) }
            if ref.isCurrent {
                Image(systemName: "checkmark")
                    .appFont(.micro, .bold)
                    .foregroundStyle(emphasized ? Palette.onFill : Palette.accent)
            }
        }
        .padding(.horizontal, Spacing.m)
        .frame(maxWidth: .infinity, minHeight: SidebarMetrics.itemRowHeight,
               maxHeight: SidebarMetrics.itemRowHeight, alignment: .leading)
        .background(SidebarRowBackground(isSelected: isSelected, isWindowActive: isWindowActive, hovering: hovering))
        .contentShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func counter(_ symbol: String, _ n: Int) -> some View {
        HStack(spacing: 1) {
            Image(systemName: symbol).appFont(.nano, .bold)
            Text("\(n)").appFont(.micro, .medium).monospacedDigit()
        }
        .foregroundStyle(emphasized ? Palette.onFill.opacity(0.85) : .secondary)
    }
}

private struct WorktreeRow: View, Equatable {
    let worktree: GitWorktree
    let isDirty: Bool
    let isSelected: Bool
    let isWindowActive: Bool
    @State private var hovering = false

    static func == (a: WorktreeRow, b: WorktreeRow) -> Bool {
        a.worktree == b.worktree && a.isDirty == b.isDirty
            && a.isSelected == b.isSelected && a.isWindowActive == b.isWindowActive
    }

    private var emphasized: Bool { isSelected && isWindowActive }

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: worktree.isPrunable ? "exclamationmark.triangle" : "square.on.square")
                .appFont(.row)
                .foregroundStyle(emphasized ? Palette.onFill : worktree.isPrunable ? Palette.warning : .primary)
                .frame(width: SidebarMetrics.iconSlot, alignment: .center)
            Text(worktree.name)
                .appFont(.row, worktree.isCurrent ? .semibold : .regular)
                .foregroundStyle(emphasized ? Palette.onFill : worktree.isPrunable ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            Spacer(minLength: Spacing.xs)
            Text(worktree.isPrunable ? "missing" : worktree.refLabel)
                .appFont(.micro)
                .foregroundStyle(emphasized ? Palette.onFill.opacity(0.85) : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if isDirty {
                Circle()
                    .fill(emphasized ? Palette.onFill : Palette.warning)
                    .frame(width: 6, height: 6)
                    .accessibilityLabel("Uncommitted changes")
            }
            if worktree.isLocked {
                Image(systemName: "lock.fill")
                    .appFont(.micro)
                    .foregroundStyle(emphasized ? Palette.onFill.opacity(0.85) : .secondary)
                    .accessibilityLabel("Locked")
            }
            if worktree.isCurrent {
                Image(systemName: "checkmark")
                    .appFont(.micro, .bold)
                    .foregroundStyle(emphasized ? Palette.onFill : Palette.accent)
            }
        }
        .padding(.horizontal, Spacing.m)
        .frame(maxWidth: .infinity, minHeight: SidebarMetrics.itemRowHeight,
               maxHeight: SidebarMetrics.itemRowHeight, alignment: .leading)
        .background(SidebarRowBackground(isSelected: isSelected, isWindowActive: isWindowActive, hovering: hovering))
        .contentShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct SubmoduleRow: View, Equatable {
    let submodule: GitSubmodule
    @State private var hovering = false

    static func == (a: SubmoduleRow, b: SubmoduleRow) -> Bool {
        a.submodule == b.submodule
    }

    private var iconName: String {
        switch submodule.state {
        case .conflicted: "exclamationmark.triangle"
        case .commitChanged: "shippingbox.fill"
        case .clean, .uninitialized: "shippingbox"
        }
    }

    private var iconColor: Color {
        switch submodule.state {
        case .conflicted: Palette.conflict
        case .uninitialized: .secondary
        case .commitChanged: Palette.accent
        case .clean: .primary
        }
    }

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: iconName)
                .appFont(.row)
                .foregroundStyle(iconColor)
                .frame(width: SidebarMetrics.iconSlot, alignment: .center)
            Text(submodule.depth == 0 ? submodule.path : submodule.displayName)
                .appFont(.row)
                .foregroundStyle(submodule.isInitialized ? .primary : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            Spacer(minLength: Spacing.xs)
            Text(submodule.refLabel)
                .appFont(.micro)
                .foregroundStyle(submodule.state == .conflicted ? Palette.conflict : .secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            if submodule.isDirty {
                Circle()
                    .fill(Palette.warning)
                    .frame(width: 6, height: 6)
                    .accessibilityLabel("Uncommitted changes")
            } else if submodule.state == .commitChanged {
                Circle()
                    .fill(Palette.accent)
                    .frame(width: 6, height: 6)
                    .accessibilityLabel("Commit differs from parent")
            }
        }
        .padding(.leading, Spacing.m + CGFloat(submodule.depth) * 14)
        .padding(.trailing, Spacing.m)
        .frame(height: SidebarMetrics.itemRowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SidebarRowBackground(isSelected: false, isWindowActive: true, hovering: hovering))
        .contentShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .onHover { hovering = $0 }
    }
}

private struct RemoteBranchRow: View, Equatable {
    let shortName: String
    let isSelected: Bool
    let isWindowActive: Bool
    @State private var hovering = false

    static func == (a: RemoteBranchRow, b: RemoteBranchRow) -> Bool {
        a.shortName == b.shortName && a.isSelected == b.isSelected && a.isWindowActive == b.isWindowActive
    }

    private var emphasized: Bool { isSelected && isWindowActive }

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: "arrow.triangle.branch")
                .appFont(.row)
                .foregroundStyle(emphasized ? Palette.onFill : .primary)
                .frame(width: SidebarMetrics.iconSlot, alignment: .center)
            Text(shortName)
                .appFont(.row)
                .foregroundStyle(emphasized ? Palette.onFill : .primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.leading, SidebarMetrics.remoteChildIndent)
        .padding(.trailing, Spacing.m)
        .frame(height: SidebarMetrics.itemRowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SidebarRowBackground(isSelected: isSelected, isWindowActive: isWindowActive, hovering: hovering))
        .contentShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct SimpleItemRow: View, Equatable {
    let title: String
    let systemImage: String
    let isSelected: Bool
    let isWindowActive: Bool
    @State private var hovering = false

    static func == (a: SimpleItemRow, b: SimpleItemRow) -> Bool {
        a.title == b.title && a.systemImage == b.systemImage
            && a.isSelected == b.isSelected && a.isWindowActive == b.isWindowActive
    }

    private var emphasized: Bool { isSelected && isWindowActive }

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: systemImage)
                .appFont(.row)
                .foregroundStyle(emphasized ? Palette.onFill : .primary)
                .frame(width: SidebarMetrics.iconSlot, alignment: .center)
            Text(title)
                .appFont(.row)
                .foregroundStyle(emphasized ? Palette.onFill : .primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Spacing.m)
        .frame(height: SidebarMetrics.itemRowHeight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(SidebarRowBackground(isSelected: isSelected, isWindowActive: isWindowActive, hovering: hovering))
        .contentShape(RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .onHover { hovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

private struct SidebarRowBackground: View {
    let isSelected: Bool
    let isWindowActive: Bool
    let hovering: Bool

    var body: some View {
        if isSelected || hovering {
            RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                .fill(fillColor)
        }
    }

    private var fillColor: Color {
        if isSelected {
            return isWindowActive ? Palette.accent : Color.primary.opacity(0.12)
        }
        return hovering ? Color.primary.opacity(0.06) : .clear
    }
}

/// Persists and restores the enclosing `NSScrollView`'s vertical scroll offset per repository on macOS 14+
/// without writing into SwiftUI `@State` during scrolling.
private struct SidebarScrollBridge: NSViewRepresentable {
    let repoID: ObjectIdentifier
    let scroll: ScrollOffsetBox

    func makeCoordinator() -> Coordinator { Coordinator(repoID: repoID, scroll: scroll) }

    func makeNSView(context: Context) -> BridgeView {
        let view = BridgeView()
        view.onAttach = { [weak coordinator = context.coordinator] scrollView in
            coordinator?.attach(scrollView)
        }
        return view
    }

    func updateNSView(_ nsView: BridgeView, context: Context) {
        context.coordinator.update(repoID: repoID, scroll: scroll, scrollView: nsView.enclosingScrollView)
    }

    static func dismantleNSView(_ nsView: BridgeView, coordinator: Coordinator) {
        coordinator.detach()
    }

    final class BridgeView: NSView {
        var onAttach: ((NSScrollView) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let scrollView = enclosingScrollView {
                onAttach?(scrollView)
            }
        }
        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            if let scrollView = enclosingScrollView {
                onAttach?(scrollView)
            }
        }
    }

    @MainActor
    final class Coordinator {
        private var repoID: ObjectIdentifier
        private var scroll: ScrollOffsetBox
        private weak var scrollView: NSScrollView?
        private var boundsObserver: NSObjectProtocol?
        private var isRestoring = false

        init(repoID: ObjectIdentifier, scroll: ScrollOffsetBox) {
            self.repoID = repoID
            self.scroll = scroll
        }

        func attach(_ scrollView: NSScrollView) {
            if self.scrollView === scrollView { return }
            detach()
            self.scrollView = scrollView
            let clipView = scrollView.contentView
            clipView.postsBoundsChangedNotifications = true
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: clipView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.recordScroll() }
            }
            restoreScroll()
        }

        func update(repoID: ObjectIdentifier, scroll: ScrollOffsetBox, scrollView: NSScrollView?) {
            if let scrollView, self.scrollView !== scrollView {
                attach(scrollView)
            }
            let repoChanged = self.repoID != repoID
            if repoChanged {
                recordScroll()
                self.repoID = repoID
                self.scroll = scroll
                restoreScroll()
            } else {
                self.scroll = scroll
            }
        }

        func detach() {
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
                self.boundsObserver = nil
            }
            scrollView = nil
        }

        private func recordScroll() {
            guard !isRestoring, let clipView = scrollView?.contentView else { return }
            let y = max(0, clipView.bounds.origin.y)
            if scroll.y != y {
                scroll.lastMovement = .now
                scroll.y = y
            }
        }

        private func restoreScroll() {
            guard let scrollView else { return }
            let targetY = scroll.y
            let apply = { [weak self, weak scrollView] in
                guard let self, let scrollView, let docView = scrollView.documentView else { return }
                let clipView = scrollView.contentView
                let maxY = max(0, docView.frame.height - clipView.bounds.height)
                let clamped = min(max(0, targetY), maxY)
                self.isRestoring = true
                clipView.setBoundsOrigin(NSPoint(x: clipView.bounds.origin.x, y: clamped))
                scrollView.reflectScrolledClipView(clipView)
                self.isRestoring = false
            }
            apply()
            // Re-apply once layout of the new repo's rows settles (needed if the previous repo had shorter content).
            DispatchQueue.main.async(execute: apply)
        }
    }
}
