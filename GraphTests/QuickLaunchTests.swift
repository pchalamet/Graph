import XCTest
@testable import Graph

@MainActor
final class QuickLaunchTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "com.trongduong.graph.tests.quicklaunch.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        if let suiteName {
            defaults?.removePersistentDomain(forName: suiteName)
        }
        defaults = nil
        suiteName = nil
        super.tearDown()
    }

    func testDiscoversInstalledTerminalsAndEditors() {
        let map: [String: URL] = [
            "com.apple.Terminal": URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
            "com.mitchellh.ghostty": URL(fileURLWithPath: "/Applications/Ghostty.app"),
            "com.todesktop.230313mzl4w4u92": URL(fileURLWithPath: "/Applications/Cursor.app"),
            "com.microsoft.VSCode": URL(fileURLWithPath: "/Applications/Visual Studio Code.app")
        ]

        let store = QuickLaunchStore(
            defaults: defaults,
            resolveBundleID: { map[$0] },
            fileExists: { path in map.values.contains { $0.path == path } }
        )

        XCTAssertEqual(store.terminals.map(\.name), ["Terminal", "Ghostty"])
        XCTAssertEqual(store.editors.map(\.name), ["Cursor", "Visual Studio Code"])
        XCTAssertEqual(store.preferredTerminal?.name, "Terminal")
        XCTAssertEqual(store.preferredEditor?.name, "Cursor")
    }

    func testAddAndRemoveCustomAppPersistsAndDeduplicates() {
        let customURL = URL(fileURLWithPath: "/Applications/Fork.app")
        let existingPaths: Set<String> = [customURL.path]

        let store = QuickLaunchStore(
            defaults: defaults,
            resolveBundleID: { _ in nil },
            fileExists: { existingPaths.contains($0) }
        )

        let added = store.addCustomApp(url: customURL)
        XCTAssertEqual(added.name, "Fork")
        XCTAssertTrue(added.isCustom)
        XCTAssertEqual(store.customApps.count, 1)

        // Adding the same custom app again does not duplicate it.
        _ = store.addCustomApp(url: customURL)
        XCTAssertEqual(store.customApps.count, 1)

        // Persisted across reloads.
        let reloaded = QuickLaunchStore(
            defaults: defaults,
            resolveBundleID: { _ in nil },
            fileExists: { existingPaths.contains($0) }
        )
        XCTAssertEqual(reloaded.customApps.map(\.id), [customURL.path])

        reloaded.noteLaunched(added)
        XCTAssertEqual(reloaded.preferredEditor?.id, customURL.path)

        reloaded.removeCustomApp(added)
        XCTAssertTrue(reloaded.customApps.isEmpty)
        XCTAssertNil(reloaded.preferredEditor)
    }

    func testCustomTerminalChoicesPersistAndFallBackOnRemoval() {
        let terminal = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        func makeStore() -> QuickLaunchStore {
            QuickLaunchStore(
                defaults: defaults,
                resolveBundleID: { $0 == "com.apple.Terminal" ? terminal : nil },
                fileExists: { _ in true }
            )
        }

        let store = makeStore()
        let editor = store.addCustomApp(url: URL(fileURLWithPath: "/Applications/My Editor.app"))
        let ttyrex = store.addCustomApp(url: URL(fileURLWithPath: "/Applications/Ttyrex.app"))
        XCTAssertEqual(store.terminalChoices.map(\.id), [terminal.path, editor.id, ttyrex.id])
        store.noteLaunched(editor)
        store.noteLastTarget(store.terminals.first)
        store.setPreferredTerminal(ttyrex)
        XCTAssertEqual(store.lastApp, ttyrex)
        XCTAssertEqual(store.shortcutTerminal, ttyrex)
        store.noteLaunched(ttyrex)
        XCTAssertEqual(store.preferredEditor, editor)
        store.setShortcutTerminal(store.terminals.first)

        let reloaded = makeStore()
        XCTAssertEqual(reloaded.preferredTerminal, ttyrex)
        XCTAssertEqual(reloaded.shortcutTerminal?.id, terminal.path)
        reloaded.setShortcutTerminal(ttyrex)
        reloaded.setPreferredTerminal(reloaded.terminals[0])
        XCTAssertEqual(makeStore().shortcutTerminal, ttyrex)
        XCTAssertEqual(reloaded.lastApp?.id, terminal.path)
        reloaded.setPreferredTerminal(ttyrex)
        reloaded.removeCustomApp(ttyrex)

        let removed = makeStore()
        XCTAssertNil(removed.preferredTerminalPath)
        XCTAssertNil(removed.shortcutTerminalPath)
        XCTAssertEqual(removed.preferredTerminal?.id, terminal.path)
        XCTAssertEqual(removed.shortcutTerminal, removed.preferredTerminal)
    }

    func testAddingKnownAppAsCustomDoesNotDuplicate() {
        let vscodeURL = URL(fileURLWithPath: "/Applications/Visual Studio Code.app")
        let map = ["com.microsoft.VSCode": vscodeURL]

        let store = QuickLaunchStore(
            defaults: defaults,
            resolveBundleID: { map[$0] },
            fileExists: { $0 == vscodeURL.path }
        )

        let returned = store.addCustomApp(url: vscodeURL)
        XCTAssertEqual(returned.id, vscodeURL.path)
        XCTAssertFalse(returned.isCustom)
        XCTAssertTrue(store.customApps.isEmpty)
        XCTAssertEqual(store.editors.count, 1)
    }

    func testPreferredAppFallsBackWhenUninstalled() {
        let terminalURL = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        let ghosttyURL = URL(fileURLWithPath: "/Applications/Ghostty.app")
        let cursorURL = URL(fileURLWithPath: "/Applications/Cursor.app")
        let vscodeURL = URL(fileURLWithPath: "/Applications/Visual Studio Code.app")

        var installed: [String: URL] = [
            "com.apple.Terminal": terminalURL,
            "com.mitchellh.ghostty": ghosttyURL,
            "com.todesktop.230313mzl4w4u92": cursorURL,
            "com.microsoft.VSCode": vscodeURL
        ]

        let store = QuickLaunchStore(
            defaults: defaults,
            resolveBundleID: { installed[$0] },
            fileExists: { path in installed.values.contains { $0.path == path } }
        )

        let ghostty = store.terminals.first { $0.name == "Ghostty" }!
        let vscode = store.editors.first { $0.name == "Visual Studio Code" }!
        store.noteLaunched(ghostty)
        store.noteLaunched(vscode)

        XCTAssertEqual(store.preferredTerminal?.name, "Ghostty")
        XCTAssertEqual(store.preferredEditor?.name, "Visual Studio Code")

        // Simulate Ghostty and VS Code being uninstalled.
        installed.removeValue(forKey: "com.mitchellh.ghostty")
        installed.removeValue(forKey: "com.microsoft.VSCode")
        store.refreshInstalledApps()

        XCTAssertEqual(store.preferredTerminal?.name, "Terminal")
        XCTAssertEqual(store.preferredEditor?.name, "Cursor")
    }

    func testShortcutTerminalIsIndependentOfLastUsed() {
        var installed: [String: URL] = [
            "com.apple.Terminal": URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"),
            "com.mitchellh.ghostty": URL(fileURLWithPath: "/Applications/Ghostty.app")
        ]
        let store = QuickLaunchStore(
            defaults: defaults,
            resolveBundleID: { installed[$0] },
            fileExists: { path in installed.values.contains { $0.path == path } }
        )
        let terminal = store.terminals.first { $0.name == "Terminal" }!
        let ghostty = store.terminals.first { $0.name == "Ghostty" }!

        // Unset: follows the last terminal used.
        store.noteLaunched(ghostty)
        XCTAssertEqual(store.shortcutTerminal?.name, "Ghostty")

        // Fixed: launching another terminal does not move it.
        store.setShortcutTerminal(terminal)
        store.noteLaunched(ghostty)
        XCTAssertEqual(store.shortcutTerminal?.name, "Terminal")

        // Persists across stores.
        let reloaded = QuickLaunchStore(
            defaults: defaults,
            resolveBundleID: { installed[$0] },
            fileExists: { path in installed.values.contains { $0.path == path } }
        )
        XCTAssertEqual(reloaded.shortcutTerminal?.name, "Terminal")

        // Uninstalled: falls back to the last terminal used.
        installed.removeValue(forKey: "com.apple.Terminal")
        store.refreshInstalledApps()
        XCTAssertEqual(store.shortcutTerminal?.name, "Ghostty")

        // Cleared: follows the last terminal used again.
        store.setShortcutTerminal(nil)
        XCTAssertNil(store.shortcutTerminalPath)
    }

    func testLastTargetPersistsAndFallsBackToFinder() {
        var installed: [String: URL] = [
            "com.mitchellh.ghostty": URL(fileURLWithPath: "/Applications/Ghostty.app")
        ]
        func makeStore() -> QuickLaunchStore {
            QuickLaunchStore(
                defaults: defaults,
                resolveBundleID: { installed[$0] },
                fileExists: { path in installed.values.contains { $0.path == path } }
            )
        }
        let store = makeStore()
        XCTAssertNil(store.lastApp, "Finder until something else is used")

        store.noteLastTarget(store.terminals.first)
        XCTAssertEqual(makeStore().lastApp?.name, "Ghostty")

        // Choosing a default terminal in Settings does not change the Open button.
        store.noteLastTarget(nil)
        store.noteLaunched(store.terminals[0])
        XCTAssertNil(makeStore().lastApp)

        // Uninstalled: back to Finder.
        store.noteLastTarget(store.terminals.first)
        installed.removeAll()
        store.refreshInstalledApps()
        XCTAssertNil(store.lastApp)
    }

    func testDisplayNameStripsAppExtension() {
        let url = URL(fileURLWithPath: "/Applications/My Custom Editor.app")
        XCTAssertEqual(QuickLaunchApp.displayName(for: url), "My Custom Editor")
    }

    nonisolated func testCoreDirectoryContainsZeroUIFrameworkImports() throws {
        let repoRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let coreRoot = repoRoot.appendingPathComponent("Graph/Core", isDirectory: true)
        let forbidden: Set<String> = ["SwiftUI", "AppKit", "CoreText", "UniformTypeIdentifiers"]
        let enumerator = try XCTUnwrap(FileManager.default.enumerator(at: coreRoot, includingPropertiesForKeys: nil))
        var violations: [String] = []

        for case let fileURL as URL in enumerator where fileURL.pathExtension == "swift" {
            let contents = try String(contentsOf: fileURL, encoding: .utf8)
            for (lineNumber, line) in contents.components(separatedBy: .newlines).enumerated() {
                let trimmed = line.trimmingCharacters(in: .whitespaces)
                guard trimmed.hasPrefix("import ") else { continue }
                let module = trimmed.dropFirst("import ".count)
                    .split(whereSeparator: { $0.isWhitespace || $0 == "." })
                    .first
                    .map(String.init) ?? ""
                if forbidden.contains(module) {
                    violations.append("\(fileURL.lastPathComponent):\(lineNumber + 1): \(trimmed)")
                }
            }
        }
        XCTAssertTrue(violations.isEmpty, "Core/ must remain free of UI framework imports: \(violations)")
    }
}
