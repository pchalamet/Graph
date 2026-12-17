import SwiftUI

struct HistorySettingsView: View {
    @AppStorage(HistorySettings.limitKey) private var limit = HistorySettings.limitDefault
    @AppStorage(HistorySettings.showRemoteBranchesKey) private var showRemoteBranches = HistorySettings.showRemoteBranchesDefault

    var body: some View {
        Form {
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
        limit == HistorySettings.limitDefault
            && showRemoteBranches == HistorySettings.showRemoteBranchesDefault
    }

    private var openStores: [RepositoryStore] { WorkspaceStore.shared.tabs.compactMap(\.store) }

    private func reloadOpenRepositories() {
        for store in openStores { Task { await store.reloadCommits() } }
    }
}
