import SwiftUI

struct CommitChangesPanel: View {
    let model: DiffViewModel
    let focusFilterToken: Int
    @State private var filter = ""
    @FocusState private var focused: Bool
    let closeWindow: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if let comparison = model.comparison {
                HStack {
                    Text("Changed Files (\(comparison.files.count))").appFont(.body, .bold)
                    Spacer()
                    Text(String(comparison.sha.prefix(8))).font(.caption.monospaced()).foregroundStyle(.secondary)
                }.padding(12)
                if let failure = comparison.failure {
                    Text(failure).padding()
                } else {
                    fileList(comparison)
                }
            } else {
                ProgressView().frame(maxHeight: .infinity)
            }
            Divider()
            TextField("Filter Changed Files", text: $filter)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { focused = false }
                .onExitCommand { closeWindow() }
                .padding(10)
        }
        .onChange(of: focusFilterToken, initial: true) { _, token in
            if token > 0 { focused = true }
        }
    }

    private func fileList(_ comparison: DiffLoader.CommitComparison) -> some View {
        let files = filter.isEmpty ? comparison.files : comparison.files.filter {
            $0.path.localizedCaseInsensitiveContains(filter) || $0.oldPath?.localizedCaseInsensitiveContains(filter) == true
        }
        let selection = Binding<String?>(
            get: { model.source.path },
            set: { path in
                if let path { model.setSource(.commit(sha: comparison.sha, path: path)) }
            }
        )
        return ScrollViewReader { proxy in
            List(files, selection: selection) { file in
                HStack {
                    FileStatusBadge(status: file.status)
                    VStack(alignment: .leading, spacing: 2) {
                        Text((file.path as NSString).lastPathComponent).appFont(.control, .medium)
                        let folder = (file.path as NSString).deletingLastPathComponent
                        if !folder.isEmpty { Text(folder).appFont(.caption).foregroundStyle(.secondary) }
                    }
                    .lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    if file.additions > 0 { Text("+\(file.additions)").foregroundStyle(Palette.addition) }
                    if file.deletions > 0 { Text("−\(file.deletions)").foregroundStyle(Palette.deletion) }
                }
                .appFont(.caption)
                .padding(.vertical, 3)
                .help(file.oldPath.map { "\($0) → \(file.path)" } ?? file.path)
                .tag(file.path)
            }
            .listStyle(.sidebar)
            .overlay { if files.isEmpty { Text("No matching files").foregroundStyle(.secondary) } }
            .onAppear { proxy.scrollTo(model.source.path, anchor: .center) }
        }
    }
}
