import AppKit
import ServiceManagement
import SwiftUI

extension AppTheme {
    var symbol: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max"
        case .dark: "moon"
        }
    }

    /// Applies to every window of the app; `system` hands the choice back to macOS.
    @MainActor
    func apply() {
        let appearance: NSAppearance? = switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
        NSApplication.shared.appearance = appearance
    }
}

struct GeneralSettingsView: View {
    @AppStorage(WorkspaceSettings.showTabBarKey) private var showTabBar = WorkspaceSettings.showTabBarDefault
    @AppStorage(WorkspaceSettings.reopenTabsKey) private var reopenTabs = WorkspaceSettings.reopenTabsDefault
    @AppStorage(AvatarSettings.enabledKey) private var loadAvatars = true
    @AppStorage(QuickCommitSettings.showMenuBarKey) private var showMenuBar = QuickCommitSettings.showMenuBarDefault
    @State private var launchAtLogin = false
    @State private var launchAtLoginError: String?
    @State private var cliStatus: CLIInstaller.Status = .unavailable
    @State private var cliMessage: (isError: Bool, text: String)?
    @State private var launcher = QuickLaunchStore.shared
    @State private var quickCommit = QuickCommitController.shared

    var body: some View {
        Form {
            Section("Startup & Menu Bar") {
                Toggle(isOn: Binding(
                    get: { launchAtLogin },
                    set: { setLaunchAtLogin($0) }
                )) {
                    SettingLabel(
                        "Launch at login",
                        detail: "Starts Graph in the background when you log in so the menu bar and Quick Commit are always ready."
                    )
                }

                if let launchAtLoginError {
                    Label(launchAtLoginError, systemImage: "exclamationmark.triangle.fill")
                        .appFont(.micro)
                        .foregroundStyle(Palette.warning)
                }

                Toggle(isOn: $showMenuBar) {
                    SettingLabel(
                        "Show Graph in Menu Bar",
                        detail: "Keeps a lightweight status item in the menu bar so you can review and commit without opening the main window."
                    )
                }
            }

            Section("Tabs") {
                Toggle(isOn: $reopenTabs) {
                    SettingLabel(
                        "Reopen tabs when Graph starts",
                        detail: "Brings back the repositories you had open. Pinned tabs always come back."
                    )
                }
                Toggle(isOn: $showTabBar) {
                    SettingLabel(
                        "Always show the tab bar",
                        detail: "When off, the bar appears only once two or more tabs are open."
                    )
                }
            }

            openIn

            commandLineSection

            Section("Privacy") {
                Toggle(isOn: $loadAvatars) {
                    SettingLabel(
                        "Show author profile pictures",
                        detail: "Asks GitHub (using the gh tool if installed) and Gravatar, sending the repository name, commit IDs and a scrambled form (hash) of author emails. When off, you see initials and nothing is sent."
                    )
                }
            }

            RestoreDefaultsSection(isDefault: isDefault) {
                reopenTabs = WorkspaceSettings.reopenTabsDefault
                showTabBar = WorkspaceSettings.showTabBarDefault
                showMenuBar = QuickCommitSettings.showMenuBarDefault
                loadAvatars = true
                launcher.setShortcutTerminal(nil)
                quickCommit.reloadMenuBar()
            }
        }
        .settingsPane()
        .onChange(of: loadAvatars) { AvatarStore.shared.settingsChanged() }
        .onChange(of: showMenuBar) { quickCommit.reloadMenuBar() }
        .task {
            await refreshSystemState()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refreshSystemState() }
        }
    }

    private func refreshSystemState() async {
        async let appsRefresh: Void = launcher.refreshInstalledAppsInBackground()
        async let systemProbe: (Bool, CLIInstaller.Status) = Task.detached(priority: .utility) {
            let loginEnabled = SMAppService.mainApp.status == .enabled
            let status = CLIInstaller().status()
            return (loginEnabled, status)
        }.value

        let (loginEnabled, status) = await systemProbe
        _ = await appsRefresh
        guard !Task.isCancelled else { return }
        if launchAtLogin != loginEnabled { launchAtLogin = loginEnabled }
        if cliStatus != status { cliStatus = status }
    }

    private var isDefault: Bool {
        reopenTabs == WorkspaceSettings.reopenTabsDefault
            && showTabBar == WorkspaceSettings.showTabBarDefault
            && showMenuBar == QuickCommitSettings.showMenuBarDefault
            && loadAvatars
            && launcher.shortcutTerminalPath == nil
    }

    private var commandLineSection: some View {
        Section {
            cliInstallerRow
        } header: {
            Text("Command Line")
        } footer: {
            Text("Run `graph open` to open a repository in Graph, or `graph quick` (`graph commit`) to summon Quick Commit from any terminal.")
        }
    }

    @ViewBuilder
    private var cliInstallerRow: some View {
        VStack(alignment: .leading, spacing: Spacing.xs) {
            HStack(spacing: Spacing.m) {
                SettingLabel("Command-line tool (`graph`)", detail: cliStatusDetail)
                Spacer(minLength: Spacing.m)
                switch cliStatus {
                case .unavailable:
                    EmptyView()
                case .notInstalled:
                    Button("Install CLI") { installCLI() }
                        .glassButtonStyle()
                        .controlSize(.small)
                        .pointingHandCursor()
                case .installed:
                    Button("Uninstall") { uninstallCLI() }
                        .glassButtonStyle()
                        .controlSize(.small)
                        .pointingHandCursor()
                case .installedElsewhere:
                    Button("Update Link") { installCLI() }
                        .glassButtonStyle()
                        .controlSize(.small)
                        .pointingHandCursor()
                }
            }
            if let cliMessage {
                Label(cliMessage.text, systemImage: cliMessage.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .appFont(.micro)
                    .foregroundStyle(cliMessage.isError ? Palette.warning : Palette.positive)
                    .textSelection(.enabled)
            }
        }
    }

    private var cliStatusDetail: String {
        switch cliStatus {
        case .unavailable:
            return "Bundled `graph` CLI binary wasn’t found in this build."
        case .notInstalled:
            return "Installs a `graph` symlink so you can run `graph open` or `graph quick` from Terminal."
        case .installed(let path):
            return "Installed at \(path)."
        case .installedElsewhere(let path, let pointsTo):
            if let pointsTo {
                return "Currently at \(path) → \(pointsTo). Update it to point to this Graph build."
            }
            return "A non-symlink file already exists at \(path)."
        }
    }

    private func installCLI() {
        cliMessage = nil
        let installer = CLIInstaller()
        do {
            let path = try installer.install()
            cliStatus = installer.status()
            cliMessage = (false, "Installed at \(path). Try `graph open` or `graph quick` in any repository.")
        } catch {
            cliStatus = installer.status()
            cliMessage = (true, error.localizedDescription)
        }
    }

    private func uninstallCLI() {
        cliMessage = nil
        let installer = CLIInstaller()
        do {
            try installer.uninstall()
            cliStatus = installer.status()
            cliMessage = (false, "Removed `graph` command-line link.")
        } catch {
            cliStatus = installer.status()
            cliMessage = (true, error.localizedDescription)
        }
    }

    private func setLaunchAtLogin(_ enabled: Bool) {
        launchAtLoginError = nil
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = SMAppService.mainApp.status == .enabled
        } catch {
            launchAtLogin = SMAppService.mainApp.status == .enabled
            launchAtLoginError = "Couldn’t update login item: \(error.localizedDescription)"
        }
    }

    private var openIn: some View {
        Section("Open In") {
            if let preferred = launcher.preferredTerminal {
                Picker(selection: Binding(get: { preferred }, set: launcher.setPreferredTerminal)) {
                    ForEach(launcher.terminalChoices) { app in
                        Text(app.name).tag(app)
                    }
                } label: {
                    SettingLabel("Terminal", detail: "Shown in the toolbar and Repository › Open In. Follows the last terminal you used.")
                }
                Picker(selection: Binding(get: { launcher.fixedShortcutTerminal }, set: launcher.setShortcutTerminal)) {
                    Text("Last Used (\(preferred.name))").tag(nil as QuickLaunchApp?)
                    Divider()
                    ForEach(launcher.terminalChoices) { app in
                        Text(app.name).tag(Optional(app))
                    }
                } label: {
                    SettingLabel("Control-` opens", detail: "The terminal Repository › Open in Terminal uses. Last Used follows the terminal above.")
                }
            }
            ForEach(launcher.customApps) { app in
                HStack(spacing: Spacing.m) {
                    Image(nsImage: app.menuIcon())
                    Text(app.name)
                    Spacer(minLength: Spacing.m)
                    Button("Remove") { launcher.removeCustomApp(app) }
                        .glassButtonStyle()
                        .controlSize(.small)
                }
            }
            HStack {
                SettingLabel("Your own apps", detail: "Add an app here to make it available in both terminal menus.")
                Spacer(minLength: Spacing.m)
                Button("Add App…") {
                    if let url = launcher.chooseCustomApp(for: "repositories") { launcher.addCustomApp(url: url) }
                }
                .glassButtonStyle()
            }
        }
    }
}
