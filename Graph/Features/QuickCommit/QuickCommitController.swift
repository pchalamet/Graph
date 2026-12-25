import AppKit
import Observation
import SwiftUI

/// Coordinates the floating Quick Commit panel, global hotkey, and focus handoff back to the caller app.
@MainActor
@Observable
final class QuickCommitController: NSObject, NSWindowDelegate {
    static let shared = QuickCommitController()

    let model = QuickCommitModel()

    private(set) var isPresented = false
    private(set) var isPanelKey = false
    private(set) var hotKeyRegistrationFailed = false

    @ObservationIgnored private let hotKeyMonitor = GlobalHotKeyMonitor()
    @ObservationIgnored private let menuBar = MenuBarCompanionController()
    @ObservationIgnored private var panel: QuickCommitPanel?
    @ObservationIgnored private var previousApp: NSRunningApplication?
    @ObservationIgnored private var hasPositionedOnce = false
    @ObservationIgnored private var suppressInitialWorkspaceWindow = false
    @ObservationIgnored var openWorkspaceAction: (() -> Void)?
    @ObservationIgnored var openSettingsAction: (() -> Void)? {
        didSet { menuBar.openSettingsAction = openSettingsAction }
    }

    private override init() {
        super.init()
    }

    /// Starts listening for the configured global shortcut and installs the menu bar item if enabled.
    func start() {
        reloadHotKey()
        reloadMenuBar()
    }

    func reloadMenuBar() {
        menuBar.syncVisibility()
    }

