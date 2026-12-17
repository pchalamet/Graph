import SwiftUI

extension DiffWindowRequest {
    static func file(repoPath: String, sha: String, path: String) -> Self {
        var request = Self(repoPath: repoPath, source: .commit(sha: sha, path: path))
        request.showsFile = true
        return request
    }
}

/// Keep presentation in the repository scene. The AppKit table can outlive
/// the SwiftUI view that configured it and its environment actions.
@MainActor
struct CommitBrowser {
    let store: RepositoryStore
    var repo: GitRepository { store.repo }

    func preview(_ sha: String, _ path: String, showFile: Bool, showBlame: Bool = false) {
        store.commitPreview = showFile
            ? .file(repoPath: repo.url.path, sha: sha, path: path)
            : DiffWindowRequest(repoPath: repo.url.path, source: .commit(sha: sha, path: path),
                                showBlame: showBlame, showCommitFiles: true)
    }

    struct FileAction {
        let title: String
        var startsGroup = false
        let perform: @MainActor () -> Void
    }

    /// The SwiftUI inspector and AppKit bottom panel share the same actions and ordering.
    func fileActions(at sha: String, for file: CommitFile) -> [FileAction] {
        let path = file.path
        var actions = [FileAction(title: "Open Diff") { preview(sha, path, showFile: false) }]
        if file.status != .deleted {
            actions.append(FileAction(title: "View File at Commit") { preview(sha, path, showFile: true) })
        }
        actions.append(FileAction(title: "Show Blame") { preview(sha, path, showFile: false, showBlame: true) })
        actions.append(FileAction(title: "Copy File Path", startsGroup: true) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(path, forType: .string)
        })
        return actions
    }
}

extension DiffDocument {
    /// A single numbered column, with no change markers or folded lines.
    @concurrent static func filePreview(_ data: Data, path: String, tabWidth: Int, highlight: Bool) async throws -> DiffDocument? {
        guard !BinaryAssetKind.isBinaryData(data), let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = splitLines(text, tabWidth: tabWidth)
        try Task.checkCancellation()
        var syntax: [[SyntaxSpan]]?
        if highlight, lines.count <= DiffLoader.largeFileLineLimit,
           let language = SyntaxLanguage.detect(path: path, firstLine: lines.first) {
            let source = SyntaxSource.lines(text)
            let spans = TreeSitterHighlighter.shared.highlight(lines: source, language: language)
            syntax = SyntaxSource.displaySpans(spans, lines: source, tabWidth: tabWidth)
        }
        try Task.checkCancellation()
        var width = 0
        let rows = lines.enumerated().map { index, text in
            width = max(width, text.utf16.count)
            let cell = DiffCell(number: index + 1, text: text, syntax: syntax?[index])
            return DiffRow(id: index, kind: .unchanged, left: nil, right: cell, block: nil, indexInBlock: 0)
        }
        let layout = DiffLayout(rows: rows, collapsible: [])
        return DiffDocument(sideBySide: layout, unified: layout, blocks: [], additions: 0, deletions: 0,
                            changes: 0, maxLineLength: width, maxLineNumber: rows.count)
    }
}

struct CommitPreviewPane: View {
    let store: RepositoryStore
    let request: DiffWindowRequest

    var body: some View {
        Group {
            if request.showsFile, case .commit(let sha, let path) = request.source {
                SnapshotView(repo: store.repo, sha: sha, path: path, findToken: store.focusDiffFindToken)
                    .id(sha)
            } else {
                DiffContentView(repo: store.repo, source: request.source, findTriggerToken: store.focusDiffFindToken,
                                showBlame: Binding(get: { request.showBlame }, set: { enabled in
                                    guard store.commitPreview == request else { return }
                                    store.commitPreview?.showBlame = enabled
                                }))
            }
        }
        .id(store.id)
        .environment(\.appearance, AppearanceStore.shared.snapshot)
    }
}

