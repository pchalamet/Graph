import AppKit
import SwiftUI

private struct RepositoryStoreKey: FocusedValueKey {
    typealias Value = RepositoryStore
}

private struct WorkspaceStoreKey: FocusedValueKey {
    typealias Value = WorkspaceStore
}

private struct DiffWindowActionsKey: FocusedValueKey {
    typealias Value = DiffWindowCommandActions
}

struct DiffWindowCommandActions {
    var isFilePreview = false
    let showCommitFiles: Bool
    let currentMode: DiffViewMode
    let setMode: @MainActor (DiffViewMode) -> Void
    let toggleHistory: @MainActor () -> Void
    let toggleInfo: @MainActor () -> Void
    let toggleBlame: @MainActor () -> Void
    let focusFind: @MainActor () -> Void
    let focusFilter: @MainActor () -> Void
}

extension FocusedValues {
    /// The store of the focused repository tab.
    var repositoryStore: RepositoryStore? {
        get { self[RepositoryStoreKey.self] }
        set { self[RepositoryStoreKey.self] = newValue }
    }

    /// The workspace store of the focused tabbed workspace window.
    var workspaceStore: WorkspaceStore? {
        get { self[WorkspaceStoreKey.self] }
        set { self[WorkspaceStoreKey.self] = newValue }
    }

    /// Actions of the focused standalone diff window.
    var diffWindowActions: DiffWindowCommandActions? {
        get { self[DiffWindowActionsKey.self] }
        set { self[DiffWindowActionsKey.self] = newValue }
    }
}

/// "Repository" menu: remote, branch, stash, staging, and refresh operations with their keyboard shortcuts.
struct RepositoryCommands: Commands {
    @FocusedValue(\.repositoryStore) private var focusedStore
    @State private var quickCommit = QuickCommitController.shared
    private var store: RepositoryStore? {
        quickCommit.isPanelKey ? nil : focusedStore
    }
    private var launcher: QuickLaunchStore { QuickLaunchStore.shared }

