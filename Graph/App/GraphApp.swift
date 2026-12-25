import AppKit
import SwiftUI

@main
struct GraphApp: App {
    @NSApplicationDelegateAdaptor(GraphAppDelegate.self) private var appDelegate
    @State private var appState = AppState.shared
    @State private var workspace = WorkspaceStore.shared
    @State private var appearance = AppearanceStore.shared

    init() {
        QuickLaunchStore.registerBundleResolver { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) }
    }

    var body: some Scene {
        // The first scene is the one opened at launch (and on a Dock click with no windows open): the tabbed
        // workspace, which restores the previous session or starts on a New Tab picker.
        Window("Graph", id: "workspace") {
            WorkspaceWindow()
                .environment(appState)
                .environment(workspace)
                .environment(\.appearance, appearance.snapshot)
                .overlay(alignment: .bottom) {
                    ZoomHUDOverlay(message: appearance.zoomHUDMessage)
                }
                .animation(.easeOut(duration: 0.16), value: appearance.zoomHUDMessage)
                #if DEBUG
                .opensSettingsOnLaunch()
                #endif
        }
        .defaultSize(width: 1440, height: 900)
        .windowToolbarStyle(.unified(showsTitle: false))
        // `graph://open…` links, and folders dropped on the Dock icon or opened with Finder's Open With. The
        // delegate's `application(_:open:)` does the work; matching here only keeps SwiftUI from creating windows.
        .handlesExternalEvents(matching: ["graph://open", "file://"])
        .commands {
            GraphCommands(sharedWorkspace: workspace)
            RepositoryCommands()
            ViewCommands()
            #if DEBUG
            DesignSystemCommands()
            #endif
        }

        WindowGroup("Diff", id: "diff", for: DiffWindowRequest.self) { $request in
            if let request {
                Group {
                    if request.showsFile, case .commit(let sha, _) = request.source {
                        SnapshotView(repo: GitRepository(url: URL(fileURLWithPath: request.repoPath)),
                                       sha: sha, path: request.source.path) { path in
                            $request.wrappedValue = .file(repoPath: request.repoPath, sha: sha, path: path)
                        }
                        .modifier(CloseWindowOnEscape())
                    } else {
                        DiffWindow(request: request) { $request.wrappedValue = $0 }
                    }
                }
                .background(PreviewWindowFocus())
                .environment(\.appearance, appearance.snapshot)
                .overlay(alignment: .bottom) {
                    ZoomHUDOverlay(message: appearance.zoomHUDMessage)
                }
                .animation(.easeOut(duration: 0.16), value: appearance.zoomHUDMessage)
            }
        }
        .defaultSize(width: 1400, height: 860)
        .windowToolbarStyle(.unified(showsTitle: true))
        // Opened only with `openWindow(value:)`: an external event must never create an empty one.
        .handlesExternalEvents(matching: [])

        WindowGroup("Compare", id: "compare", for: CompareRequest.self) { $request in
            if let request {
                CompareWindow(request: request)
                    .environment(\.appearance, appearance.snapshot)
                    .overlay(alignment: .bottom) {
                        ZoomHUDOverlay(message: appearance.zoomHUDMessage)
                    }
                    .animation(.easeOut(duration: 0.16), value: appearance.zoomHUDMessage)
            }
        }
        .defaultSize(width: 1440, height: 880)
        .windowToolbarStyle(.unified(showsTitle: true))
        // Opened only with `openWindow(value:)`: an external event must never create an empty one.
        .handlesExternalEvents(matching: [])

        #if DEBUG
        Window("Design System", id: DesignSystemWindow.id) {
            DesignSystemView()
                .environment(\.appearance, appearance.snapshot)
        }
            .defaultSize(width: 900, height: 700)
        #endif
    }
}

extension View {
    /// Registers a window-scoped Escape / cancel shortcut even when no SwiftUI control has focus.
    /// Popovers marked with `dismissesOnEscape` are dismissed first, one per key press.
    func escapeToClose(_ close: @escaping () -> Void) -> some View {
        modifier(EscapeToCloseModifier(close: close))
    }

    /// Lets the enclosing `escapeToClose` dismiss this popover before it closes the window.
    /// The parent window can stay key while a popover is open, so the popover may never see Escape.
    func dismissesOnEscape(_ isPresented: Binding<Bool>) -> some View {
        modifier(DismissesOnEscapeModifier(isPresented: isPresented))
    }
}

