import AppKit
import Foundation
import Observation
import UniformTypeIdentifiers

/// An installed or user-added application that can open a repository.
struct QuickLaunchApp: Identifiable, Hashable, Sendable {
    enum Category: String, Hashable, Sendable {
        case terminal
        case editor
        case custom
    }

    let id: String
    let name: String
    let url: URL
    let category: Category
    let isCustom: Bool

    init(url: URL, name: String? = nil, category: Category, isCustom: Bool = false) {
        let standardized = url.standardizedFileURL
        self.id = standardized.path
        self.url = standardized
        self.name = name ?? Self.displayName(for: standardized)
        self.category = category
        self.isCustom = isCustom
    }

    /// Returns a 16x16 copy of the application icon suitable for SwiftUI Menu and Toolbar items.
    /// SwiftUI Menu on macOS renders `Image(nsImage:)` at `NSImage.size` rather than `.frame(...)`.
    @MainActor
    func menuIcon(size: CGFloat = 16) -> NSImage {
        let key = "\(url.path)@\(Int(size))"
        if let cached = Self.iconCache[key] { return cached }
        let icon = NSWorkspace.shared.icon(forFile: url.path)
        let copy = (icon.copy() as? NSImage) ?? icon
        copy.size = NSSize(width: size, height: size)
        Self.iconCache[key] = copy
        return copy
    }

    /// The toolbar rebuilds its menu on every tab switch; `NSWorkspace.icon(forFile:)` hits the disk each time.
    @MainActor private static var iconCache: [String: NSImage] = [:]

    static func displayName(for url: URL) -> String {
        if let bundle = Bundle(url: url) {
            if let displayName = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String,
               !displayName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return displayName
            }
            if let bundleName = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String,
               !bundleName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return bundleName
            }
        }
        let filename = url.lastPathComponent
        if filename.lowercased().hasSuffix(".app") {
            return String(filename.dropLast(4))
        }
        return filename
    }
}

struct KnownAppDescriptor: Sendable {
    let name: String
    let bundleIDs: [String]
}

/// Discovers installed terminals and editors, manages user-added custom apps,
/// remembers the last-used terminal and editor, and launches repositories in them.
@MainActor
@Observable
final class QuickLaunchStore {
    static let shared = QuickLaunchStore()

    static let knownTerminals: [KnownAppDescriptor] = [
        KnownAppDescriptor(name: "Terminal", bundleIDs: ["com.apple.Terminal"]),
        KnownAppDescriptor(name: "iTerm", bundleIDs: ["com.googlecode.iterm2"]),
        KnownAppDescriptor(name: "Ghostty", bundleIDs: ["com.mitchellh.ghostty"]),
        KnownAppDescriptor(name: "Warp", bundleIDs: ["dev.warp.Warp-Stable"]),
        KnownAppDescriptor(name: "Kitty", bundleIDs: ["net.kovidgoyal.kitty"]),
        KnownAppDescriptor(name: "WezTerm", bundleIDs: ["com.github.wez.wezterm"]),
        KnownAppDescriptor(name: "Alacritty", bundleIDs: ["org.alacritty"]),
        KnownAppDescriptor(name: "Hyper", bundleIDs: ["co.zeit.hyper"]),
        KnownAppDescriptor(name: "Tabby", bundleIDs: ["org.tabby"])
    ]

