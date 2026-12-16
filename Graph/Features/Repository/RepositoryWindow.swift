import AppKit
import SwiftUI

/// Root of the multi-tab workspace window: renders the Liquid Glass tab bar and the active tab's content.
struct WorkspaceWindow: View {
    @Environment(AppState.self) private var appState
    @Environment(WorkspaceStore.self) private var workspace
    @Environment(\.controlActiveState) private var activeState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        @Bindable var workspace = workspace

        // One view for every state, so the split view, toolbar and tab strip stay alive across tab switches.
        RepositoryContentView(store: workspace.activeStore, workspace: workspace)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .openDesignSystemOnLaunch()
        .background(WorkspaceWindowAccessor(workspace: workspace))
        .focusedSceneValue(\.repositoryStore, workspace.activeStore)
        .focusedSceneValue(\.workspaceStore, workspace)
        .onAppear {
            QuickCommitController.shared.openWorkspaceAction = { openWindow(id: "workspace") }
            QuickCommitController.shared.openSettingsAction = { SettingsWindowController.shared.show() }
            if workspace.tabs.isEmpty {
                workspace.presentOpenRepository()
            } else {
                // Only the active tab loads full history; background tabs stay lazy with lightweight badge probes.
                workspace.bootstrapOnAppear()
            }
            openLaunchArgument()
        }
        .onDisappear {
            workspace.isWindowKey = false
            workspace.stopAllWatchers()
        }
        .onChange(of: activeState, initial: true) { _, state in
            workspace.isWindowKey = (state == .key)
        }
        .onChange(of: activeState) { _, state in
            // Revalidate the visible tab asynchronously after activation settles (using zero-subprocess
            // metadata fingerprinting first) and flag background tabs to refresh on their next visit.
            if state == .key {
                workspace.markBackgroundTabsStale()
                workspace.activeStore?.scheduleFocusRevalidation()
            } else {
                workspace.activeStore?.noteWindowResignedKey()
            }
        }
        // On a view of its own, so it doesn't compete with the sheets below.
        .background(Color.clear.askpassPrompts(.window))
        // Folders opened from Finder, the Dock or the CLI that need an answer or couldn't be opened.
        .alert(folderPromptTitle, isPresented: folderPromptBinding, presenting: workspace.folderPrompt) { prompt in
            switch prompt {
            case .initialize(let folder):
                Button("Initialize Repository") { Task { await workspace.initializeRepository(at: folder) } }
                Button("Cancel", role: .cancel) {}
            case .error:
                Button("OK", role: .cancel) {}
            }
        } message: { prompt in
            switch prompt {
            case .initialize:
                Text("Graph can start tracking this folder with Git on a “main” branch. Your existing files are left as they are.")
            case .error(_, let message):
                Text(message)
            }
        }
        .sheet(item: $workspace.activeSheet) { sheet in
            let defaultParent = workspace.activeStore?.repo.url.deletingLastPathComponent()
                ?? appState.recentRepositories.first?.deletingLastPathComponent()
                ?? FileManager.default.homeDirectoryForCurrentUser
            let replacingID = workspace.activeTab?.isNewTab == true ? workspace.activeTabID : nil

            switch sheet {
            case .open:
                OpenRepositoryDialog(workspace: workspace)
            case .clone:
                CloneRepositorySheet(defaultParentDirectory: defaultParent) { newURL, unsavedHost in
                    workspace.openRepository(newURL, replacingTabID: replacingID)
                    if let unsavedHost { workspace.notify(.unsavedSignIn(host: unsavedHost), for: newURL) }
                }
            case .create:
                CreateRepositorySheet(defaultParentDirectory: defaultParent) { newURL in
                    workspace.openRepository(newURL, replacingTabID: replacingID)
                }
            }
        }
    }

    private var folderPromptTitle: String {
        switch workspace.folderPrompt {
        case .initialize(let folder): "“\(folder.lastPathComponent)” isn't a Git repository"
        case .error(let title, _): title
        case nil: ""
        }
    }

    private var folderPromptBinding: Binding<Bool> {
        Binding(get: { workspace.folderPrompt != nil }, set: { if !$0 { workspace.folderPrompt = nil } })
    }

    @MainActor private static var handledLaunchArgument = false

    /// Supports `open -a Graph --env GRAPH_OPEN_REPO=/path/to/repo`.
    private func openLaunchArgument() {
        guard !Self.handledLaunchArgument else { return }
        Self.handledLaunchArgument = true
        var isDir: ObjCBool = false
        guard let path = ProcessInfo.processInfo.environment["GRAPH_OPEN_REPO"],
              FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { return }
        Task { await workspace.openFolder(URL(fileURLWithPath: path)) }
    }
}