/// Popovers currently open inside an `escapeToClose` window, oldest first.
@MainActor
final class EscapeOverlays {
    private var entries: [(id: UUID, dismiss: () -> Void)] = []

    func add(_ id: UUID, dismiss: @escaping () -> Void) {
        remove(id)
        entries.append((id, dismiss))
    }

    func remove(_ id: UUID) {
        entries.removeAll { $0.id == id }
    }

    /// Returns false when nothing was open.
    func dismissTopmost() -> Bool {
        guard let entry = entries.popLast() else { return false }
        entry.dismiss()
        return true
    }
}

extension EnvironmentValues {
    @Entry var escapeOverlays: EscapeOverlays?
}

private struct EscapeToCloseModifier: ViewModifier {
    let close: () -> Void
    @State private var overlays = EscapeOverlays()

    func body(content: Content) -> some View {
        content
            .environment(\.escapeOverlays, overlays)
            .background {
                Button("Close") {
                    if !overlays.dismissTopmost() { close() }
                }
                .keyboardShortcut(.cancelAction)
                .frame(width: 0, height: 0)
                .opacity(0)
                .accessibilityHidden(true)
            }
    }
}

private struct DismissesOnEscapeModifier: ViewModifier {
    @Binding var isPresented: Bool
    @Environment(\.escapeOverlays) private var overlays
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .onChange(of: isPresented, initial: true) { _, presented in
                if presented {
                    overlays?.add(id) { isPresented = false }
                } else {
                    overlays?.remove(id)
                }
            }
            .onDisappear { overlays?.remove(id) }
    }
}

/// Keep a newly presented preview in the workspace's Space. Only correct focus
/// during initial attachment, never when navigating files or switching apps.
private struct PreviewWindowFocus: NSViewRepresentable {
    func makeNSView(context: Context) -> Attachment { Attachment() }
    func updateNSView(_ view: Attachment, context: Context) {}

    final class Attachment: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, let workspace = WorkspaceStore.shared.window, window !== workspace else { return }
            if workspace.styleMask.contains(.fullScreen), !window.styleMask.contains(.fullScreen) {
                var behavior = window.collectionBehavior
                behavior.subtract([.fullScreenPrimary, .fullScreenNone])
                behavior.insert(.fullScreenAuxiliary)
                window.collectionBehavior = behavior
            }
            DispatchQueue.main.async { [weak self, weak window, weak workspace] in
                guard let window, let workspace, self?.window === window, window.isVisible,
                      NSApp.isActive, NSApp.keyWindow === workspace, window.canBecomeKey else { return }
                window.makeKeyAndOrderFront(nil)
            }
        }
    }
}

private struct CloseWindowOnEscape: ViewModifier {
    @Environment(\.dismiss) private var dismiss

    func body(content: Content) -> some View {
        content.escapeToClose { dismiss() }
    }
}

final class GraphAppDelegate: NSObject, NSApplicationDelegate {
    private let launchedAt = Date()

    func applicationDidFinishLaunching(_ notification: Notification) {
        AppTheme.current().apply()
        AppUpdater.shared.start()
        QuickCommitController.shared.start()
        NotificationService.shared.start()
        AutoFetchScheduler.shared.start(workspace: WorkspaceStore.shared)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        !QuickCommitSettings.showsMenuBar() && !QuickCommitSettings.isHotKeyEnabled()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Clicking the Dock icon should always surface the main Workspace window, even if the floating
        // Quick Commit panel is visible or the workspace window was hidden during a cold-launch deep link.
        if let workspaceWindow = WorkspaceStore.shared.window {
            if !workspaceWindow.isVisible {
                QuickCommitController.shared.activateWorkspaceWindow()
                return false
            }
            return true
        }
        QuickCommitController.shared.activateWorkspaceWindow()
        return !flag
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let isColdLaunch = Date().timeIntervalSince(launchedAt) < 1.5
        for url in urls {
            // A folder (or a file inside a repository) from the Dock icon, Finder's Open With or `open -a`.
            if url.isFileURL {
                openFolder(url)
                continue
            }
            guard let deepLink = GraphDeepLink.parse(url) else { continue }
            switch deepLink {
            case .quickCommit(let path):
                if isColdLaunch {
                    QuickCommitController.shared.markColdLaunchForQuickCommit()
                }
                QuickCommitController.shared.present(repoURL: path)
            case .openRepo(let path):
                openFolder(path)
            }
        }
    }
}

