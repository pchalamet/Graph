import SwiftUI
import AppKit

struct MergeReviewView: View {
    @State private var model: MergeReviewViewModel
    @State private var saveError: String?
    @Environment(\.dismiss) private var dismiss

    init(repo: GitRepository, source: MergeReviewSource) {
        _model = State(initialValue: MergeReviewViewModel(repo: repo, source: source))
    }

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack(spacing: Spacing.m) {
                Image(systemName: "arrow.triangle.merge").foregroundStyle(Palette.accent)
                Text(model.source.title).appFont(.heading, .semibold)
                if case .commit(let oid) = model.source {
                    Text(String(oid.prefix(8)))
                        .appFont(.caption, design: .monospaced)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, Spacing.s)
                        .padding(.vertical, Spacing.xxs)
                        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
                }
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") { model.reload() }
                    .glassButtonStyle().disabled(model.isLoading)
            }
            .padding(.horizontal, Spacing.huge)
            .padding(.top, Spacing.xl)
            .padding(.bottom, Spacing.xs)
            Text(provenance)
                .appFont(.caption)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Spacing.huge)
                .padding(.bottom, Spacing.l)
            Divider()
            if model.isLoading {
                ProgressView("Reading resolution changes…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = model.error {
                ContentUnavailableView("Review Unavailable", systemImage: "exclamationmark.triangle", description: Text(error))
            } else if model.review?.isEmpty == true {
                ContentUnavailableView("No Resolution Changes", systemImage: "checkmark.circle",
                                       description: Text("Git returned no changes between the automatic merge and this result."))
            } else if let review = model.review {
                HSplitView {
                    if !model.raw, review.fallbackReason == nil {
                        SnapshotFileListView(items: model.files, selection: model.selectedPath, onSelect: model.select)
                            .frame(minWidth: 180, idealWidth: Sizing.inspectionSidebar, maxWidth: 320)
                    }
                    VStack(spacing: 0) {
                        HStack(spacing: Spacing.l) {
                            if !model.raw, let path = model.selectedPath?.display {
                                HStack(spacing: Spacing.s) {
                                    Image(systemName: "doc.text").foregroundStyle(.secondary)
                                    Text(path)
                                        .appFont(.control, .semibold)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                                .frame(minWidth: 0)
                            }
                            Spacer(minLength: Spacing.m)
                            Toggle("Raw Output", isOn: $model.raw).toggleStyle(.checkbox).disabled(review.fallbackReason != nil)
                            Toggle("Wrap", isOn: $model.wrap).toggleStyle(.checkbox)
                            TextField("Find in patch", text: $model.query).textFieldStyle(.roundedBorder)
                                .frame(minWidth: 120, idealWidth: Sizing.inspectionFindWidth, maxWidth: Sizing.inspectionFindWidth)
                                .onSubmit { model.nextMatch() }
                        }
                        .appFont(.caption)
                        .controlSize(.small)
                        .padding(.horizontal, Spacing.l)
                        .padding(.vertical, Spacing.m)
                        if let reason = review.fallbackReason { notice(reason) }
                        Divider()
                        if let document = model.document {
                            SnapshotCodeView(document: document, wrap: model.wrap, query: model.query,
                                             scrollRow: model.scrollRow, scrollToken: model.scrollToken)
                            if let text = document.notice { notice(text) }
                        } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
                    }
                    .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                }
            } else { Spacer() }
            Divider()
            HStack(spacing: Spacing.m) {
                let hunkCount = model.document?.changeRows.count ?? 0
                Button("Previous Hunk", systemImage: "chevron.up") { model.nextChange(-1) }
                    .disabled(hunkCount == 0)
                Button("Next Hunk", systemImage: "chevron.down") { model.nextChange(1) }
                    .disabled(hunkCount == 0)
                if hunkCount > 0 {
                    Text("\(hunkCount) \(hunkCount == 1 ? "hunk" : "hunks")")
                        .appFont(.micro)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                Spacer()
                Button("Copy Complete Output", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(model.review?.text ?? "", forType: .string)
                }.disabled(model.review == nil)
                Button("Save Original Output…") { save() }.disabled(model.review == nil)
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .glassButtonStyle()
            .padding(.horizontal, Spacing.huge)
            .padding(.vertical, Spacing.l)
        }
        .gitInspectionSheetSize()
        .background(Palette.surface)
        .task { model.reload() }.onDisappear { model.cancel() }
        .onChange(of: model.raw) { _, _ in model.render() }
        .alert("Couldn't Save Output", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(saveError ?? "") }
    }

    private var provenance: String {
        switch model.source {
        case .commit: "Git compares a fresh merge of the two parents with the recorded commit. Results depend on the current Git version and merge configuration."
        case .resolutionChanges: "Changes from this worktree’s AUTO_MERGE snapshot to its working files. Refresh to include new edits; the source expires when the operation ends."
        }
    }

    private func notice(_ text: String) -> some View {
        Text(text).appFont(.caption).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading).padding(Spacing.m)
    }

    private func save() {
        guard let data = model.review?.raw else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "merge-resolution.patch"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try data.write(to: url, options: .atomic) } catch { saveError = error.localizedDescription }
    }
}