struct SnapshotView: View {
    let repo: GitRepository
    let sha: String
    let path: String
    let findToken: Int
    let select: ((String) -> Void)?
    @Environment(\.appearance) private var appearance
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SyntaxSettings.enabledKey) private var highlight = true
    @State private var model: DiffViewModel
    @State private var commit: Commit?
    @State private var blob: BinarySideData?
    @State private var failure: String?
    @State private var showInspector = true
    @State private var showInfo = false
    @State private var focusFilterToken = 0
    @State private var isText = false

    init(repo: GitRepository, sha: String, path: String, findToken: Int = 0, select: ((String) -> Void)? = nil) {
        self.findToken = findToken
        self.repo = repo
        self.sha = sha
        self.path = path
        self.select = select
        _model = State(initialValue: DiffViewModel(repo: repo, source: .commit(sha: sha, path: path)))
    }

    private struct LoadKey: Hashable {
        let path: String
        let tabWidth: Int
        let highlight: Bool
    }

    var body: some View {
        Group {
            if let select {
                window(select: select)
            } else {
                VStack(spacing: 0) {
                    preview
                    if isText {
                        Divider()
                        HStack {
                            Button { model.openFind() } label: { Label("Find", systemImage: "magnifyingglass") }
                            Toggle(isOn: $model.wrapLines) { Label("Wrap Lines", systemImage: "text.alignleft") }
                            Toggle(isOn: $model.showBlame) { Label("Blame", systemImage: "person.text.rectangle") }
                            Spacer()
                            if let blob { Text(blob.formattedSize).foregroundStyle(.secondary) }
                        }
                        .buttonStyle(.borderless).toggleStyle(.button).controlSize(.small)
                        .padding(.horizontal, 12).padding(.vertical, 6)
                    }
                }
                .onChange(of: findToken) { _, _ in if isText { model.openFind() } }
            }
        }
        .task(id: LoadKey(path: path, tabWidth: appearance.codeTabWidth, highlight: highlight)) {
            await load()
        }
    }

    private var preview: some View {
        VStack(spacing: 0) {
            if isText && model.isFindPresented {
                DiffFindBar(model: model)
                Divider()
            }
            if isText && model.showBlame, let error = model.blameError {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary).padding(6)
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Palette.surface)
    }

    private func window(select: @escaping (String) -> Void) -> some View {
        @Bindable var model = model
        return preview
        .frame(minWidth: Sizing.diffWindowMin.width, minHeight: Sizing.diffWindowMin.height)
        .navigationTitle("\((path as NSString).lastPathComponent) (\(sha.prefix(8)))")
        .navigationSubtitle(path + (blob.map { " · " + $0.formattedSize } ?? ""))
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if isText {
                    if model.isLoadingBlame { ProgressView().controlSize(.small) }
                    Toggle(isOn: $model.showBlame) {
                        Label("Blame", systemImage: "person.text.rectangle")
                    }
                    .help("Show Blame Annotations (⌥⌘B)")
                }
                Button { showInfo.toggle() } label: { Label("Info", systemImage: "info.circle") }
                    .help("File and Commit Info (⌘I)")
                    .popover(isPresented: $showInfo, arrowEdge: .bottom) { info }
                Toggle(isOn: $showInspector) { Label("File Tree", systemImage: "sidebar.right") }
                    .help("Show File Tree (⇧⌘B)")
            }
        }
        .inspector(isPresented: $showInspector) {
            SnapshotSidebar(repo: repo, sha: sha, path: path, select: select,
                            focusFilterToken: focusFilterToken, close: { dismiss() })
                .inspectorColumnWidth(min: 260, ideal: 300, max: 440)
        }
        .focusedSceneValue(\.diffWindowActions, DiffWindowCommandActions(
            isFilePreview: true, showCommitFiles: false, currentMode: .unified, setMode: { _ in },
            toggleHistory: { showInspector.toggle() }, toggleInfo: { showInfo.toggle() },
            toggleBlame: { if isText { model.showBlame.toggle() } },
            focusFind: { if isText { model.openFind() } },
            focusFilter: { showInspector = true; focusFilterToken += 1 }
        ))
        .task(id: sha) { commit = try? await repo.commit(sha) }
    }

    private func load() async {
        blob = nil
        failure = nil
        isText = false
        do {
            let result = try await repo.fileBlob(path: path, revision: sha)
            try Task.checkCancellation()
            guard result.exists else { failure = "File unavailable at this commit"; return }
            if let data = result.data,
               let doc = try await DiffDocument.filePreview(data, path: path, tabWidth: appearance.codeTabWidth, highlight: highlight) {
                try Task.checkCancellation()
                model.displayFile(doc, sha: sha, path: path)
                isText = true
            }
            if !Task.isCancelled { blob = result }
        } catch {
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    @ViewBuilder private var content: some View {
        if let failure {
            ContentUnavailableView(failure, systemImage: "exclamationmark.triangle")
        } else if let blob {
            if isText, let doc = model.document {
                if doc.unified.rows.isEmpty {
                    ContentUnavailableView("Empty File", systemImage: "doc")
                } else {
                    DiffRowsView(model: model, document: doc, version: model.resultVersion, isFilePreview: true)
                        .id(doc.id)
                }
            } else if let data = blob.data,
                      BinaryAssetKind.rasterExtensions.contains((path as NSString).pathExtension.lowercased()),
                      let image = NSImage(data: data) {
                Image(nsImage: image).resizable().scaledToFit().padding()
            } else {
                ContentUnavailableView(blob.isTooLargeForPreview ? "File too large to preview" : "Binary file",
                                       systemImage: "doc", description: Text(blob.formattedSize))
            }
        } else {
            ProgressView()
        }
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(path).font(.headline)
            if let blob {
                Text(blob.formattedSize + (isText ? " · \(model.infoB?.lineCount ?? 0) lines" : ""))
                    .foregroundStyle(.secondary)
            }
            Divider()
            Text(sha).font(.caption.monospaced())
            if let commit {
                Text(commit.subject).fontWeight(.medium)
                Text(commit.authorName + " · " + commit.date.graphDateTime).foregroundStyle(.secondary)
            }
        }
        .textSelection(.enabled).padding(16).frame(width: 350)
    }
}

