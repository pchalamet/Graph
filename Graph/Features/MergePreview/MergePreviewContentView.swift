import SwiftUI

struct MergePreviewContentView: View {
    @Bindable var model: MergePreviewViewModel
    let openDiff: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Spacing.m) {
                if let path = model.selectedPath?.display {
                    Image(systemName: "doc.text")
                        .foregroundStyle(.secondary)
                    Text(path)
                        .appFont(.control, .semibold).lineLimit(1).truncationMode(.middle)
                } else {
                    Text("Select a file")
                        .appFont(.control, .medium).foregroundStyle(.secondary)
                }
                Spacer(minLength: Spacing.m)
                if model.file != nil {
                    HStack(spacing: Spacing.l) {
                        Toggle("Base", isOn: $model.showBase).toggleStyle(.checkbox).disabled(model.file?.base == nil)
                        Toggle("Wrap", isOn: $model.wrap).toggleStyle(.checkbox)
                    }
                    TextField("Find in snapshot", text: $model.query).textFieldStyle(.roundedBorder)
                        .frame(minWidth: 120, idealWidth: Sizing.inspectionFindWidth, maxWidth: Sizing.inspectionFindWidth)
                        .onSubmit { model.nextMatch() }
                }
            }
            .appFont(.caption)
            .controlSize(.small)
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
            Divider()
            if model.isLoadingFile {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = model.fileError {
                ContentUnavailableView("Snapshot Unavailable", systemImage: "exclamationmark.triangle",
                                       description: Text(error))
            } else if let document = model.document {
                SnapshotCodeView(document: document, wrap: model.wrap, query: model.query,
                                 scrollRow: model.scrollRow, scrollToken: model.scrollToken)
                if let notice = document.notice {
                    Text(notice).appFont(.caption).foregroundStyle(.secondary).padding(Spacing.m)
                }
            } else if let file = model.file {
                MergePreviewAssetsView(file: file).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("Choose a Changed File", systemImage: "doc.text.magnifyingglass")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack(spacing: Spacing.m) {
                let changeCount = model.document?.changeRows.count ?? 0
                Button("Previous", systemImage: "chevron.up") { model.nextChange(-1) }
                    .disabled(changeCount == 0)
                Button("Next", systemImage: "chevron.down") { model.nextChange(1) }
                    .disabled(changeCount == 0)
                if changeCount > 0 {
                    Text("\(changeCount) \(changeCount == 1 ? "change" : "changes")")
                        .appFont(.micro)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                if let file = model.file, file.ours.mode != file.result.mode {
                    Text("\(modeLabel(file.ours.mode)) → \(modeLabel(file.result.mode))")
                        .appFont(.micro).foregroundStyle(.secondary).lineLimit(1)
                        .help("Mode \(file.ours.mode) → \(file.result.mode)")
                }
                Spacer()
                Button("Copy Result", systemImage: "doc.on.doc") {
                    guard let text = model.file?.result.text else { return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }.disabled(model.file?.result.text == nil)
                Button("Open Full Diff…", action: openDiff).disabled(!canOpenDiff)
            }
            .glassButtonStyle()
            .controlSize(.small)
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
            .background(Color.primary.opacity(0.02))
        }
    }

    private var canOpenDiff: Bool {
        guard let file = model.file else { return false }
        return ![file.ours.mode, file.result.mode].contains("160000")
            && ![file.ours.mode, file.result.mode].contains("040000")
    }

    private func modeLabel(_ mode: String) -> String {
        switch mode {
        case "100644": "Regular file"
        case "100755": "Executable"
        case "120000": "Symbolic link"
        case "160000": "Submodule"
        case "040000": "Directory"
        case "000000": "Missing"
        default: mode
        }
    }
}
