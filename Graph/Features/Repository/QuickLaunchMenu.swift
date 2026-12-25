import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - AppKit Workspace Integration & Bounded Icon Cache

extension QuickLaunchApp {
    private static let maxCachedIcons = 64
    @MainActor private static var iconCache: [String: NSImage] = [:]
    @MainActor private static var iconOrder: [String] = []

    /// Returns a sized copy of the application icon suitable for SwiftUI Menu and Toolbar items,
    /// backed by a bounded 64-entry LRU cache so repeated tab switches do not hit disk or grow unbounded.
    @MainActor
    func menuIcon(size: CGFloat = 16) -> NSImage {
        let key = "\(url.path)@\(Int(size))"
        if let cached = Self.iconCache[key] {
            if Self.iconOrder.last != key, let idx = Self.iconOrder.firstIndex(of: key) {
                Self.iconOrder.remove(at: idx)
                Self.iconOrder.append(key)
            }
            return cached
        }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        let copy = (icon.copy() as? NSImage) ?? icon
        copy.size = NSSize(width: size, height: size)
        Self.iconCache[key] = copy
        Self.iconOrder.append(key)
        while Self.iconOrder.count > Self.maxCachedIcons {
            let evicted = Self.iconOrder.removeFirst()
            Self.iconCache.removeValue(forKey: evicted)
        }
        return copy
    }
}

extension QuickLaunchStore {
    func openInFinder(_ repoURL: URL) {
        noteLastTarget(nil)
        NSWorkspace.shared.open(repoURL)
    }

    func open(_ repoURL: URL, with app: QuickLaunchApp) async throws {
        noteLaunched(app)
        noteLastTarget(app)
        let config = NSWorkspace.OpenConfiguration()
        try await NSWorkspace.shared.open([repoURL], withApplicationAt: app.url, configuration: config)
    }

    func chooseCustomApp(for repoName: String) -> URL? {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Open"
        panel.message = "Choose an application to open \(repoName)"
        return panel.runModal() == .OK ? panel.url : nil
    }
}

/// Left-side toolbar menu for opening the repository in Finder, the selected terminal, or an installed editor.
struct QuickLaunchToolbar: ToolbarContent {
    @Bindable var store: RepositoryStore
    @State private var launcher = QuickLaunchStore.shared

    var body: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            let lastApp = launcher.lastApp
            let terminal = launcher.preferredTerminal
            Menu {
                Button {
                    launcher.openInFinder(store.repo.url)
                } label: {
                    Label("Open in Finder", systemImage: "folder")
                }

                if let terminal {
                    Divider()
                    appMenuButton(terminal)
                }

                if !launcher.editors.isEmpty {
                    Divider()
                    ForEach(launcher.editors) { app in
                        appMenuButton(app)
                    }
                }

                Divider()

                Button {
                    copyRepoPath()
                } label: {
                    Label("Copy Repository Path", systemImage: "doc.on.doc")
                }
            } label: {
                QuickLaunchIcon(app: lastApp)
            } primaryAction: {
                if let lastApp { launch(lastApp) } else { launcher.openInFinder(store.repo.url) }
            }
            // macOS can retain a split button's menu after updating its icon.
            .id(terminal?.id)
            .help("Open in \(lastApp?.name ?? "Finder"). Click the arrow for other apps.")
            .pointingHandCursor()
        }
    }

    private func appMenuButton(_ app: QuickLaunchApp) -> some View {
        Button {
            launch(app)
        } label: {
            Label {
                Text(app.name)
            } icon: {
                Image(nsImage: app.menuIcon(size: 16))
            }
        }
    }

    private func launch(_ app: QuickLaunchApp) {
        let repoURL = store.repo.url
        Task {
            do {
                try await launcher.open(repoURL, with: app)
            } catch {
                store.toast = Toast(kind: .error, message: "Could not open \(app.name): \(error.localizedDescription)")
            }
        }
    }

    private func copyRepoPath() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(store.repo.url.path, forType: .string)
        store.toast = Toast(kind: .info, message: "Copied repository path")
    }
}

/// The Open button's face: the icon of the app a click launches. `nil` is Finder.
struct QuickLaunchIcon: View {
    let app: QuickLaunchApp?

    private static let finder = QuickLaunchApp(
        url: URL(fileURLWithPath: "/System/Library/CoreServices/Finder.app"), name: "Finder", category: .custom
    )

    var body: some View {
        Image(nsImage: (app ?? Self.finder).menuIcon(size: 18))
            .accessibilityLabel("Open in \(app?.name ?? "Finder")")
    }
}