    var body: some Commands {
        CommandMenu("Repository") {
            Button("Switch Repository…") { store?.showRepoSwitcher = true }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                .disabled(store == nil)
            Button("Commit Identity…") { store?.showCommitIdentity = true }
                .disabled(store == nil)
            Menu("Open In") {
                Button("Finder") {
                    if let store { launcher.openInFinder(store.repo.url) }
                }
                let terminal = launcher.preferredTerminal
                if let terminal {
                    Button(terminal.name) { launch(terminal) }
                }
                let otherApps = launcher.editorAndCustomApps.filter { $0.id != terminal?.id }
                if !otherApps.isEmpty {
                    Divider()
                    ForEach(otherApps) { app in
                        Button(app.name) { launch(app) }
                    }
                }
                Divider()
                Button("Other App…") {
                    guard let store,
                          let appURL = launcher.chooseCustomApp(for: store.name) else { return }
                    let app = launcher.addCustomApp(url: appURL)
                    launch(app)
                }
                Button("Copy Repository Path") {
                    guard let store else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(store.repo.url.path, forType: .string)
                    store.toast = Toast(kind: .info, message: "Copied repository path")
                }
            }
            .disabled(store == nil)
            // Opens the repository in the terminal chosen under Settings › General › Open In.
            Button(launcher.shortcutTerminal.map { "Open in \($0.name)" } ?? "Open in Terminal") {
                if let terminal = launcher.shortcutTerminal { launch(terminal) }
            }
            .keyboardShortcut("`", modifiers: .control)
            .disabled(store == nil || launcher.shortcutTerminal == nil)
            Divider()
            Button("Fetch All") { run { await $0.fetch() } }
                .keyboardShortcut("f", modifiers: [.command, .shift])
                .disabled(store == nil || store?.isRunning(.fetch) == true)
            Button("Pull") { run { await $0.pull() } }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(store == nil || store?.isRunning(.pull) == true)
            Menu("Pull Using") {
                ForEach(GitRepository.PullMode.allCases) { mode in
                    Button(mode.title) { run { await $0.pull(mode) } }
                }
            }
            .disabled(store == nil || store?.isRunning(.pull) == true)
            Button("Push") { run { await $0.push() } }
                .keyboardShortcut("p", modifiers: [.command, .shift])
                .disabled(store == nil || store?.isRunning(.push) == true)
            Button("Force Push (with Lease)…") { store?.confirmForcePush = true }
                .disabled(store?.status.branch == nil || store?.isRunning(.push) == true)
            Button("Stop Fetch, Pull or Push") { store?.cancelRemoteOperations() }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(store?.canCancelRemoteOperation != true)
            Button("Show Remote Log") { store?.showRemoteLog() }
                .disabled(store?.hasRemoteLog != true)
            Menu("Remotes") {
                Button("Add Remote…") { store?.presentAddRemote() }
                Button("SSH Key…") { store?.presentSSHKey() }
                Button("HTTPS Account…") { store?.presentAccount() }
                    .disabled(store?.firstHTTPRemote == nil)
                if let remotes = store?.remotes, !remotes.isEmpty {
                    Divider()
                    ForEach(remotes) { remote in
                        Button("Edit “\(remote.name)”…") { store?.presentEditRemote(remote) }
                    }
                }
            }
            .disabled(store == nil)
            Menu("Submodules") {
                Button("Add Submodule…") { store?.presentAddSubmodule() }
                Divider()
                Button("Init & Update All") { run { await $0.updateAllSubmodules(remote: false) } }
                    .disabled(store?.submodules.isEmpty ?? true)
                Button("Update All to Remote") { run { await $0.updateAllSubmodules(remote: true) } }
                    .disabled(store?.submodules.isEmpty ?? true)
                Button("Sync All") { run { await $0.syncSubmodules() } }
                    .disabled(store?.submodules.isEmpty ?? true)
            }
            .disabled(store == nil)
            Divider()
            Button("New Branch…") { store?.showNewBranchPopover = true }
                .keyboardShortcut("n")
                .disabled(store == nil || store?.isRunning(.newBranch) == true)
            Button("Stash Changes…") { store?.presentStashSheet() }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled((store?.status.isClean ?? true) || store?.isRunning(.stash) == true)
            Button("Quick Stash") { run { await $0.stashChanges() } }
                .keyboardShortcut("s", modifiers: [.command, .shift, .control])
                .disabled((store?.status.isClean ?? true) || store?.isRunning(.stash) == true)
            Button("Pop Latest Stash") { run { await $0.popLatestStash() } }
                .keyboardShortcut("s", modifiers: [.command, .shift, .option])
                .disabled((store?.stashes.isEmpty ?? true) || store?.isRunning(.stash) == true)
            Divider()
            Button("Stage All") { run { await $0.stageAllChanges() } }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled((store?.status.unstaged.isEmpty ?? true) || store?.hasPendingIndexUpdate == true)
            Button("Unstage All") { run { await $0.unstageAllChanges() } }
                .keyboardShortcut("u", modifiers: [.command, .shift])
                .disabled((store?.status.staged.isEmpty ?? true) || store?.hasPendingIndexUpdate == true)
            Button("Undo Last Commit") { run { await $0.undoLastCommit() } }
                .keyboardShortcut("z", modifiers: [.command, .option])
                .disabled(store?.headSHA == nil)
            Button(store?.undoStack.latest?.menuTitle ?? "Undo Last Git Action") {
                run { await $0.undoLatestAction() }
            }
            .keyboardShortcut("z", modifiers: [.command, .shift, .option])
            .disabled(store?.undoStack.isEmpty ?? true)
            Divider()
            Button("Rebase Current Branch onto…") { store?.presentRebaseOnto() }
                .disabled(store?.status.branch == nil || store?.status.operation != nil)
            Button("Preview Merge…") { store?.presentMergePreview() }
                .disabled(store?.headSHA == nil)
            Menu("Apply Patch") {
                Button("From File…") { run { await $0.applyPatchFile() } }
                Button("From Clipboard") { run { await $0.applyPatchFromClipboard() } }
            }
            .disabled(store == nil || store?.status.operation != nil)
            Divider()
            Button("Refresh") { run { await $0.refresh() } }
                .keyboardShortcut("r")
                .disabled(store == nil || store?.isRunning(.refresh) == true)
        }
    }

    private func run(_ action: @escaping @MainActor (RepositoryStore) async -> Void) {
        guard let store else { return }
        Task { await action(store) }
    }

