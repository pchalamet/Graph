import AppKit
import Observation
import SwiftUI

/// Dedicated window controller for Settings (⌘,), matching Snapzy's PreferencesWindowController.
/// Uses a standard unified-toolbar NSWindow instead of SwiftUI's legacy `.preference`-toolbar `Settings` scene,
/// so the sidebar glass, traffic lights, back/forward buttons, and pane title align on one clean titlebar.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    static let shared = SettingsWindowController()
    static let frameAutosaveName = "GraphSettingsWindow"

    private(set) var window: NSWindow?

    var isVisible: Bool { window?.isVisible ?? false }

    private override init() {
        super.init()
    }

    /// Shows the Settings window, optionally navigating directly to a specific pane.
    func show(pane: SettingsPane? = nil) {
        if let pane {
            SettingsNavigationState.shared.select(pane)
        }

        NSApp.activate(ignoringOtherApps: true)

        let window = self.window ?? makeWindow()
        self.window = window

        if !window.isVisible,
           UserDefaults.standard.string(forKey: "NSWindow Frame \(Self.frameAutosaveName)") == nil {
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
        configureNonCollapsibleSidebar()
    }

    func close() {
        window?.performClose(nil)
    }

    private func makeWindow() -> NSWindow {
        let created = NSWindow(
            contentRect: NSRect(origin: .zero, size: Sizing.settingsSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        created.identifier = NSUserInterfaceItemIdentifier("graph.settings")
        created.title = ""
        created.titleVisibility = .hidden
        created.setAccessibilityTitle("Settings")
        created.delegate = self
        created.isReleasedWhenClosed = false
        created.level = .normal
        created.toolbarStyle = .unified
        created.titlebarAppearsTransparent = true
        created.collectionBehavior = [.managed, .participatesInCycle, .fullScreenAuxiliary]
        created.contentMinSize = Sizing.settingsMinSize
        created.setFrameAutosaveName(Self.frameAutosaveName)

        let rootView = SettingsRootView()
            .escapeToClose { [weak created] in
                guard let created, created.attachedSheet == nil else { return }
                created.performClose(nil)
            }
        created.contentView = NSHostingView(rootView: rootView)
        return created
    }

    private func configureNonCollapsibleSidebar() {
        DispatchQueue.main.async { [weak self] in
            guard let window = self?.window else { return }
            Self.lockSidebarNonCollapsible(in: window)
        }
    }

    static func lockSidebarNonCollapsible(in window: NSWindow) {
        guard let splitView = firstDescendant(ofType: NSSplitView.self, in: window.contentView),
              let controller = splitView.delegate as? NSSplitViewController,
              let sidebarItem = controller.splitViewItems.first
        else { return }

        if sidebarItem.canCollapse {
            sidebarItem.canCollapse = false
        }
        if sidebarItem.isCollapsed {
            sidebarItem.isCollapsed = false
        }
    }

    private static func firstDescendant<T: NSView>(ofType type: T.Type, in root: NSView?) -> T? {
        guard let root else { return nil }
        if let match = root as? T { return match }
        for subview in root.subviews {
            if let match = firstDescendant(ofType: type, in: subview) {
                return match
            }
        }
        return nil
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) {
        guard let closingWindow = notification.object as? NSWindow, closingWindow === window else { return }
        SettingsNavigationState.shared.flushPersistence()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window === closingWindow, !closingWindow.isVisible else { return }
            closingWindow.contentView = nil
            closingWindow.delegate = nil
            self.window = nil
        }
    }
}

/// Hosts `SettingsView` with reactive environment bindings for `NSHostingView`.
private struct SettingsRootView: View {
    @State private var appearance = AppearanceStore.shared

    var body: some View {
        SettingsView()
            .environment(\.appearance, appearance.snapshot)
    }
}
