import AppKit
import Observation
import SwiftUI

/// The panes of the Settings window.
enum SettingsPane: String, CaseIterable, Identifiable {
    case general, appearance, history, diff, git, quickCommit, ai, accounts, about

    static let storageKey = "graph.settings.pane"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: "General"
        case .appearance: "Appearance"
        case .history: "Commit Graph"
        case .diff: "Diff"
        case .git: "Git"
        case .quickCommit: "Quick Commit"
        case .ai: "AI"
        case .accounts: "Accounts"
        case .about: "About"
        }
    }

    /// SF Symbols rendered with pastel top-to-bottom gradients on the sidebar's dark squircle tiles.
    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .appearance: "paintbrush.fill"
        case .history: "point.3.connected.trianglepath.dotted"
        case .diff: "plusminus"
        case .git: "arrow.triangle.branch"
        case .quickCommit: "bolt.fill"
        case .ai: "sparkles"
        case .accounts: "person.fill"
        case .about: "info.circle.fill"
        }
    }

    var iconTint: SettingsIconTint {
        switch self {
        case .general: .graphite
        case .appearance: SettingsIconTint(hue: 336, saturation: 0.68)
        case .history: SettingsIconTint(hue: 212, saturation: 0.68)
        case .diff: SettingsIconTint(hue: 164, saturation: 0.64)
        case .git: SettingsIconTint(hue: 28, saturation: 0.78)
        case .quickCommit: SettingsIconTint(hue: 50, saturation: 0.78)
        case .ai: SettingsIconTint(hue: 282, saturation: 0.66)
        case .accounts: SettingsIconTint(hue: 238, saturation: 0.66)
        case .about: SettingsIconTint(hue: 214, saturation: 0.64)
        }
    }

    /// Unlabelled sidebar groups separated by whitespace (System Settings / Snapzy style).
    static let groups: [[SettingsPane]] = [
        [.general, .appearance],
        [.history, .diff, .git],
        [.quickCommit, .ai, .accounts],
        [.about],
    ]

    /// Every pane in sidebar reading order.
    static let sidebarOrder: [SettingsPane] = groups.flatMap { $0 }

    /// Extra keywords matched by the sidebar search field.
    var searchKeywords: [String] {
        switch self {
        case .general:
            ["startup", "login", "menu bar", "tabs", "reopen", "open in", "terminal", "cli", "command line", "privacy", "avatar"]
        case .appearance:
            ["theme", "dark", "light", "system", "font", "typography", "code", "ligatures", "tab width", "line height", "scale", "zoom", "size"]
        case .history:
            ["commit", "inspector", "bottom panel", "right panel", "remote branches", "limit", "graph"]
        case .diff:
            ["side by side", "unified", "wrap", "whitespace", "syntax", "highlight", "language"]
        case .git:
            ["pull", "merge", "rebase", "fast-forward", "fetch", "prune", "auto-fetch", "notifications"]
        case .quickCommit:
            ["shortcut", "hotkey", "global", "floating", "panel", "split", "summary", "auto-generate", "close after commit"]
        case .ai:
            ["commit message", "assistant", "provider", "model", "opencode", "claude", "codex", "gemini", "prompt", "instructions"]
        case .accounts:
            ["github", "gh", "ssh", "key", "token", "https", "credentials"]
        case .about:
            ["version", "updates", "channel", "stable", "beta", "open source", "licenses", "third party", "credits", "sparkle", "tree-sitter", "website", "changelog", "github", "bug", "terms", "privacy"]
        }
    }

    func matches(_ query: String) -> Bool {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }
        if title.localizedCaseInsensitiveContains(trimmed) { return true }
        return searchKeywords.contains { $0.localizedCaseInsensitiveContains(trimmed) }
    }

    static func lastSelected(_ defaults: UserDefaults = .standard) -> SettingsPane {
        guard let raw = defaults.string(forKey: storageKey) else { return .general }
        if raw == "licenses" || raw == "license" { return .about }
        return SettingsPane(rawValue: raw) ?? .general
    }
}

/// Shared navigation state for the Settings sidebar (selection + back/forward history).
@MainActor
@Observable
final class SettingsNavigationState {
    static let shared = SettingsNavigationState()

    var selectedPane: SettingsPane {
        didSet {
            guard selectedPane != oldValue else { return }
            persistSelectedPane()
        }
    }

    @ObservationIgnored private(set) var backStack: [SettingsPane] = []
    @ObservationIgnored private(set) var forwardStack: [SettingsPane] = []
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private static let persistenceQueue = DispatchQueue(
        label: "com.trongduong.graph.settings.persistence",
        qos: .utility
    )

    init(defaults: UserDefaults = .standard, initialPane: SettingsPane? = nil) {
        self.defaults = defaults
        self.selectedPane = initialPane ?? SettingsPane.lastSelected(defaults)
    }