struct SnapshotSidebar: View {
    let repo: GitRepository
    let sha: String
    let path: String?
    let select: (String) -> Void
    let focusFilterToken: Int
    let close: () -> Void
    var backToChanges: (() -> Void)?
    @State private var tree: CommitSnapshot?
    @State private var rows: [CommitFileDisplayRow] = []
    @State private var collapsed = Set<String>()
    @State private var filter = ""
    @State private var failure: String?
    @FocusState private var focused: Bool

    private var visible: [CommitFileDisplayRow] {
        if !filter.isEmpty {
            return rows.filter {
                if case .file(let file, _, _, _) = $0 { return file.path.localizedCaseInsensitiveContains(filter) }
                return false
            }
        }
        return collapsed.isEmpty ? rows : CommitFileDisplayRow.visibleRows(rows, collapsing: collapsed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                if let backToChanges {
                    Button(action: backToChanges) {
                        Label("Changed Files", systemImage: "chevron.left")
                    }
                    .buttonStyle(.borderless)
                    Spacer()
                }
                Label("File Tree", systemImage: "folder").appFont(.body, .bold)
            }
            .padding(12)
            if let failure {
                Text(failure).padding()
            } else if let tree {
                ScrollViewReader { proxy in
                    List(visible, id: \.treePath, selection: selection) { row in
                        switch row {
                        case .folder(let name, let folder, let depth):
                            Button {
                                if !collapsed.insert(folder).inserted { collapsed.remove(folder) }
                            } label: {
                                HStack(spacing: 5) {
                                    Image(systemName: collapsed.contains(folder) ? "chevron.right" : "chevron.down")
                                        .font(.caption2).frame(width: 10)
                                    Label(name, systemImage: "folder.fill")
                                }
                                .foregroundStyle(.secondary).lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).padding(.leading, CGFloat(depth) * 14)
                            .selectionDisabled()
                        case .file(let file, let name, _, let depth):
                            let module = tree.submodules[file.path]
                            Label(filter.isEmpty ? name : file.path,
                                  systemImage: module != nil ? "shippingbox" : (tree.links.contains(file.path) ? "link" : "doc"))
                                .lineLimit(1).truncationMode(.middle)
                                .padding(.leading, filter.isEmpty ? CGFloat(depth) * 14 + 15 : 0)
                                .help(module.map { file.path + " · " + $0 } ?? file.path)
                                .selectionDisabled(module != nil)
                                .tag(file.path)
                        }
                    }
                    .listStyle(.sidebar)
                    .onAppear { if let path { proxy.scrollTo(path, anchor: .center) } }
                    .onChange(of: filter) { _, value in
                        if value.isEmpty, let path { proxy.scrollTo(path, anchor: .center) }
                    }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            TextField("Filter Files", text: $filter)
                .textFieldStyle(.roundedBorder).focused($focused)
                .onExitCommand { close() }.padding(10)
        }
        .onChange(of: focusFilterToken, initial: true) { _, value in if value > 0 { focused = true } }
        .task(id: sha) {
            guard tree == nil else { return }
            do {
                let snapshot = try await repo.snapshot(sha)
                let items = await CommitFileDisplayRow.snapshotRows(for: snapshot)
                guard !Task.isCancelled else { return }
                rows = items
                tree = snapshot
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }

    private var selection: Binding<String?> {
        Binding(get: { path }, set: { next in
            if let next, next != path { select(next) }
        })
    }
}

private extension CommitFileDisplayRow {
    var treePath: String {
        switch self {
        case .folder(_, let path, _): path
        case .file(let file, _, _, _): file.path
        }
    }
}
