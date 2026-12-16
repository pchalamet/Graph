import SwiftUI

struct HistorySettingsView: View {
    @AppStorage(CommitInspectorStyle.storageKey) private var inspectorStyle = CommitInspectorStyle.rightPanel
    @AppStorage(CommitFilesViewMode.storageKey) private var filesViewMode = CommitFilesViewMode.tree
    @AppStorage(HistorySettings.limitKey) private var limit = HistorySettings.limitDefault
    @AppStorage(HistorySettings.showRemoteBranchesKey) private var showRemoteBranches = HistorySettings.showRemoteBranchesDefault

    var body: some View {
        Form {
            Section {
                ChoiceTiles(title: "Where commit details appear",
                            choices: CommitInspectorStyle.allCases.map { Choice(value: $0, title: $0.title, symbol: $0.symbol) },
                            selection: $inspectorStyle)
                Picker(selection: $filesViewMode) {
                    ForEach(CommitFilesViewMode.allCases) { Text($0.title).tag($0) }
                } label: {
                    SettingLabel("Changed files in Bottom Panel",
                                 detail: "Group a commit’s files by folder, or list them one after another.")
                }
            } header: {
                Text("Commit Details")
            } footer: {
                Text("Right Panel shows details beside the graph. Bottom Panel keeps them below the graph as you scroll.")
            }

            Section("History") {
                Picker(selection: $limit) {
                    ForEach(HistorySettings.limitOptions, id: \.self) { count in
                        Text("\(count.formatted()) commits").tag(count)
                    }
                } label: {
                    SettingLabel("Load up to", detail: "Newest first. A lower number opens large repositories faster.")
                }
                Toggle(isOn: $showRemoteBranches) {
                    SettingLabel("Show remote branches",
                                 detail: "Includes branches such as origin/main. The switch in the graph changes only the repository you’re viewing.")
                }
            }

            RestoreDefaultsSection(isDefault: isDefault) {
                inspectorStyle = .rightPanel
                filesViewMode = .tree
                limit = HistorySettings.limitDefault
                showRemoteBranches = HistorySettings.showRemoteBranchesDefault
            }
        }
        .settingsPane()
        .onChange(of: limit) { reloadOpenRepositories() }
        .onChange(of: showRemoteBranches) { _, value in
            for store in openStores { store.showRemoteBranches = value }
            reloadOpenRepositories()
        }
    }

    private var isDefault: Bool {
        inspectorStyle == .rightPanel && filesViewMode == .tree && limit == HistorySettings.limitDefault
            && showRemoteBranches == HistorySettings.showRemoteBranchesDefault
    }

    private var openStores: [RepositoryStore] { WorkspaceStore.shared.tabs.compactMap(\.store) }

    private func reloadOpenRepositories() {
        for store in openStores { Task { await store.reloadCommits() } }
    }
}