extension GraphAppDelegate {
    /// Brings the workspace forward and opens `url` there, resolved to its repository root.
    @MainActor
    func openFolder(_ url: URL) {
        QuickCommitController.shared.activateWorkspaceWindow()
        Task { @MainActor in await WorkspaceStore.shared.openFolder(url) }
    }

    /// The Dock icon's menu: recent repositories (named as the tab strip names them), then New Tab and Open.
    /// Built fresh from `AppState`'s Recents on every right-click, the only recents list Graph keeps.
    @MainActor
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        for entry in DockMenuModel.entries(from: AppState.shared.recentRepositories) {
            let item = NSMenuItem(title: entry.title, action: #selector(openRecentFromDock(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = entry.url
            item.toolTip = (entry.url.path as NSString).abbreviatingWithTildeInPath
            let icon = NSWorkspace.shared.icon(forFile: entry.url.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
        }
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        let newTab = NSMenuItem(title: "New Tab", action: #selector(newTabFromDock(_:)), keyEquivalent: "")
        newTab.target = self
        menu.addItem(newTab)
        let open = NSMenuItem(title: "Open Repository…", action: #selector(openRepositoryFromDock(_:)), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        return menu
    }

    @MainActor @objc private func openRecentFromDock(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        openFolder(url)
    }

    @MainActor @objc private func newTabFromDock(_ sender: NSMenuItem) {
        QuickCommitController.shared.activateWorkspaceWindow()
        WorkspaceStore.shared.openNewTab()
    }

    @MainActor @objc private func openRepositoryFromDock(_ sender: NSMenuItem) {
        QuickCommitController.shared.activateWorkspaceWindow()
        WorkspaceStore.shared.presentOpenRepository()
    }
}

/// What the Dock menu lists: existing recent repositories, at most `limit`, with tab-strip titles.
enum DockMenuModel {
    struct Entry: Equatable {
        let title: String
        let url: URL
    }

    static let limit = 10

    static func entries(from recents: [URL], fileExists: (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }) -> [Entry] {
        let urls = Array(recents.filter { fileExists($0.path) }.prefix(limit))
        return zip(WorkspaceStore.disambiguatedTitles(for: urls), urls).map { Entry(title: $0, url: $1) }
    }
}

struct GraphCommands: Commands {
    let sharedWorkspace: WorkspaceStore
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @FocusedValue(\.workspaceStore) private var workspace

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About Graph") {
                SettingsWindowController.shared.show(pane: .about)
            }
        }
        CommandGroup(after: .appInfo) {
            CheckForUpdatesButton()
        }
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") {
                SettingsWindowController.shared.show()
            }
            .keyboardShortcut(",")
        }
        CommandGroup(replacing: .newItem) {
            Button("New Tab…") {
                WorkspaceStore.shared.presentOpenRepository()
                openWindow(id: "workspace")
            }
            .keyboardShortcut("t")

            Button("Reopen Closed Tab") {
                let target = workspace ?? sharedWorkspace
                if target.reopenClosedTab() {
                    openWindow(id: "workspace")
                }
            }
            .keyboardShortcut("t", modifiers: [.command, .shift])
            .disabled(!(workspace ?? sharedWorkspace).canReopenClosedTab)

            Button("Open Repository…") {
                if let url = AppState.shared.chooseFolder() {
                    WorkspaceStore.shared.openRepositoryReplacingNewTab(url)
                    openWindow(id: "workspace")
                }
            }
            .keyboardShortcut("o")

            Button("Clone Repository…") {
                WorkspaceStore.shared.activeSheet = .clone
                openWindow(id: "workspace")
            }
            .keyboardShortcut("c", modifiers: [.command, .option])

            Button("New Repository…") {
                WorkspaceStore.shared.activeSheet = .create
                openWindow(id: "workspace")
            }
            .keyboardShortcut("n", modifiers: [.command, .option])

            Divider()

            Button("Quick Commit…") {
                QuickCommitController.shared.openWorkspaceAction = { openWindow(id: "workspace") }
                QuickCommitController.shared.present(repoURL: (workspace ?? sharedWorkspace).activeTab?.url)
            }
        }
        CommandGroup(after: .newItem) {
            Divider()

            // SwiftUI hands ⌘W back to the system Close item whenever it rebuilds this menu, so inside the workspace
            // window the shortcut is claimed by `WorkspaceWindowAccessor`'s key monitor. Don't edit `NSMenu` items
            // to fight it: doing that from a menu notification deadlocks AppKit.
            Button(showsCloseTab ? "Close Tab" : "Close Window") {
                Self.handleCloseCommand(
                    workspace: workspace ?? sharedWorkspace,
                    focusedWorkspace: workspace,
                    keyWindow: NSApp.keyWindow,
                    dismissWorkspaceWindow: { dismissWindow(id: "workspace") },
                    closeOtherWindow: { $0.performClose(nil) }
                )
            }
            .keyboardShortcut("w")
            .disabled(showsCloseTab && (workspace ?? sharedWorkspace).activeTab?.isPinned == true)

            Button("Close Window") {
                dismissWindow(id: "workspace")
            }
            .keyboardShortcut("w", modifiers: [.command, .shift])
            .disabled(!showsCloseTab)
        }
        // No printing; frees ⇧⌘P (Page Setup) for Push.
        CommandGroup(replacing: .printItem) {}
    }

    private var showsCloseTab: Bool {
        let target = workspace ?? sharedWorkspace
        let isWorkspaceFocused = workspace != nil || target.isWindowKey
        return isWorkspaceFocused && target.activeTab != nil && target.activeSheet == nil
    }

    /// Routes a ⌘W key press aimed at the workspace window (or its sheet): the active unpinned tab, or the window once no tab is left.
    /// A pinned tab still consumes the event so the system Close item cannot close the window instead.
    /// Returns `false` for any other event so it continues to the menu, which closes other windows as usual.
    @MainActor
    static func handleCloseShortcut(_ event: NSEvent, workspace: WorkspaceStore) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
              event.charactersIgnoringModifiers?.lowercased() == "w",
              let window = workspace.window,
              let target = event.window,
              target === window || (target.sheetParent === window && workspace.activeSheet != nil)
        else { return false }

        handleCloseCommand(
            workspace: workspace,
            focusedWorkspace: workspace,
            keyWindow: target,
            dismissWorkspaceWindow: { window.performClose(nil) },
            closeOtherWindow: { $0.performClose(nil) }
        )
        return true
    }

    enum CloseCommandOutcome: Equatable {
        case dismissedSheet
        case closedTab
        case closedWorkspaceWindow
        case closedOtherWindow
        case none
    }

    @MainActor
    @discardableResult
    static func handleCloseCommand(
        workspace: WorkspaceStore,
        focusedWorkspace: WorkspaceStore?,
        keyWindow: NSWindow?,
        dismissWorkspaceWindow: () -> Void,
        closeOtherWindow: (NSWindow) -> Void
    ) -> CloseCommandOutcome {
        if let keyWindow,
           keyWindow.sheetParent != nil,
           keyWindow.sheetParent === workspace.window,
           workspace.activeSheet != nil {
            workspace.activeSheet = nil
            return .dismissedSheet
        }

        let isWorkspaceKey: Bool
        if let window = workspace.window {
            isWorkspaceKey = (keyWindow === window)
        } else {
            isWorkspaceKey = (keyWindow?.sheetParent == nil && focusedWorkspace != nil)
        }

        if isWorkspaceKey {
            if let activeTab = workspace.activeTab {
                guard !activeTab.isPinned else { return .none }
                workspace.closeTab(activeTab.id)
                return .closedTab
            }
            dismissWorkspaceWindow()
            return .closedWorkspaceWindow
        }

        if let keyWindow {
            closeOtherWindow(keyWindow)
            return .closedOtherWindow
        }

        return .none
    }
}

/// "Check for Updates…" in the app menu. A view of its own so that the menu item follows the updater's state.
private struct CheckForUpdatesButton: View {
    var body: some View {
        Button("Check for Updates…") { AppUpdater.shared.checkForUpdates() }
            .disabled(!AppUpdater.shared.canCheckForUpdates)
    }
}