    private func launch(_ app: QuickLaunchApp) {
        guard let store else { return }
        let repoURL = store.repo.url
        Task {
            do {
                try await launcher.open(repoURL, with: app)
            } catch {
                store.toast = Toast(kind: .error, message: "Could not open \(app.name): \(error.localizedDescription)")
            }
        }
    }
}

/// "View" menu: sidebar, inspector, workspace/diff tabs, search, and navigation shortcuts.
struct ViewCommands: Commands {
    @FocusedValue(\.repositoryStore) private var focusedStore
    @FocusedValue(\.workspaceStore) private var focusedWorkspace
    @FocusedValue(\.diffWindowActions) private var focusedDiffActions
    @State private var quickCommit = QuickCommitController.shared
    private var isQuickCommitKey: Bool { quickCommit.isPanelKey }
    private var store: RepositoryStore? { isQuickCommitKey ? nil : focusedStore }
    private var workspace: WorkspaceStore? { isQuickCommitKey ? nil : focusedWorkspace }
    private var diffActions: DiffWindowCommandActions? { isQuickCommitKey ? nil : focusedDiffActions }
    @AppStorage(WorkspaceSettings.showTabBarKey) private var showTabBar = WorkspaceSettings.showTabBarDefault
    @AppStorage(CommitInspectorStyle.storageKey) private var inspectorStyleRaw = CommitInspectorStyle.rightPanel.rawValue

    private var filterTitle: String {
        guard let diffActions else { return "Filter Sidebar…" }
        if diffActions.isFilePreview { return "Filter Files…" }
        return diffActions.showCommitFiles ? "Filter Changed Files…" : "Filter File History…"
    }

    private static func key(_ item: SidebarItem) -> KeyEquivalent {
        KeyEquivalent(item.shortcutDigit!)
    }