/// Reports the hosting `NSWindow` to the workspace and claims ⌘W for it while this view is installed.
private struct WorkspaceWindowAccessor: NSViewRepresentable {
    let workspace: WorkspaceStore

    func makeNSView(context: Context) -> WindowObserverView {
        WindowObserverView(workspace: workspace)
    }

    func updateNSView(_ nsView: WindowObserverView, context: Context) {}

    static func dismantleNSView(_ nsView: WindowObserverView, coordinator: ()) {
        nsView.removeKeyMonitor()
    }

    final class WindowObserverView: NSView {
        private let workspace: WorkspaceStore
        private var keyMonitor: Any?
        private var flagsMonitor: Any?
        private var resignObserver: NSObjectProtocol?

        init(workspace: WorkspaceStore) {
            self.workspace = workspace
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeKeyMonitor()
            guard let window else { return }
            workspace.window = window
            if QuickCommitController.shared.consumeSuppressInitialWorkspaceWindow() {
                window.orderOut(nil)
            }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [workspace] event in
                MainActor.assumeIsolated {
                    workspace.shortcutHints.hide()
                    return GraphCommands.handleCloseShortcut(event, workspace: workspace) ? nil : event
                }
            }
            // Local monitors are app-wide: only the key window reacts, the others stay clear.
            flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [workspace, weak window] event in
                MainActor.assumeIsolated {
                    if window?.isKeyWindow == true {
                        workspace.shortcutHints.flagsChanged(event.modifierFlags)
                    } else {
                        workspace.shortcutHints.hide()
                    }
                    return event
                }
            }
            resignObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didResignKeyNotification, object: window, queue: .main
            ) { [workspace] _ in
                MainActor.assumeIsolated { workspace.shortcutHints.hide() }
            }
        }

        func removeKeyMonitor() {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
            if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
            flagsMonitor = nil
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
            resignObserver = nil
            workspace.shortcutHints.hide()
        }
    }
}

/// The window's split view. Without a `store` (New Tab, no tabs, loading, error) the sidebar and toolbar are
/// inert placeholders and the detail column explains why.
struct RepositoryContentView: View {
    let store: RepositoryStore?
    @Bindable var workspace: WorkspaceStore
    @AppStorage(CommitInspectorStyle.storageKey) private var inspectorStyleRaw = CommitInspectorStyle.rightPanel.rawValue
    /// Last measured compact state. `onGeometryChange` only fires when it flips, so a store that takes over this
    /// view on a tab switch is told explicitly.
    @State private var isCompact = false

    private var inspectorStyle: CommitInspectorStyle {
        CommitInspectorStyle(rawValue: inspectorStyleRaw) ?? .rightPanel
    }