    private func syncHistoryFlags() {
        let back = !backStack.isEmpty
        if canGoBack != back { canGoBack = back }
        let forward = !forwardStack.isEmpty
        if canGoForward != forward { canGoForward = forward }
    }

    private func persistSelectedPane() {
        let rawValue = selectedPane.rawValue
        // Writing directly to `UserDefaults.standard` posts `UserDefaults.didChangeNotification` across the
        // whole process (invalidating every `@AppStorage` in open Workspace windows), and even
        // `CFPreferencesSetAppValue` performs a synchronous XPC round-trip to `cfprefsd` on the calling thread.
        // Dispatching `CFPreferencesSetAppValue` onto a serial background queue avoids both the notification
        // storm and main-thread XPC blocking while persisting to the exact same preferences domain.
        if defaults === UserDefaults.standard {
            Self.persistenceQueue.async {
                CFPreferencesSetAppValue(
                    SettingsPane.storageKey as CFString,
                    rawValue as CFString,
                    kCFPreferencesCurrentApplication
                )
            }
        } else {
            defaults.set(rawValue, forKey: SettingsPane.storageKey)
        }
    }

    /// Waits for any queued background preference write to complete (e.g. when closing the Settings window).
    func flushPersistence() {
        guard defaults === UserDefaults.standard else { return }
        Self.persistenceQueue.sync {}
    }

    func select(_ pane: SettingsPane) {
        guard pane != selectedPane else { return }
        backStack.append(selectedPane)
        if !forwardStack.isEmpty { forwardStack.removeAll() }
        syncHistoryFlags()
        selectedPane = pane
    }

    func goBack() {
        guard let previous = backStack.popLast() else { return }
        forwardStack.append(selectedPane)
        syncHistoryFlags()
        selectedPane = previous
    }

    func goForward() {
        guard let next = forwardStack.popLast() else { return }
        backStack.append(selectedPane)
        syncHistoryFlags()
        selectedPane = next
    }
}

/// Preferences window (⌘,): NavigationSplitView with a Snapzy-style sidebar and grouped-form detail.
struct SettingsView: View {
    @State private var navigation = SettingsNavigationState.shared

    var body: some View {
        NavigationSplitView(columnVisibility: columnVisibilityBinding) {
            SettingsSidebarView(navigation: navigation)
                .toolbar(removing: .sidebarToggle)
                .navigationSplitViewColumnWidth(
                    min: Sizing.settingsSidebarWidth,
                    ideal: Sizing.settingsSidebarWidth,
                    max: Sizing.settingsSidebarWidth
                )
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Settings categories")
        } detail: {
            SettingsDetailColumn(navigation: navigation)
                .navigationTitle("")
                .navigationSplitViewColumnWidth(min: 480, ideal: 580)
                .toolbar {
                    ToolbarItemGroup(placement: .navigation) {
                        SettingsHistoryButton(direction: .back, navigation: navigation)
                        SettingsHistoryButton(direction: .forward, navigation: navigation)
                    }
                    settingsTitleToolbarItem
                }
        }
        .navigationSplitViewStyle(.balanced)
        .frame(
            minWidth: Sizing.settingsMinSize.width,
            idealWidth: Sizing.settingsSize.width,
            minHeight: Sizing.settingsMinSize.height,
            idealHeight: Sizing.settingsSize.height
        )
        .background(NonCollapsibleSplitViewModifier())
    }

    /// Lock column visibility to `.all` so the sidebar cannot be collapsed.
    private var columnVisibilityBinding: Binding<NavigationSplitViewVisibility> {
        Binding(get: { .all }, set: { _ in })
    }

    @ToolbarContentBuilder
    private var settingsTitleToolbarItem: some ToolbarContent {
        if #available(macOS 26.0, *) {
            ToolbarItem(placement: .navigation) {
                SettingsPaneTitleView(navigation: navigation)
            }
            .sharedBackgroundVisibility(.hidden)
        } else {
            ToolbarItem(placement: .navigation) {
                SettingsPaneTitleView(navigation: navigation)
            }
        }
    }
}

/// Renders the active pane title in the unified toolbar with a fixed width using a lightweight `NSTextField`
/// so switching panes never mutates `NSWindow.title` (which triggers `NSThemeFrame._tileTitlebarAndRedisplay:`
/// and re-lays out every hosted view) and never runs SwiftUI text layout or re-tiles `NSToolbarView`.
private struct SettingsPaneTitleView: View {
    let navigation: SettingsNavigationState
    @Environment(\.appearance) private var appearance

