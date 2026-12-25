import SwiftUI

/// Standalone multi-file comparison window (`openWindow(id: "compare", value: CompareRequest)`).
struct CompareWindow: View {
    @Environment(\.dismiss) private var dismiss
    let request: CompareRequest
    @State private var model: CompareViewModel
    @State private var findToken = 0
    @State private var isFindPresented = false
    @FocusState private var filterFocused: Bool

    init(request: CompareRequest) {
        self.request = request
        _model = State(initialValue: CompareViewModel(request: request))
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
            contentSplit
        }
        .frame(minWidth: Sizing.diffWindowMin.width, minHeight: Sizing.diffWindowMin.height)
        .background(Palette.surface)
        .navigationTitle(model.windowTitle)
        .navigationSubtitle(subtitle)
        .task { model.reload() }
        .onDisappear { model.cancel() }
        .onChange(of: request) { _, next in model.apply(request: next) }
        .onChange(of: model.selectedPath) { _, _ in isFindPresented = false }
        .escapeToClose {
            if isFindPresented {
                isFindPresented = false
            } else {
                dismiss()
            }
        }
        .background {
            Button("") { findToken &+= 1 }
                .keyboardShortcut("f", modifiers: .command)
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
            Button("") { filterFocused = true }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        }
    }

    private var subtitle: String {
        if model.isLoading { return "Loading…" }
        if model.files.isEmpty { return "No differences" }
        return "\(model.files.count) file\(model.files.count == 1 ? "" : "s") · +\(model.totalAdditions) −\(model.totalDeletions)"
    }

    // MARK: Header

    private var headerBar: some View {
        HStack(spacing: Spacing.l) {
            HStack(spacing: Spacing.s) {
                refPill(marker: "A", label: model.baseLabel, accent: false)
                Button { model.swapSides() } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .appFont(.caption, .semibold)
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 22)
                }
                .buttonStyle(.plain)
                .glassCapsule()
                .disabled(!model.canSwap || model.isLoading)
                .pointingHandCursor(model.canSwap && !model.isLoading)
                .help("Swap A and B")
                refPill(marker: "B", label: model.targetLabel, accent: true)
            }

            if !model.isComparingWorkingTree {
                Picker("Mode", selection: Binding(get: { model.mode }, set: { model.setMode($0) })) {
                    ForEach(CompareMode.allCases) { m in
                        Text(m.shortTitle).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .pointingHandCursor()
                .help("Direct compares snapshots A and B (A..B). Merge Base shows changes on B since its common ancestor with A (A...B).")
            }

            if model.noMergeBaseNotice {
                Label("No common ancestor — showing direct diff", systemImage: "info.circle")
                    .appFont(.micro)
                    .foregroundStyle(Palette.warning)
            }

            Spacer(minLength: Spacing.m)

            if model.isLoading {
                ProgressView().controlSize(.small)
            } else {
                HStack(spacing: Spacing.m) {
                    if !model.commits.isEmpty {
                        Text("\(model.commits.count) commit\(model.commits.count == 1 ? "" : "s")")
                            .appFont(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Text("\(model.files.count) file\(model.files.count == 1 ? "" : "s")")
                        .appFont(.caption, .medium)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 4) {
                        Text("+\(model.totalAdditions)").foregroundStyle(Palette.addition)
                        Text("−\(model.totalDeletions)").foregroundStyle(Palette.deletion)
                    }
                    .appFont(.caption, .medium, design: .monospaced)
                }
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.m)
        .background(Palette.surface)
    }

    private func refPill(marker: String, label: String, accent: Bool) -> some View {
        HStack(spacing: Spacing.s) {
            SideMarker(label: marker, active: true, color: accent ? Palette.accent : .secondary)
            Text(label)
                .appFont(.control, .semibold, design: .monospaced)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, Spacing.xs + 1)
        .glassCapsule()
    }

    // MARK: Split

    @ViewBuilder
    private var contentSplit: some View {
        if let err = model.errorMessage {
            ContentUnavailableView("Couldn't Compare", systemImage: "exclamationmark.triangle", description: Text(err))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if !model.isLoading && model.files.isEmpty {
            ContentUnavailableView("No Differences", systemImage: "equal.circle",
                                   description: Text("\(model.baseLabel) and \(model.targetLabel) have identical file contents."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            HSplitView {
                fileListPane
                    .frame(minWidth: 240, idealWidth: 300, maxWidth: 460)
                diffPane
                    .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var fileListPane: some View {
        let rows = CompareFileRow.build(from: model.filteredFiles, tree: model.showTree)
        return VStack(spacing: 0) {
            HStack(spacing: Spacing.s) {
                HStack(spacing: Spacing.xs) {
                    Image(systemName: "line.3.horizontal.decrease").appFont(.caption).foregroundStyle(.secondary)
                    TextField("Filter files…", text: $model.filterText)
                        .textFieldStyle(.plain)
                        .appFont(.control)
                        .focused($filterFocused)
                        .onKeyPress(.escape) {
                            guard !model.filterText.isEmpty else { return .ignored }
                            model.filterText = ""
                            return .handled
                        }
                    if !model.filterText.isEmpty {
                        Button { model.filterText = "" } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                    }
                }
                .padding(.horizontal, Spacing.m)
                .padding(.vertical, 4)
                .glassCapsule()

                Button { model.showTree.toggle() } label: {
                    Image(systemName: model.showTree ? "list.bullet.indent" : "list.bullet")
                        .appFont(.control)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .pointingHandCursor()
                .help(model.showTree ? "Switch to Flat List" : "Switch to Tree View")
            }
            .padding(Spacing.m)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(rows) { row in
                        switch row {
                        case .folder(let name, _, let depth):
                            HStack(spacing: Spacing.s) {
                                Image(systemName: "folder")
                                    .appFont(.caption)
                                    .foregroundStyle(.secondary)
                                Text(name)
                                    .appFont(.caption, .medium)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            .padding(.leading, CGFloat(depth) * 14 + Spacing.m)
                            .padding(.trailing, Spacing.m)
                            .frame(height: 24, alignment: .leading)

                        case .file(let file, let name, let dir, let depth):
                            CompareFileRowView(
                                file: file,
                                name: name,
                                directory: model.showTree ? "" : dir,
                                depth: depth,
                                isSelected: model.selectedPath == file.path
                            ) {
                                model.selectedPath = file.path
                            }
                        }
                    }
                }
                .padding(.vertical, Spacing.xs)
                .padding(.horizontal, Spacing.xs)
            }
        }
        .background(.regularMaterial)
    }

    @ViewBuilder
    private var diffPane: some View {
        if let source = model.activeDiffSource, let file = model.selectedFile {
            DiffContentView(
                repo: model.repo,
                source: source,
                refreshToken: "\(model.resolvedBaseRef)|\(model.targetRef)|\(file.path)",
                findTriggerToken: findToken,
                isFindPresented: $isFindPresented
            )
            .id("\(model.resolvedBaseRef)|\(model.targetRef)|\(file.path)")
        } else if model.isLoading {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("Select a File", systemImage: "doc.text.magnifyingglass",
                                   description: Text("Choose a changed file on the left to inspect its diff."))
        }
    }
}

private struct CompareFileRowView: View {
    let file: CommitFile
    let name: String
    let directory: String
    let depth: Int
    let isSelected: Bool
    let onSelect: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: Spacing.s) {
                FileStatusBadge(status: file.status)
                VStack(alignment: .leading, spacing: 0) {
                    Text(name)
                        .appFont(.row, isSelected ? .semibold : .regular)
                        .foregroundStyle(isSelected ? Palette.onFill : .primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !directory.isEmpty {
                        Text(directory)
                            .appFont(.micro)
                            .foregroundStyle(isSelected ? Palette.onFill.opacity(0.8) : .secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                    }
                }
                Spacer(minLength: 4)
                if file.additions > 0 || file.deletions > 0 {
                    HStack(spacing: 4) {
                        if file.additions > 0 {
                            Text("+\(file.additions)")
                                .foregroundStyle(isSelected ? Palette.onFill : Palette.addition)
                        }
                        if file.deletions > 0 {
                            Text("−\(file.deletions)")
                                .foregroundStyle(isSelected ? Palette.onFill : Palette.deletion)
                        }
                    }
                    .appFont(.label, .medium, design: .monospaced)
                }
            }
            .padding(.leading, CGFloat(depth) * 14 + Spacing.m)
            .padding(.trailing, Spacing.m)
            .padding(.vertical, 5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                isSelected ? Palette.accent : (hovering ? Color.primary.opacity(0.06) : Color.clear),
                in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(file.oldPath.map { "\($0) → \(file.path)" } ?? file.path)
    }
}