    static let knownEditors: [KnownAppDescriptor] = [
        KnownAppDescriptor(name: "Cursor", bundleIDs: ["com.todesktop.230313mzl4w4u92"]),
        KnownAppDescriptor(name: "Visual Studio Code", bundleIDs: ["com.microsoft.VSCode"]),
        KnownAppDescriptor(name: "VS Code Insiders", bundleIDs: ["com.microsoft.VSCodeInsiders"]),
        KnownAppDescriptor(name: "VSCodium", bundleIDs: ["com.vscodium"]),
        KnownAppDescriptor(name: "Windsurf", bundleIDs: ["com.exafunction.windsurf"]),
        KnownAppDescriptor(name: "Antigravity", bundleIDs: ["com.google.antigravity"]),
        KnownAppDescriptor(name: "Zed", bundleIDs: ["dev.zed.Zed"]),
        KnownAppDescriptor(name: "Zed Preview", bundleIDs: ["dev.zed.Zed-Preview"]),
        KnownAppDescriptor(name: "Xcode", bundleIDs: ["com.apple.dt.Xcode"]),
        KnownAppDescriptor(name: "Sublime Text", bundleIDs: ["com.sublimetext.4", "com.sublimetext.3"]),
        KnownAppDescriptor(name: "Nova", bundleIDs: ["com.panic.Nova"]),
        KnownAppDescriptor(name: "BBEdit", bundleIDs: ["com.barebones.bbedit"]),
        KnownAppDescriptor(name: "Fleet", bundleIDs: ["Fleet.app"]),
        KnownAppDescriptor(name: "Android Studio", bundleIDs: ["com.google.android.studio"]),
        KnownAppDescriptor(name: "IntelliJ IDEA", bundleIDs: ["com.jetbrains.intellij", "com.jetbrains.intellij.ce"]),
        KnownAppDescriptor(name: "WebStorm", bundleIDs: ["com.jetbrains.WebStorm"]),
        KnownAppDescriptor(name: "PyCharm", bundleIDs: ["com.jetbrains.pycharm", "com.jetbrains.pycharm.ce"]),
        KnownAppDescriptor(name: "GoLand", bundleIDs: ["com.jetbrains.goland"]),
        KnownAppDescriptor(name: "PhpStorm", bundleIDs: ["com.jetbrains.PhpStorm"]),
        KnownAppDescriptor(name: "RustRover", bundleIDs: ["com.jetbrains.rustrover"]),
        KnownAppDescriptor(name: "Rider", bundleIDs: ["com.jetbrains.rider"]),
        KnownAppDescriptor(name: "CLion", bundleIDs: ["com.jetbrains.CLion"]),
        KnownAppDescriptor(name: "RubyMine", bundleIDs: ["com.jetbrains.rubymine"]),
        KnownAppDescriptor(name: "DataGrip", bundleIDs: ["com.jetbrains.datagrip"])
    ]

    private enum Keys {
        static let customAppPaths = "graph.quickLaunch.customAppPaths"
        static let preferredTerminalPath = "graph.quickLaunch.preferredTerminalPath"
        static let preferredEditorPath = "graph.quickLaunch.preferredEditorPath"
        static let shortcutTerminalPath = "graph.quickLaunch.shortcutTerminalPath"
        static let lastTargetID = "graph.quickLaunch.lastTargetID"
    }

    private let defaults: UserDefaults
    private let resolveBundleID: (String) -> URL?
    private let fileExists: (String) -> Bool

    private(set) var terminals: [QuickLaunchApp] = []
    private(set) var editors: [QuickLaunchApp] = []
    private(set) var customApps: [QuickLaunchApp] = []
    private(set) var preferredTerminalPath: String?
    private(set) var preferredEditorPath: String?
    /// The terminal Control-` opens, chosen in Settings. `nil` follows the last terminal used.
    private(set) var shortcutTerminalPath: String?
    /// What a repository was last opened with: an app's path, or `nil` for Finder.
    private(set) var lastTargetID: String?

    init(
        defaults: UserDefaults = .standard,
        resolveBundleID: @escaping (String) -> URL? = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
        fileExists: @escaping (String) -> Bool = { FileManager.default.fileExists(atPath: $0) }
    ) {
        self.defaults = defaults
        self.resolveBundleID = resolveBundleID
        self.fileExists = fileExists
        self.preferredTerminalPath = defaults.string(forKey: Keys.preferredTerminalPath)
        self.preferredEditorPath = defaults.string(forKey: Keys.preferredEditorPath)
        self.shortcutTerminalPath = defaults.string(forKey: Keys.shortcutTerminalPath)
        self.lastTargetID = defaults.string(forKey: Keys.lastTargetID)
        refreshInstalledApps()
    }