    var body: some View {
        SettingsPaneTitleLabel(
            title: navigation.selectedPane.title,
            fontSize: appearance.scaledSize(for: .heading)
        )
        .frame(minWidth: 160, maxWidth: 260, minHeight: 22, alignment: .leading)
        .padding(.leading, Spacing.xs)
        .accessibilityLabel(navigation.selectedPane.title)
        .accessibilityAddTraits(.isHeader)
    }
}

private struct SettingsPaneTitleLabel: NSViewRepresentable {
    let title: String
    let fontSize: CGFloat

    func makeNSView(context: Context) -> NSTextField {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: fontSize, weight: .semibold)
        label.textColor = .labelColor
        label.lineBreakMode = .byTruncatingTail
        label.maximumNumberOfLines = 1
        label.isEditable = false
        label.isSelectable = false
        label.drawsBackground = false
        label.isBezeled = false
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func updateNSView(_ nsView: NSTextField, context: Context) {
        if nsView.stringValue != title {
            nsView.stringValue = title
        }
        if nsView.font?.pointSize != fontSize {
            nsView.font = .systemFont(ofSize: fontSize, weight: .semibold)
        }
    }
}

/// Self-contained toolbar navigation button so enabling/disabling Back or Forward doesn't re-evaluate `SettingsView`.
private struct SettingsHistoryButton: View {
    enum Direction { case back, forward }

    let direction: Direction
    let navigation: SettingsNavigationState

    var body: some View {
        Button {
            switch direction {
            case .back: navigation.goBack()
            case .forward: navigation.goForward()
            }
        } label: {
            Image(systemName: direction == .back ? "chevron.left" : "chevron.right")
        }
        .disabled(direction == .back ? !navigation.canGoBack : !navigation.canGoForward)
        .help(direction == .back ? "Back" : "Forward")
        .accessibilityLabel(direction == .back ? "Back" : "Forward")
        .keyboardShortcut(direction == .back ? "[" : "]", modifiers: .command)
    }
}

/// Detail column host reading `navigation.selectedPane` locally so switching panes never invalidates `NavigationSplitView`.
private struct SettingsDetailColumn: View {
    let navigation: SettingsNavigationState

    var body: some View {
        SettingsPaneDeck(selectedPane: navigation.selectedPane)
            .ignoresSafeArea(.container, edges: .top)
    }
}

/// AppKit-backed deck that keeps visited Settings panes mounted in cached `NSHostingView`s and switches by
/// moving inactive slots out of the clipped viewport. Unlike toggling `NSView.isHidden`, moving a slot's frame
/// origin is a pure geometry transform: it never triggers `_recursiveGainedHiddenAncestorBySwitchingWindow`,
/// never tears down Liquid Glass / tracking areas, and never forces a SwiftUI `NSHostingView.layout()` pass.
private struct SettingsPaneDeck: NSViewRepresentable {
    let selectedPane: SettingsPane

    func makeNSView(context: Context) -> DeckContainerView {
        let container = DeckContainerView()
        container.show(selectedPane)
        return container
    }

    func updateNSView(_ nsView: DeckContainerView, context: Context) {
        nsView.show(selectedPane)
    }

    final class PaneSlotView: NSView {
        let hostingView: NSHostingView<SettingsPaneHostRoot>
        var isActive: Bool = false

        override var isFlipped: Bool { true }

        init(pane: SettingsPane) {
            self.hostingView = NSHostingView(rootView: SettingsPaneHostRoot(pane: pane))
            super.init(frame: .zero)
            hostingView.sizingOptions = []
            hostingView.autoresizingMask = [.width, .height]
            addSubview(hostingView)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func hitTest(_ point: NSPoint) -> NSView? {
            isActive ? super.hitTest(point) : nil
        }

        override func accessibilityChildren() -> [Any]? {
            isActive ? super.accessibilityChildren() : []
        }

        override func layout() {
            super.layout()
            if hostingView.frame != bounds {
                hostingView.frame = bounds
            }
        }
    }

    final class DeckContainerView: NSView {
        private static let offscreenX: CGFloat = 100_000
        /// Panes that mount pure UI without spawning external CLI probes (`gh`, `ssh-add`, login shell),
        /// safe to pre-warm quietly in idle slices after the Settings window opens.
        private static let prewarmOrder: [SettingsPane] = [
            .general, .appearance, .history, .diff, .git, .quickCommit, .about,
        ]

        private var slots: [SettingsPane: PaneSlotView] = [:]
        private var activePane: SettingsPane?
        private var prewarmTask: Task<Void, Never>?

        override var isFlipped: Bool { true }

        override init(frame frameRect: NSRect) {
            super.init(frame: frameRect)
            wantsLayer = true
            clipsToBounds = true
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        deinit {
            prewarmTask?.cancel()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            prewarmTask?.cancel()
            prewarmTask = nil
            guard window != nil else { return }
            schedulePrewarm()
        }

        private func schedulePrewarm() {
            prewarmTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                for pane in Self.prewarmOrder {
                    guard !Task.isCancelled, let self, self.window != nil else { return }
                    if self.slots[pane] == nil {
                        self.mountOffscreen(pane)
                        try? await Task.sleep(for: .milliseconds(120))
                    }
                }
            }
        }