    var body: some View {
        NavigationSplitView(columnVisibility: $workspace.columnVisibility) {
            Group {
                if let store {
                    // Single live SidebarView reused across horizontal tabs; per-tab filter, expansion and scroll
                    // offset are restored synchronously from `store.sessionState.sidebar`.
                    SidebarView(store: store)
                        .environment(workspace.shortcutHints)
                } else {
                    PlaceholderSidebarView()
                }
            }
            .navigationSplitViewColumnWidth(min: Sizing.sidebarWidth.min, ideal: Sizing.sidebarWidth.ideal, max: Sizing.sidebarWidth.max)
        } detail: {
            VStack(spacing: 0) {
                WorkspaceTabBar(workspace: workspace)
                Group {
                    if let store {
                        DetailPaneHost(store: store, isStoreLive: isOpenInWorkspace)
                    } else {
                        placeholderDetail
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            // Attached to the whole detail column (tab strip included) so the panel runs up to the toolbar
            // and the tab strip only spans the content beside it.
            .inspector(isPresented: inspectorBinding) {
                if let store {
                    // Reads the selection itself, so moving it re-evaluates this panel and not the whole split view.
                    CommitInspectorHost(store: store)
                        .inspectorColumnWidth(
                            min: Sizing.commitInspectorWidth.min,
                            ideal: Sizing.commitInspectorWidth.ideal,
                            max: Sizing.commitInspectorWidth.max
                        )
                }
            }
            // The minimum goes on the column *including* the inspector. Put before `.inspector`, it would apply to
            // the content beside the panel only, so the window minimum became sidebar + 780 + inspector width: a
            // wide sidebar and inspector pushed the window past the screen edge and it could not be shrunk back.
            .frame(minWidth: Sizing.repositoryMin.width,
                   minHeight: Sizing.repositoryMin.height)
        }
        .onGeometryChange(for: Bool.self) { $0.size.width < Sizing.compactToolbarBelow } action: { compact in
            // Hop out of the layout pass before touching observable state.
            Task { @MainActor in
                isCompact = compact
                store?.isCompactWindow = compact
            }
        }
        .onChange(of: store.map(ObjectIdentifier.init), initial: true) {
            if let store, store.isCompactWindow != isCompact { store.isCompactWindow = isCompact }
        }
        .modifier(RepositoryWindowTitleModifier(store: store, fallbackTitle: workspace.activeTab?.repoName ?? "Graph"))
        .toolbar {
            if let store {
                RepositoryToolbar(store: store, workspace: workspace)
            } else {
                PlaceholderToolbar(workspace: workspace)
            }
        }
        // On a layer of their own, so the split view keeps its identity when a repository comes or goes.
        .overlay {
            if let store { RepositoryPrompts(store: store) }
        }
    }

    @ViewBuilder
    private var placeholderDetail: some View {
        if case .repository(_, _, let error) = workspace.activeTab?.content {
            if let error {
                ContentUnavailableView("Not a Git Repository", systemImage: "exclamationmark.triangle", description: Text(error))
            } else {
                ProgressView()
            }
        } else {
            // A New Tab, or every tab closed: the window stays until ⌘W is pressed again.
            EmptyWorkspaceView(workspace: workspace)
        }
    }

    private func isOpenInWorkspace(_ candidate: RepositoryStore) -> Bool {
        workspace.tabs.contains { $0.store === candidate }
    }

    private var inspectorBinding: Binding<Bool> {
        Binding(
            get: {
                guard let store else { return false }
                return inspectorStyle == .rightPanel
                    && store.isShowingHistory
                    && store.showCommitInspector
                    && store.hasSelectedCommit
            },
            set: { newValue in
                if inspectorStyle == .rightPanel {
                    store?.showCommitInspector = newValue
                }
            }
        )
    }
}

/// Isolates `store.status` and `store.headSHA` reads for the window title/subtitle so status updates
/// do not invalidate the outer `NavigationSplitView`.
private struct RepositoryWindowTitleModifier: ViewModifier {
    let store: RepositoryStore?
    let fallbackTitle: String

    func body(content: Content) -> some View {
        content
            .navigationTitle(store?.name ?? fallbackTitle)
            .navigationSubtitle(store.map(Self.subtitle) ?? "")
    }

    private static func subtitle(for store: RepositoryStore) -> String {
        var parts: [String] = []
        if let b = store.status.branch { parts.append(b) } else if let h = store.headSHA { parts.append("detached @ \(h.prefix(8))") }
        if store.status.ahead > 0 { parts.append("↑\(store.status.ahead)") }
        if store.status.behind > 0 { parts.append("↓\(store.status.behind)") }
        return parts.joined(separator: "  ")
    }
}

/// Hosts the active repository's detail pane with O(1) view count across the entire window:
/// - `History`, `Changes`, and `Reflog` mount lazily on first visit and reuse their single AppKit table/composer
///   hierarchy across both sidebar switches and horizontal repo tab switches (restoring per-tab state from
///   `store.sessionState`), so warm switches flip geometry without tearing down `NSTableView`/`NSTextView`.
/// - `Conflicts` and `Stash` mount strictly on-demand while selected and unmount when left, while restoring
///   cached data and selection from `store.sessionState`.
private struct DetailPaneHost: View {
    let store: RepositoryStore
    let isStoreLive: (RepositoryStore) -> Bool

    private static var hiddenOffset: CGFloat { 100_000 }

    private enum ActivePaneKind: Equatable {
        case history, changes, conflicts, reflog, stash
    }

    /// Last repository shown in each lazily-mounted pane. Updating a hidden pane only when it becomes active
    /// ensures switching horizontal tabs on `History` does zero work in `Changes` or `Reflog`, while switching
    /// sidebar panes within the same tab flips geometry with zero view teardown.
    @State private var historyStore: RepositoryStore?
    @State private var changesStore: RepositoryStore?
    @State private var reflogStore: RepositoryStore?

    private var activeKind: ActivePaneKind {
        switch store.sidebarSelection {
        case .changes: .changes
        case .conflicts: .conflicts
        case .reflog: .reflog
        case .stash: .stash
        case .branch, .tag, .history, .none: .history
        }
    }

    private var resolvedHistoryStore: RepositoryStore? {
        activeKind == .history ? store : historyStore
    }

    private var resolvedChangesStore: RepositoryStore? {
        activeKind == .changes ? store : changesStore
    }

    private var resolvedReflogStore: RepositoryStore? {
        activeKind == .reflog ? store : reflogStore
    }

    private var changesPrefetchKey: String {
        guard activeKind == .history, store.hasLoadedOnce, !store.status.isClean else { return "" }
        let targetID = store.sessionState.changes.activeID
            ?? store.status.staged.first?.id
            ?? store.status.unstaged.first?.id
            ?? ""
        return "\(store.id)|\(targetID)|\(store.workingTreeVersion)"
    }

    var body: some View {
        let kind = activeKind
        ZStack {
            if let hStore = resolvedHistoryStore {
                CommitGraphView(store: hStore)
                    .offset(x: kind == .history ? 0 : Self.hiddenOffset)
                    .zIndex(kind == .history ? 1 : 0)
            }

            if let cStore = resolvedChangesStore {
                ChangesView(store: cStore)
                    .offset(x: kind == .changes ? 0 : Self.hiddenOffset)
                    .zIndex(kind == .changes ? 1 : 0)
            }

            if let rStore = resolvedReflogStore {
                ReflogView(store: rStore)
                    .offset(x: kind == .reflog ? 0 : Self.hiddenOffset)
                    .zIndex(kind == .reflog ? 1 : 0)
            }

            switch store.sidebarSelection {
            case .conflicts:
                MergeConflictView(store: store)
                .zIndex(2)
            case .stash(let stash):
                StashDetailView(store: store, stash: stash)
                    .zIndex(2)
            case .changes, .reflog, .branch, .tag, .history, .none:
                EmptyView()
            }
        }
        .clipped()
        .onChange(of: activeKind, initial: true) { oldKind, newKind in
            syncBoundStores(kind: newKind)
            if oldKind != newKind {
                NSApp.keyWindow?.makeFirstResponder(nil)
            }
        }
        .onChange(of: store.id) { _, _ in
            syncBoundStores(kind: activeKind)
            NSApp.keyWindow?.makeFirstResponder(nil)
        }
        .task(id: changesPrefetchKey) {
            guard !changesPrefetchKey.isEmpty else { return }
            // Wait for History to settle before quietly warming the active/first Changes file diff.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, activeKind == .history else { return }
            let session = store.sessionState.changes
            let index = session.listCache.index(staged: store.status.staged, unstaged: store.status.unstaged)
            let reconciled = index.reconciled(selection: session.selection, activeID: session.activeID)
            guard let fileID = reconciled.activeID, let change = index.change(fileID) else { return }
            let source: DiffSource = change.staged ? .staged(path: change.path) : .workingTree(path: change.path)
            let token = "\(change.id)|\(change.additions)|\(change.deletions)|\(session.diffRefresh)|\(store.workingTreeVersion)"
            await DiffViewModel.prefetch(
                repo: store.repo,
                source: source,
                refreshToken: token,
                hunkEditing: true,
                changesSession: session
            )
        }
    }

    private func syncBoundStores(kind: ActivePaneKind) {
        switch kind {
        case .history: historyStore = store
        case .changes: changesStore = store
        case .reflog: reflogStore = store
        case .conflicts, .stash: break
        }
        // Release any closed repository tab so an inactive pane never retains a closed store.
        if let h = historyStore, h !== store, !isStoreLive(h) { historyStore = nil }
        if let c = changesStore, c !== store, !isStoreLive(c) { changesStore = nil }
        if let r = reflogStore, r !== store, !isStoreLive(r) { reflogStore = nil }
    }
}

/// Inspector content for the selected commit. A view of its own so that `selectedCommit` is read here and the window's
/// body (split view, toolbar, tab strip) does not depend on which commit is selected.
private struct CommitInspectorHost: View {
    let store: RepositoryStore
    @AppStorage(CommitInspectorStyle.storageKey) private var inspectorStyleRaw = CommitInspectorStyle.rightPanel.rawValue

    var body: some View {
        // The split view builds inspector content even while the panel is closed (bottom panel style); don't build the
        // detail then. Only the style is checked: the panel's own presentation state decides when it slides shut.
        if inspectorStyleRaw == CommitInspectorStyle.rightPanel.rawValue, let commit = store.selectedCommit {
            CommitDetailView(store: store, commit: commit, accent: store.selectedCommitAccent)
        }
    }
}

extension RepositoryStore: Identifiable {
    nonisolated var id: ObjectIdentifier { ObjectIdentifier(self) }
}

/// The active repository's toast, confirmations and sheets.
private struct RepositoryPrompts: View {
    @Bindable var store: RepositoryStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        toastLayer
            .modifier(BranchManagementPrompts(store: store))
            .confirmationDialog("Local changes would be overwritten",
                                isPresented: Binding(get: { store.pendingStashCheckout != nil },
                                                     set: { if !$0 { store.pendingStashCheckout = nil } }),
                                titleVisibility: .visible) {
                Button("Stash & Checkout") {
                    if let target = store.pendingStashCheckout { Task { await store.stashAndCheckout(target) } }
                }
                Button("Cancel", role: .cancel) { store.pendingStashCheckout = nil }
            } message: {
                Text("Checking out \(store.pendingStashCheckout?.label ?? "") would overwrite your uncommitted changes. Stash them (kept in the stash list) and switch?")
            }
            .confirmationDialog("Force push with lease?", isPresented: $store.confirmForcePush, titleVisibility: .visible) {
                Button("Force Push", role: .destructive) { Task { await store.push(forceWithLease: true) } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This overwrites \(store.status.upstream ?? "the remote branch") with your local \(store.status.branch ?? "branch"). It is refused if someone else pushed commits you haven't fetched.")
            }
            .confirmationDialog("This commit is already on a remote", isPresented: $store.confirmUndoPublishedCommit, titleVisibility: .visible) {
                Button("Undo Anyway", role: .destructive) { Task { await store.undoLastCommit(confirmed: true) } }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Undoing a pushed commit rewrites history. You'll need to force push afterwards, and anyone who pulled it will be affected.")
            }
            .sheet(item: $store.remoteLogSheet) { log in
                RemoteLogSheet(log: log)
            }
            .sheet(item: $store.remoteEditor) { mode in
                RemoteEditorSheet(store: store, mode: mode)
            }
            .sheet(item: $store.sshKeyRequest) { request in
                SSHKeySheet(store: store, request: request)
            }
            .sheet(item: $store.accountRequest) { request in
                AccountSheet(store: store, request: request)
            }
            .sheet(isPresented: $store.showCommitIdentity) {
                CommitIdentitySheet(repository: store.repo.url).id(store.repo.url)
            }
            .sheet(item: $store.worktreeEditor) { mode in
                WorktreeEditorSheet(store: store, mode: mode)
            }
            .sheet(item: $store.submoduleEditor) { mode in
                SubmoduleEditorSheet(store: store, mode: mode)
            }
            .sheet(item: $store.stashSheetRequest) { request in
                StashSheet(store: store, request: request)
            }
            .sheet(item: $store.rebaseOntoRequest) { request in
                RebaseOntoSheet(store: store, request: request)
            }
            .sheet(item: $store.interactiveRebaseRequest) { request in
                InteractiveRebaseSheet(store: store, request: request)
            }
            .onChange(of: store.diffRequest) { _, source in
                guard let source else { return }
                let showBlame = store.diffRequestShowBlame
                store.diffRequestShowBlame = false
                openWindow(id: "diff", value: DiffWindowRequest(repoPath: store.repo.url.path, source: source, showBlame: showBlame))
                store.diffRequest = nil
            }
            .onChange(of: store.compareRequest) { _, request in
                guard let request else { return }
                store.compareRequest = nil
                openWindow(id: "compare", value: request)
            }
    }

    /// Fills the window without taking clicks, except on the toast itself.
    private var toastLayer: some View {
        ZStack(alignment: .bottom) {
            Color.clear.allowsHitTesting(false)
            if let toast = store.toast {
                ToastView(toast: toast,
                          onAction: { store.perform($0, from: toast) },
                          onDismiss: { withAnimation { store.toast = nil } })
                    .padding(.bottom, 18)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .task(id: toast.id) {
                        guard toast.actions.isEmpty || toast.kind == .success else { return }
                        let delay: Int = !toast.actions.isEmpty ? 8 : (toast.kind == .error ? 6 : 3)
                        try? await Task.sleep(for: .seconds(delay))
                        withAnimation { if store.toast?.id == toast.id { store.toast = nil } }
                    }
            }
        }
        .animation(.spring(duration: 0.35), value: store.toast)
    }
}

private struct BranchManagementPrompts: ViewModifier {
    @Bindable var store: RepositoryStore

    private var deleteTitle: String {
        guard let ref = store.branchToDelete else { return "" }
        return ref.kind == .remoteBranch ? "Delete “\(ref.name)” from the remote?" : "Delete branch “\(ref.name)”?"
    }

    func body(content: Content) -> some View {
        content
            .alert("Rename Branch",
                   isPresented: Binding(get: { store.branchToRename != nil }, set: { if !$0 { store.branchToRename = nil } }),
                   presenting: store.branchToRename) { ref in
                TextField("New name", text: $store.branchRenameDraft)
                Button("Rename") {
                    let new = store.branchRenameDraft.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: " ", with: "-")
                    guard !new.isEmpty, new != ref.name else { return }
                    Task {
                        await store.perform("Renaming branch…", success: "Renamed \(ref.name) to \(new)") {
                            try await $0.renameBranch(ref.name, to: new)
                        }
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: { ref in
                Text("Renames the local branch “\(ref.name)”.")
            }
            .confirmationDialog(deleteTitle,
                                isPresented: Binding(get: { store.branchToDelete != nil }, set: { if !$0 { store.branchToDelete = nil } }),
                                titleVisibility: .visible, presenting: store.branchToDelete) { ref in
                if ref.kind == .remoteBranch {
                    Button("Delete Remote Branch", role: .destructive) {
                        Task {
                            await store.perform("Deleting remote branch…", success: "Deleted \(ref.name)") {
                                try await $0.deleteRemoteBranch(ref.name)
                            }
                        }
                    }
                } else {
                    Button("Delete", role: .destructive) { Task { await store.deleteBranch(ref, force: false) } }
                    Button("Force Delete", role: .destructive) { Task { await store.deleteBranch(ref, force: true) } }
                }
                Button("Cancel", role: .cancel) {}
            } message: { ref in
                if ref.kind == .remoteBranch {
                    Text("This removes the branch from the server for everyone who uses the remote.")
                } else {
                    Text("Force delete removes the branch even if it has unmerged commits.")
                }
            }
    }
}