    /// Repeat the last toolbar choice, following Settings when the terminal changes.
    var lastApp: QuickLaunchApp? {
        guard let lastTargetID else { return nil }
        if terminalChoices.contains(where: { $0.id == lastTargetID }) { return preferredTerminal }
        return editors.first { $0.id == lastTargetID }
    }

    /// Remembers what the toolbar's Open button repeats. `nil` is Finder.
    func noteLastTarget(_ app: QuickLaunchApp?) {
        lastTargetID = app?.id
        if let app {
            defaults.set(app.id, forKey: Keys.lastTargetID)
        } else {
            defaults.removeObject(forKey: Keys.lastTargetID)
        }
    }

    var terminalChoices: [QuickLaunchApp] { terminals + customApps }

    func setPreferredTerminal(_ app: QuickLaunchApp) {
        preferredTerminalPath = app.id
        defaults.set(app.id, forKey: Keys.preferredTerminalPath)
    }

    var preferredTerminal: QuickLaunchApp? {
        if let preferredTerminalPath,
           let match = terminalChoices.first(where: { $0.id == preferredTerminalPath }) {
            return match
        }
        return terminalChoices.first
    }

    var fixedShortcutTerminal: QuickLaunchApp? {
        guard let shortcutTerminalPath else { return nil }
        return terminalChoices.first { $0.id == shortcutTerminalPath }
    }

    var shortcutTerminal: QuickLaunchApp? {
        fixedShortcutTerminal ?? preferredTerminal
    }

    /// Fixes the terminal Control-` opens, or passes `nil` to follow the last terminal used.
    func setShortcutTerminal(_ app: QuickLaunchApp?) {
        shortcutTerminalPath = app?.id
        if let app {
            defaults.set(app.id, forKey: Keys.shortcutTerminalPath)
        } else {
            defaults.removeObject(forKey: Keys.shortcutTerminalPath)
        }
    }

    var editorAndCustomApps: [QuickLaunchApp] {
        editors + customApps
    }

    var preferredEditor: QuickLaunchApp? {
        let all = editorAndCustomApps
        if let preferredEditorPath,
           let match = all.first(where: { $0.id == preferredEditorPath }) {
            return match
        }
        return all.first
    }

    func refreshInstalledApps() {
        let result = Self.discoverApps(
            storedCustomPaths: defaults.stringArray(forKey: Keys.customAppPaths) ?? [],
            resolveBundleID: resolveBundleID,
            fileExists: fileExists
        )
        applyDiscovery(result)
    }

    /// Scans installed terminals, editors, and custom apps off the main thread and only updates observable state
    /// when the discovered list actually changed.
    func refreshInstalledAppsInBackground() async {
        let storedCustomPaths = defaults.stringArray(forKey: Keys.customAppPaths) ?? []
        let result = await Task.detached(priority: .utility) {
            Self.discoverApps(
                storedCustomPaths: storedCustomPaths,
                resolveBundleID: { NSWorkspace.shared.urlForApplication(withBundleIdentifier: $0) },
                fileExists: { FileManager.default.fileExists(atPath: $0) }
            )
        }.value
        guard !Task.isCancelled else { return }
        applyDiscovery(result)
    }

    private struct DiscoveryResult: Sendable {
        let terminals: [QuickLaunchApp]
        let editors: [QuickLaunchApp]
        let customApps: [QuickLaunchApp]
        let storedCustomPaths: [String]
        let validCustomPaths: [String]
    }

