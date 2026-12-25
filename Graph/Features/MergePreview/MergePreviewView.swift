import SwiftUI

struct MergePreviewView: View {
    let store: RepositoryStore
    @State private var model: MergePreviewViewModel
    @State private var showDetails = false
    @Environment(\.dismiss) private var dismiss

    init(store: RepositoryStore, request: MergePreviewRequest) {
        self.store = store
        _model = State(initialValue: MergePreviewViewModel(repo: store.repo, sourceRef: request.sourceRef))
    }

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            header
            HStack(spacing: Spacing.l) {
                Text("Incoming").appFont(.caption).foregroundStyle(.secondary)
                TextField("Branch, tag or commit", text: $model.sourceRef)
                    .textFieldStyle(.roundedBorder).onSubmit { model.reload() }
                Picker("Merge mode", selection: $model.intent) {
                    ForEach(MergeIntent.allCases) { Text($0.title).tag($0) }
                }.fixedSize()
            }
            .padding(.horizontal, Spacing.huge).padding(.bottom, Spacing.l)
            Divider()
            if let snapshot = model.snapshot {
                MergePreviewSummaryView(snapshot: snapshot)
                if let error = model.errorMessage { notice(error) }
                else if !model.inputMatches { notice("Inputs changed. Refresh to update the preview.") }
                else if snapshot.identity.targetBranch == nil { notice("Check out a branch before merging this preview.") }
                else if !store.status.isClean { notice("Commit or stash local changes before merging.") }
                else if snapshot.topology == .fastForwardBlocked { notice("These branches have diverged. Choose another merge mode to continue.") }
                Divider()
                content(snapshot)
            } else if model.isLoading {
                ProgressView("Computing merge preview…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(model.errorMessage == nil ? "Preview a Merge" : "Preview Unavailable",
                                       systemImage: "arrow.triangle.merge",
                                       description: Text(model.errorMessage ?? "Enter an incoming branch, tag or commit, then refresh."))
            }
            Divider()
            footer
        }
        .gitInspectionSheetSize()
        .background(Palette.surface)
        .task { model.reload() }
        .onDisappear { model.cancel() }
        .onChange(of: model.intent) { _, _ in model.reload() }
        .onChange(of: model.showBase) { _, _ in model.rebuildDocument() }
        .sheet(isPresented: $showDetails) { GitOutputSheet(title: "Merge Diagnostics", text: model.diagnostics) }
        .interactiveDismissDisabled(store.isApplyingMergePreview)
    }

    private var header: some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: "arrow.triangle.merge").foregroundStyle(Palette.accent)
            Text("Merge Preview").appFont(.heading, .semibold)
            Text(store.name)
                .appFont(.caption, .medium)
                .foregroundStyle(.secondary)
                .padding(.horizontal, Spacing.s)
                .padding(.vertical, Spacing.xxs)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
            Spacer()
            if model.isLoading { ProgressView().controlSize(.small) }
            Button("Refresh", systemImage: "arrow.clockwise") { model.reload() }
                .disabled(store.isApplyingMergePreview || model.sourceRef.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(.horizontal, Spacing.huge)
        .padding(.top, Spacing.xl)
        .padding(.bottom, Spacing.m)
        .glassButtonStyle()
    }

    private func content(_ snapshot: MergePreviewSnapshot) -> some View {
        @Bindable var model = model
        return HSplitView {
            VStack(spacing: 0) {
                VStack(alignment: .leading, spacing: Spacing.s) {
                    TextField("Filter files", text: $model.fileFilter)
                        .textFieldStyle(.roundedBorder)
                        .controlSize(.small)
                    Toggle("Conflicts only", isOn: $model.conflictsOnly)
                        .toggleStyle(.checkbox)
                        .appFont(.caption)
                        .controlSize(.small)
                }
                .padding(.horizontal, Spacing.l)
                .padding(.vertical, Spacing.m)
                Divider()
                SnapshotFileListView(items: model.visibleFiles, selection: model.selectedPath, onSelect: model.select)
                if snapshot.result.hasConflicts {
                    Divider()
                    Button("View Diagnostics…", systemImage: "stethoscope") { showDetails = true }
                        .glassButtonStyle()
                        .controlSize(.small)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, Spacing.l)
                        .padding(.vertical, Spacing.m)
                }
            }
            .frame(minWidth: 180, idealWidth: Sizing.inspectionSidebar, maxWidth: 320)
            MergePreviewContentView(model: model, openDiff: openDiff)
                .frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var footer: some View {
        HStack(spacing: Spacing.l) {
            Text("Preview of committed changes").appFont(.caption).foregroundStyle(.secondary)
            Spacer()
            if store.isApplyingMergePreview { ProgressView().controlSize(.small); Text("Merging…").appFont(.caption) }
            Button("Close") { dismiss() }.keyboardShortcut(.cancelAction).disabled(store.isApplyingMergePreview)
            Button("Merge") {
                guard let snapshot = model.snapshot else { return }
                Task {
                    let success = await store.applyMergePreview(snapshot)
                    if success || store.status.operation == .merge { dismiss() }
                    else { model.markStale(store.toast?.message) }
                }
            }
            .glassButtonStyle(prominent: true)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!canMerge)
        }
        .glassButtonStyle()
        .padding(.horizontal, Spacing.huge)
        .padding(.vertical, Spacing.l)
    }

    private var canMerge: Bool {
        guard let snapshot = model.snapshot else { return false }
        return model.inputMatches && store.canApplyMergePreview(snapshot)
    }

    private func notice(_ message: String) -> some View {
        Label(message, systemImage: "info.circle")
            .appFont(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Spacing.huge).padding(.bottom, Spacing.m)
    }

    private func openDiff() {
        guard let file = model.file else { return }
        let a = model.showBase ? file.base ?? file.ours : file.ours
        func side(_ value: SnapshotFileSide) -> DiffSide {
            DiffSide(revision: value.object.map { .blob($0.value) } ?? .empty, path: value.path.string ?? value.path.display)
        }
        store.openDiff(.snapshots(a: side(a), b: side(file.result)))
    }
}