    var body: some Commands {
        CommandGroup(replacing: .sidebar) {
            Button(showTabBar ? "Hide Tab Bar" : "Show Tab Bar") {
                showTabBar.toggle()
            }
            .disabled(workspace == nil)

            Button("Show Previous Tab") {
                workspace?.selectPreviousTab()
            }
            .keyboardShortcut("[", modifiers: [.command, .shift])
            .disabled((workspace?.tabs.count ?? 0) < 2)

            Button("Show Next Tab") {
                workspace?.selectNextTab()
            }
            .keyboardShortcut("]", modifiers: [.command, .shift])
            .disabled((workspace?.tabs.count ?? 0) < 2)

            Button("Next Tab") {
                workspace?.selectNextTab()
            }
            .keyboardShortcut(.tab, modifiers: [.control])
            .disabled((workspace?.tabs.count ?? 0) < 2)

            Menu("Select Tab") {
                ForEach(0..<9, id: \.self) { index in
                    Button("Tab \(index + 1)") {
                        workspace?.selectTab(at: index)
                    }
                    .keyboardShortcut(KeyEquivalent(Character("\(index + 1)")), modifiers: [.command, .option])
                    .disabled(!(workspace?.tabs.indices.contains(index) ?? false))
                }
            }
            .disabled((workspace?.tabs.count ?? 0) < 2)

            Divider()

            Button("Toggle Sidebar") { workspace?.toggleLeftSidebar() }
                .keyboardShortcut("b")
                .disabled(workspace == nil)
            Button("Toggle Inspector") {
                if let diffActions {
                    diffActions.toggleHistory()
                } else {
                    store?.toggleRightInspector()
                }
            }
            .keyboardShortcut("b", modifiers: [.command, .shift])
            .disabled(diffActions == nil && !(store?.isShowingHistory ?? false))

            Picker("Commit Details Style", selection: $inspectorStyleRaw) {
                ForEach(CommitInspectorStyle.allCases) { style in
                    Text(style.title).tag(style.rawValue)
                }
            }
            .disabled(store == nil)
        }

        CommandGroup(after: .sidebar) {
            Divider()
            Button(diffActions != nil ? "Side by Side" : "History") {
                if let diffActions { diffActions.setMode(.sideBySide) }
                else { store?.sidebarSelection = .history }
            }
            .disabled(diffActions?.isFilePreview == true)
            .keyboardShortcut(diffActions != nil ? "1" : Self.key(.history))
            .disabled(diffActions == nil && store == nil)

            Button(diffActions != nil ? "Blocks" : "Changes") {
                if let diffActions { diffActions.setMode(.blocks) }
                else { store?.sidebarSelection = .changes }
            }
            .disabled(diffActions?.isFilePreview == true)
            .keyboardShortcut(diffActions != nil ? "2" : Self.key(.changes))
            .disabled(diffActions == nil && store == nil)

            Button(diffActions != nil ? "Unified" : "Conflicts") {
                if let diffActions { diffActions.setMode(.unified) }
                else { store?.sidebarSelection = .conflicts }
            }
            .disabled(diffActions?.isFilePreview == true)
            .keyboardShortcut(diffActions != nil ? "3" : Self.key(.conflicts))
            .disabled(diffActions == nil && (store?.status.conflicted.isEmpty ?? true))

            Button("Reflog") {
                store?.sidebarSelection = .reflog
            }
            .keyboardShortcut(Self.key(.reflog))
            .disabled(diffActions != nil || store == nil)

            Divider()
            Button("Find…") {
                if let diffActions {
                    diffActions.focusFind()
                } else if store?.sidebarSelection == .changes || (store?.isShowingHistory == true && store?.commitPreview != nil) {
                    store?.focusDiffFind()
                } else {
                    store?.focusHistorySearch()
                }
            }
            .keyboardShortcut("f")
            .disabled(diffActions == nil && store == nil)

            Button(filterTitle) {
                if let diffActions { diffActions.focusFilter() }
                else { workspace?.focusSidebarFilter() }
            }
            .keyboardShortcut("f", modifiers: [.command, .option])
            .disabled(diffActions == nil && store == nil)

            Button("Focus Commit Message") { store?.focusCommitSummary() }
                .keyboardShortcut("k")
                .disabled(store == nil)

            Button("Toggle Amend") { store?.toggleAmendToken += 1 }
                .keyboardShortcut("a", modifiers: [.command, .option])
                .disabled(store?.sidebarSelection != .changes)

            Divider()
            Button("Jump to HEAD") { store?.jumpToHead() }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(store?.headSHA == nil)

            Button("Copy Commit SHA") { store?.copySelectedCommitSHA() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(!(store?.isShowingHistory ?? false) || !(store?.hasSelectedCommit ?? false))

            Button(diffActions?.isFilePreview == true ? "File and Commit Info" : "Comparison Info") { diffActions?.toggleInfo() }
                .keyboardShortcut("i")
                .disabled(diffActions == nil)

            Button("Toggle Blame Annotations") { diffActions?.toggleBlame() }
                .keyboardShortcut("b", modifiers: [.command, .option])
                .disabled(diffActions == nil)

            Divider()
            Button("Make Code Bigger") { AppearanceStore.shared.zoomCodeIn() }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(AppearanceStore.shared.snapshot.codeFontSize >= AppearanceSnapshot.codeFontSizeRange.upperBound)

            Button("Make Code Smaller") { AppearanceStore.shared.zoomCodeOut() }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(AppearanceStore.shared.snapshot.codeFontSize <= AppearanceSnapshot.codeFontSizeRange.lowerBound)

            Button("Reset Code Size") { AppearanceStore.shared.resetCodeSize() }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(abs(AppearanceStore.shared.snapshot.codeFontSize - AppearanceSnapshot.defaultCodeFontSize) < 0.01)

            Menu("Interface Size") {
                Button("Increase Interface Size") { AppearanceStore.shared.zoomInterfaceIn() }
                    .keyboardShortcut("+", modifiers: [.command, .option])
                    .disabled(AppearanceStore.shared.snapshot.uiScale >= AppearanceSnapshot.uiScaleRange.upperBound)

                Button("Decrease Interface Size") { AppearanceStore.shared.zoomInterfaceOut() }
                    .keyboardShortcut("-", modifiers: [.command, .option])
                    .disabled(AppearanceStore.shared.snapshot.uiScale <= AppearanceSnapshot.uiScaleRange.lowerBound)

                Button("Reset Interface Size") { AppearanceStore.shared.resetInterfaceScale() }
                    .keyboardShortcut("0", modifiers: [.command, .option])
                    .disabled(abs(AppearanceStore.shared.snapshot.uiScale - AppearanceSnapshot.defaultUIScale) < 0.001)
            }
        }
    }
}