    private nonisolated static func discoverApps(
        storedCustomPaths: [String],
        resolveBundleID: (String) -> URL?,
        fileExists: (String) -> Bool
    ) -> DiscoveryResult {
        func firstExistingBundleURL(for bundleIDs: [String]) -> URL? {
            for bundleID in bundleIDs {
                if let url = resolveBundleID(bundleID), fileExists(url.path) {
                    return url
                }
            }
            return nil
        }

        var seenPaths = Set<String>()

        var discoveredTerminals: [QuickLaunchApp] = []
        for descriptor in knownTerminals {
            if let url = firstExistingBundleURL(for: descriptor.bundleIDs) {
                let path = url.standardizedFileURL.path
                if seenPaths.insert(path).inserted {
                    discoveredTerminals.append(
                        QuickLaunchApp(url: url, name: descriptor.name, category: .terminal)
                    )
                }
            }
        }

        var discoveredEditors: [QuickLaunchApp] = []
        for descriptor in knownEditors {
            if let url = firstExistingBundleURL(for: descriptor.bundleIDs) {
                let path = url.standardizedFileURL.path
                if seenPaths.insert(path).inserted {
                    discoveredEditors.append(
                        QuickLaunchApp(url: url, name: descriptor.name, category: .editor)
                    )
                }
            }
        }

        var validCustomPaths: [String] = []
        var discoveredCustomApps: [QuickLaunchApp] = []

        for rawPath in storedCustomPaths {
            let url = URL(fileURLWithPath: rawPath).standardizedFileURL
            let path = url.path
            guard fileExists(path) else { continue }
            guard !seenPaths.contains(path) else { continue }
            seenPaths.insert(path)
            validCustomPaths.append(path)
            discoveredCustomApps.append(
                QuickLaunchApp(url: url, category: .custom, isCustom: true)
            )
        }

        return DiscoveryResult(
            terminals: discoveredTerminals,
            editors: discoveredEditors,
            customApps: discoveredCustomApps,
            storedCustomPaths: storedCustomPaths,
            validCustomPaths: validCustomPaths
        )
    }

    private func applyDiscovery(_ result: DiscoveryResult) {
        if result.validCustomPaths != result.storedCustomPaths {
            defaults.set(result.validCustomPaths, forKey: Keys.customAppPaths)
        }
        if terminals != result.terminals { terminals = result.terminals }
        if editors != result.editors { editors = result.editors }
        if customApps != result.customApps { customApps = result.customApps }
    }

    @discardableResult
    func addCustomApp(url: URL) -> QuickLaunchApp {
        let standardized = url.standardizedFileURL
        let path = standardized.path

        if let existing = (terminals + editors + customApps).first(where: { $0.id == path }) {
            return existing
        }

        var paths = defaults.stringArray(forKey: Keys.customAppPaths) ?? []
        if !paths.contains(path) {
            paths.append(path)
            defaults.set(paths, forKey: Keys.customAppPaths)
        }

        refreshInstalledApps()
        if let added = customApps.first(where: { $0.id == path }) {
            return added
        }
        return QuickLaunchApp(url: standardized, category: .custom, isCustom: true)
    }

    func removeCustomApp(_ app: QuickLaunchApp) {
        var paths = defaults.stringArray(forKey: Keys.customAppPaths) ?? []
        paths.removeAll { URL(fileURLWithPath: $0).standardizedFileURL.path == app.id }
        defaults.set(paths, forKey: Keys.customAppPaths)

        if preferredTerminalPath == app.id {
            preferredTerminalPath = nil
            defaults.removeObject(forKey: Keys.preferredTerminalPath)
        }
        if shortcutTerminalPath == app.id { setShortcutTerminal(nil) }
        if lastTargetID == app.id { noteLastTarget(nil) }
        if preferredEditorPath == app.id {
            preferredEditorPath = nil
            defaults.removeObject(forKey: Keys.preferredEditorPath)
        }

        refreshInstalledApps()
    }

    func noteLaunched(_ app: QuickLaunchApp) {
        switch app.category {
        case .terminal:
            setPreferredTerminal(app)
        case .custom where app.id == preferredTerminal?.id || app.id == shortcutTerminalPath:
            setPreferredTerminal(app)
        case .editor, .custom:
            preferredEditorPath = app.id
            defaults.set(app.id, forKey: Keys.preferredEditorPath)
        }
    }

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

    private func firstExistingBundleURL(for bundleIDs: [String]) -> URL? {
        for bundleID in bundleIDs {
            if let url = resolveBundleID(bundleID), fileExists(url.path) {
                return url
            }
        }
        return nil
    }
}