        private func mountOffscreen(_ pane: SettingsPane) {
            guard slots[pane] == nil else { return }
            let size = bounds.size.width > 0 ? bounds.size : CGSize(width: 580, height: 640)
            let slot = PaneSlotView(pane: pane)
            slot.isActive = false
            slot.frame = NSRect(origin: NSPoint(x: Self.offscreenX, y: 0), size: size)
            slot.hostingView.frame = slot.bounds
            addSubview(slot)
            slots[pane] = slot
        }

        func show(_ pane: SettingsPane) {
            guard pane != activePane else { return }

            CATransaction.begin()
            CATransaction.setDisableActions(true)

            if let previousPane = activePane, let previousSlot = slots[previousPane] {
                if let responder = window?.firstResponder as? NSView, responder.isDescendant(of: previousSlot) {
                    window?.makeFirstResponder(nil)
                }
                previousSlot.isActive = false
                // Only shift the origin — keeping the size unchanged avoids triggering a SwiftUI layout pass.
                if previousSlot.frame.origin.x != Self.offscreenX {
                    previousSlot.setFrameOrigin(NSPoint(x: Self.offscreenX, y: 0))
                }
            }

            let targetSlot: PaneSlotView
            if let cached = slots[pane] {
                targetSlot = cached
            } else {
                let slot = PaneSlotView(pane: pane)
                slot.frame = NSRect(origin: .zero, size: bounds.size)
                slot.hostingView.frame = slot.bounds
                addSubview(slot)
                slots[pane] = slot
                targetSlot = slot
            }

            targetSlot.isActive = true
            if targetSlot.frame.size != bounds.size {
                targetSlot.frame = NSRect(origin: .zero, size: bounds.size)
            } else if targetSlot.frame.origin != .zero {
                targetSlot.setFrameOrigin(.zero)
            }

            CATransaction.commit()

            activePane = pane
        }

        override func layout() {
            super.layout()
            // Only resize the currently visible pane; inactive panes sync their size if revisited.
            if let activePane, let activeSlot = slots[activePane] {
                let targetFrame = NSRect(origin: .zero, size: bounds.size)
                if activeSlot.frame != targetFrame {
                    activeSlot.frame = targetFrame
                }
            }
        }
    }
}

/// Wraps an individual Settings pane inside its own `NSHostingView` with reactive environment bindings.
private struct SettingsPaneHostRoot: View {
    let pane: SettingsPane
    @State private var appearance = AppearanceStore.shared

    var body: some View {
        content
            .environment(\.appearance, appearance.snapshot)
    }

    @ViewBuilder
    private var content: some View {
        switch pane {
        case .general: GeneralSettingsView()
        case .appearance: AppearanceSettingsView()
        case .history: HistorySettingsView()
        case .diff: DiffSettingsView()
        case .git: GitSettingsView()
        case .quickCommit: QuickCommitSettingsView()
        case .ai: AISettingsView()
        case .accounts: AccountsSettingsView()
        case .about: AboutSettingsView()
        }
    }
}

// MARK: - Non-Collapsible Split View Modifier

/// Enforces non-collapsible behavior on the underlying AppKit `NSSplitViewItem`
/// for the sidebar column, preventing collapsing via shortcuts (⌘⌥S), dragging, or double-clicking.
private struct NonCollapsibleSplitViewModifier: NSViewRepresentable {
    func makeNSView(context: Context) -> ObserverView {
        ObserverView()
    }

    func updateNSView(_ nsView: ObserverView, context: Context) {}

    final class ObserverView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DispatchQueue.main.async { [weak window] in
                guard let window else { return }
                SettingsWindowController.lockSidebarNonCollapsible(in: window)
            }
        }
    }
}

#if DEBUG
/// `GRAPH_OPEN_SETTINGS=<pane>` opens Settings on that pane at launch, for checking the panes.
private struct SettingsLaunchModifier: ViewModifier {
    func body(content: Content) -> some View {
        content.task {
            guard let raw = ProcessInfo.processInfo.environment["GRAPH_OPEN_SETTINGS"],
                  let pane = SettingsPane(rawValue: raw) else { return }
            SettingsWindowController.shared.show(pane: pane)
            // The workspace's own New Tab dialog would otherwise keep the focus, leaving Settings drawn inactive.
            try? await Task.sleep(for: .seconds(1.5))
            SettingsWindowController.shared.show(pane: pane)
        }
    }
}

extension View {
    func opensSettingsOnLaunch() -> some View { modifier(SettingsLaunchModifier()) }
}
#endif