    func reloadHotKey() {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            hotKeyMonitor.unregister()
            hotKeyRegistrationFailed = false
            return
        }
        guard QuickCommitSettings.isHotKeyEnabled() else {
            hotKeyMonitor.unregister()
            hotKeyRegistrationFailed = false
            return
        }
        let shortcut = QuickCommitSettings.shortcut()
        let ok = hotKeyMonitor.register(shortcut) { [weak self] in
            self?.toggle()
        }
        hotKeyRegistrationFailed = !ok
        menuBar.updateTooltip()
    }

    func toggle() {
        if isPresented, panel?.isVisible == true {
            dismiss(restoreFocus: true)
        } else {
            present(repoURL: nil)
        }
    }

    func present(repoURL: URL? = nil) {
        if !isPresented {
            let front = NSWorkspace.shared.frontmostApplication
            if front?.bundleIdentifier != Bundle.main.bundleIdentifier {
                previousApp = front
            } else {
                previousApp = nil
            }
        }

        let panel = ensurePanel()
        positionIfNeeded(panel)

        isPresented = true
        // Order and focus only the floating panel so the main Workspace window stays undisturbed.
        panel.orderFrontRegardless()
        panel.makeKey()

        model.load(explicitRepoURL: repoURL, candidateURLs: candidateRepositoryURLs())
    }

    func dismiss(restoreFocus: Bool = true) {
        model.cancelPendingWork()
        panel?.orderOut(nil)
        isPresented = false

        let targetApp = previousApp
        previousApp = nil
        if restoreFocus, let targetApp, !targetApp.isTerminated {
            targetApp.activate()
        }
    }

    func openInFullGraph(url: URL, draftMessage: String?) {
        dismiss(restoreFocus: false)
        WorkspaceStore.shared.openChangesFromQuickCommit(url: url, draftMessage: draftMessage)
        activateWorkspaceWindow()
    }

    func activateWorkspaceWindow() {
        suppressInitialWorkspaceWindow = false
        NSApp.activate(ignoringOtherApps: true)
        if let workspaceWindow = WorkspaceStore.shared.window {
            workspaceWindow.makeKeyAndOrderFront(nil)
        } else if let openWorkspaceAction {
            openWorkspaceAction()
        } else if let existing = NSApp.windows.first(where: { !($0 is QuickCommitPanel) && $0.canBecomeMain }) {
            existing.makeKeyAndOrderFront(nil)
        }
    }

    /// Marks that Graph was cold-launched purely for a `graph://quick-commit` URL so the main
    /// Workspace window stays out of sight instead of flashing over the caller's editor/terminal.
    func markColdLaunchForQuickCommit() {
        suppressInitialWorkspaceWindow = true
        if let workspaceWindow = WorkspaceStore.shared.window {
            workspaceWindow.orderOut(nil)
            suppressInitialWorkspaceWindow = false
        }
    }

    /// Consumes the cold-launch suppression flag once `WorkspaceWindow` attaches to its `NSWindow`.
    func consumeSuppressInitialWorkspaceWindow() -> Bool {
        guard suppressInitialWorkspaceWindow else { return false }
        suppressInitialWorkspaceWindow = false
        return true
    }

    /// Collects candidate repositories prioritized by open workspace tabs (active first), then recent repositories.
    func candidateRepositoryURLs() -> [URL] {
        var urls: [URL] = []
        let workspace = WorkspaceStore.shared
        if let activeURL = workspace.activeTab?.url {
            urls.append(activeURL)
        }
        for tab in workspace.tabs {
            if let url = tab.url { urls.append(url) }
        }
        urls.append(contentsOf: AppState.shared.recentRepositories)
        return urls
    }

    // MARK: - NSWindowDelegate

    func windowDidBecomeKey(_ notification: Notification) {
        isPanelKey = true
    }

    func windowDidResignKey(_ notification: Notification) {
        isPanelKey = false
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        dismiss(restoreFocus: true)
        return false
    }

    func windowDidResize(_ notification: Notification) {
        panel?.invalidateShadow()
    }

    // MARK: - Panel lifecycle

    private func ensurePanel() -> QuickCommitPanel {
        if let panel { return panel }
        let defaultRect = NSRect(x: 0, y: 0, width: 900, height: 560)
        let panel = QuickCommitPanel(contentRect: defaultRect)
        panel.delegate = self
        panel.onEscape = { [weak self] in
            self?.dismiss(restoreFocus: true)
        }
        let rootView = QuickCommitAppearanceHost(controller: self, model: model)
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.safeAreaRegions = []
        panel.contentView = QuickCommitGlassContainer(hostedView: hostingView)
        panel.invalidateShadow()
        self.panel = panel
        return panel
    }

    private func positionIfNeeded(_ panel: QuickCommitPanel) {
        let screen = screenUnderPointer() ?? NSScreen.main ?? NSScreen.screens.first
        guard let visible = screen?.visibleFrame else { return }

        if !hasPositionedOnce {
            hasPositionedOnce = true
            // Use saved frame if it's still visible on a connected display; otherwise center on active screen.
            let frame = panel.frame
            let isOnSomeScreen = NSScreen.screens.contains { $0.visibleFrame.intersects(frame) }
            if !isOnSomeScreen || frame.width < panel.minSize.width || frame.height < panel.minSize.height {
                center(panel, in: visible)
            }
            return
        }

        // If the saved frame is on another monitor than the pointer, keep it centered on the pointer's screen.
        if !visible.intersects(panel.frame) {
            center(panel, in: visible)
        }
    }

    private func center(_ panel: NSPanel, in visibleFrame: NSRect) {
        let size = panel.frame.size
        let x = visibleFrame.midX - size.width / 2
        let y = visibleFrame.midY - size.height / 2 + 24
        panel.setFrameOrigin(NSPoint(x: round(x), y: round(y)))
    }

    private func screenUnderPointer() -> NSScreen? {
        let loc = NSEvent.mouseLocation
        return NSScreen.screens.first { NSMouseInRect(loc, $0.frame, false) }
    }
}

private struct QuickCommitAppearanceHost: View {
    let controller: QuickCommitController
    let model: QuickCommitModel
    @State private var appearance = AppearanceStore.shared

    var body: some View {
        QuickCommitView(controller: controller, model: model)
            .environment(\.appearance, appearance.snapshot)
    }
}
