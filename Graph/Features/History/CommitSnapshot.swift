import SwiftUI
import AppKit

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
        if showFile {
            store.commitPreview = .file(repoPath: repo.url.path, sha: sha, path: path)
            return
        }

        let source = DiffSource.commit(sha: sha, path: path)
        if let model = store.commitDiff {
            model.setSource(source)
            if model.showBlame != showBlame { model.showBlame = showBlame }
        } else {
            let model = DiffViewModel(repo: repo, source: source, comparison: comparison(for: sha), showBlame: showBlame)
            store.commitDiff = model
            model.start()
        }
        store.commitPreview = DiffWindowRequest(repoPath: repo.url.path, source: source,
                                                showBlame: showBlame, showCommitFiles: true)
    }

    private func comparison(for sha: String) -> DiffLoader.CommitComparison? {
        guard let commit = store.selectedCommit, commit.id == sha,
              let files = store.cachedCommitFiles(for: sha) else { return nil }
        return .init(sha: sha, parent: commit.parents.first.map(DiffRevision.commit) ?? .empty,
                     files: files, failure: nil)
    }

    struct FileAction {
        let title: String
        var startsGroup = false
        let perform: @MainActor () -> Void
    }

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
    @concurrent static func filePreview(
        _ data: Data, path: String, tabWidth: Int, highlight: Bool,
        preview: (@MainActor (DiffDocument) -> Void)? = nil
    ) async throws -> DiffDocument? {
        guard !BinaryAssetKind.isBinaryData(data), let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = splitLines(text, tabWidth: tabWidth)
        try Task.checkCancellation()
        guard highlight, lines.count <= SyntaxLimits.maxLines, text.utf16.count <= SyntaxLimits.maxUTF16,
              let language = SyntaxLanguage.detect(path: path, firstLine: lines.first) else {
            return fileDocument(lines, syntax: nil)
        }
        let source = text.utf8.contains(9) ? SyntaxSource.lines(text) : lines
        let key = SyntaxCache.key(lines: source, language: language)
        let spans: [[SyntaxSpan]]?
        if let cached = SyntaxCache.shared.entry(for: key) {
            spans = cached.spans
        } else {
            // Let the user read and scroll while Tree-sitter works, as in the diff viewer.
            let plain = preview == nil ? nil : fileDocument(lines, syntax: nil)
            if let plain, let preview { await preview(plain) }
            try Task.checkCancellation()
            spans = TreeSitterHighlighter.shared.highlight(lines: source, language: language)
            try Task.checkCancellation()
            SyntaxCache.shared.store(spans, for: key)
            if spans == nil, let plain { return plain }
        }
        return fileDocument(lines, syntax: SyntaxSource.displaySpans(spans, lines: source, tabWidth: tabWidth))
    }

    private static func fileDocument(_ lines: [String], syntax: [[SyntaxSpan]]?) -> DiffDocument {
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
    var body: some View {
        Group {
            if let request = store.commitPreview {
                if request.showsFile, case .commit(let sha, let path) = request.source {
                    SnapshotView(repo: store.repo, sha: sha, path: path, findToken: store.focusDiffFindToken)
                        .id(sha)
                } else if let model = store.commitDiff {
                    DiffBody(model: model, embedded: true, loadsOnAppear: false)
                        .onChange(of: store.focusDiffFindToken) { _, _ in model.openFind() }
                        .onChange(of: model.showBlame) { _, enabled in
                            guard store.commitDiff === model, store.commitPreview?.showBlame != enabled else { return }
                            store.commitPreview?.showBlame = enabled
                        }
                }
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
    @AppStorage(MarkdownDocument.enabledKey) private var renderMarkdown = true
    @State private var showSource = false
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

    private var canRender: Bool {
        renderMarkdown && isText && SyntaxLanguage.detect(path: path) == .markdown
            && (blob?.data?.count ?? 0) <= MarkdownDocument.maxBytes
    }

    private var rendered: Bool {
        canRender && !showSource && !model.showBlame && !model.isFindPresented
    }

    @ViewBuilder private var markdownToggle: some View {
        if canRender {
            Button {
                if rendered {
                    showSource = true
                } else {
                    model.closeFind()
                    model.showBlame = false
                    showSource = false
                }
            } label: {
                Label(rendered ? "Show Source" : "Render Markdown",
                      systemImage: rendered ? "chevron.left.forwardslash.chevron.right" : "eye")
            }
            .help(rendered ? "Show Source" : "Render Markdown")
        }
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
                            markdownToggle.labelStyle(.iconOnly)
                            Button { model.openFind() } label: { Label("Find", systemImage: "magnifyingglass") }
                            Toggle(isOn: $model.wrapLines) { Label("Wrap Lines", systemImage: "text.alignleft") }.disabled(rendered)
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
                    markdownToggle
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
            guard let data = result.data else { blob = result; return }
            var earlyID: UUID?
            let document = try await DiffDocument.filePreview(
                data, path: path, tabWidth: appearance.codeTabWidth, highlight: highlight
            ) { plain in
                guard !Task.isCancelled else { return }
                model.displayFile(plain, sha: sha, path: path)
                earlyID = plain.id
                isText = true
                blob = result
            }
            try Task.checkCancellation()
            if let document, let earlyID {
                model.applyFileSyntax(document, replacing: earlyID)
            } else {
                if let document {
                    model.displayFile(document, sha: sha, path: path)
                    isText = true
                }
                blob = result
            }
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
                } else if rendered, let data = blob.data, let source = String(data: data, encoding: .utf8) {
                    ScrollView {
                        MarkdownView(source: source)
                            .appFont(.body)
                            .frame(maxWidth: 820, alignment: .leading)
                            .padding(20)
                            .frame(maxWidth: .infinity)
                    }
                    .id(model.source)
                } else {
                    DiffRowsView(model: model, document: doc, version: model.resultVersion, isFilePreview: true)
                        .id(model.source)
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
    @State private var tree: SnapshotTree?
    @State private var filter = ""
    @State private var failure: String?
    @FocusState private var focused: Bool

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
                SnapshotTable(tree: tree, filter: filter, path: path, select: select)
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
            guard tree?.sha != sha else { return }
            tree = nil
            failure = nil
            do {
                let snapshot = try await repo.snapshot(sha)
                let items = await CommitFileDisplayRow.treeRows(for: snapshot.files)
                guard !Task.isCancelled else { return }
                tree = SnapshotTree(sha: sha, snapshot: snapshot, rows: items)
            } catch {
                if !Task.isCancelled { failure = error.localizedDescription }
            }
        }
    }
}

/// Keep a stable identity across preview and filter changes without comparing every file.
final class SnapshotTree: Sendable {
    let sha: String
    let snapshot: CommitSnapshot
    let rows: [CommitFileDisplayRow]

    init(sha: String, snapshot: CommitSnapshot, rows: [CommitFileDisplayRow]) {
        self.sha = sha
        self.snapshot = snapshot
        self.rows = rows
    }

    @concurrent func visibleRows(filter: String, collapsed: Set<String>) async -> [CommitFileDisplayRow] {
        if filter.isEmpty {
            return collapsed.isEmpty ? rows : CommitFileDisplayRow.visibleRows(rows, collapsing: collapsed)
        }
        var matches: [CommitFileDisplayRow] = []
        for row in rows {
            if Task.isCancelled { return [] }
            if case .file(let file, _, _, _) = row, file.path.localizedCaseInsensitiveContains(filter) {
                matches.append(row)
            }
        }
        return matches
    }
}

/// SwiftUI's sidebar List recursively diffs the entire snapshot on the main thread.
/// The snapshot is already flattened. A fixed-height table only asks for visible cells.
struct SnapshotTable: NSViewRepresentable {
    let tree: SnapshotTree
    let filter: String
    let path: String?
    let select: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        let table = NSTableView()
        table.style = .inset
        table.headerView = nil
        table.backgroundColor = .clear
        table.rowHeight = 24
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.setAccessibilityLabel("File Tree")
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("snapshot"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        scroll.documentView = table
        table.sizeLastColumnToFit()
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        context.coordinator.apply(self, to: table)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private var parent: SnapshotTable?
        private var rows: [CommitFileDisplayRow] = []
        private var collapsed = Set<String>()
        private var filtering = false
        private var updating = false
        private var pending: Task<Void, Never>?

        deinit { pending?.cancel() }

        func apply(_ value: SnapshotTable, to table: NSTableView) {
            let previous = parent
            parent = value
            if previous?.tree !== value.tree {
                collapsed.removeAll()
                reload(table)
            } else if previous?.filter != value.filter {
                reload(table)
            } else if previous?.path != value.path {
                restoreSelection(table)
            }
        }

        private func reload(_ table: NSTableView) {
            guard let parent else { return }
            pending?.cancel()
            if parent.filter.isEmpty && collapsed.isEmpty {
                display(parent.tree.rows, in: table)
                return
            }
            pending = Task { [weak self, weak table, collapsed] in
                let visible = await parent.tree.visibleRows(filter: parent.filter, collapsed: collapsed)
                guard !Task.isCancelled, let table else { return }
                self?.display(visible, in: table)
            }
        }

        private func display(_ visible: [CommitFileDisplayRow], in table: NSTableView) {
            updating = true
            rows = visible
            filtering = parent?.filter.isEmpty == false
            table.reloadData()
            updating = false
            restoreSelection(table)
        }

        private func restoreSelection(_ table: NSTableView) {
            updating = true
            defer { updating = false }
            guard let path = parent?.path, let index = rows.firstIndex(where: {
                if case .file(let file, _, _, _) = $0 { return file.path == path }
                return false
            }) else {
                table.deselectAll(nil)
                return
            }
            table.selectRowIndexes(IndexSet(integer: index), byExtendingSelection: false)
            table.scrollRowToVisible(index)
        }

        func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
            guard rows.indices.contains(row), case .file(let file, _, _, _) = rows[row] else { return false }
            return parent?.tree.snapshot.submodules[file.path] == nil
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table = notification.object as? NSTableView, let parent,
                  rows.indices.contains(table.selectedRow),
                  case .file(let file, _, _, _) = rows[table.selectedRow],
                  parent.tree.snapshot.submodules[file.path] == nil, file.path != parent.path else { return }
            parent.select(file.path)
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard rows.indices.contains(row), let snapshot = parent?.tree.snapshot else { return nil }
            let cell = tableView.makeView(withIdentifier: SnapshotCell.reuseID, owner: nil) as? SnapshotCell ?? SnapshotCell()
            switch rows[row] {
            case .folder(let name, let path, let depth):
                cell.configure(name, symbol: "folder.fill", depth: depth, help: path, collapsed: collapsed.contains(path))
                cell.toggle = { [weak self, weak tableView] in
                    guard let self, let tableView else { return }
                    if !self.collapsed.insert(path).inserted { self.collapsed.remove(path) }
                    self.reload(tableView)
                }
            case .file(let file, let name, _, let depth):
                let module = snapshot.submodules[file.path]
                let symbol = module != nil ? "shippingbox" : (snapshot.links.contains(file.path) ? "link" : "doc")
                cell.configure(filtering ? file.path : name, symbol: symbol, depth: filtering ? 0 : depth,
                               help: module.map { file.path + " · " + $0 } ?? file.path)
            }
            return cell
        }
    }
}

final class SnapshotCell: NSTableCellView {
    static let reuseID = NSUserInterfaceItemIdentifier("SnapshotCell")
    private let disclosure = NSButton()
    private let icon = NSImageView()
    private let label = NSTextField(labelWithString: "")
    private var indent: CGFloat = 0
    var toggle: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        identifier = Self.reuseID
        label.lineBreakMode = .byTruncatingMiddle
        label.maximumNumberOfLines = 1
        addSubview(icon)
        addSubview(label)
        textField = label
        imageView = icon
        disclosure.isBordered = false
        disclosure.imagePosition = .imageLeft
        disclosure.alignment = .left
        disclosure.title = ""
        disclosure.target = self
        disclosure.action = #selector(toggleFolder)
        addSubview(disclosure)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func toggleFolder() { toggle?() }

    func configure(_ name: String, symbol: String, depth: Int, help: String, collapsed: Bool? = nil) {
        toggle = nil
        indent = CGFloat(depth) * 14
        label.stringValue = name
        label.textColor = collapsed == nil ? .labelColor : .secondaryLabelColor
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.contentTintColor = collapsed == nil ? .secondaryLabelColor : .controlAccentColor
        toolTip = help
        disclosure.isHidden = collapsed == nil
        if let collapsed {
            disclosure.image = NSImage(systemSymbolName: collapsed ? "chevron.right" : "chevron.down", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 10, weight: .medium))
            disclosure.setAccessibilityLabel((collapsed ? "Expand " : "Collapse ") + name)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let x = min(indent, max(0, bounds.width - 90))
        icon.frame = CGRect(x: x + 17, y: bounds.midY - 8, width: 16, height: 16)
        label.frame = CGRect(x: x + 39, y: bounds.midY - 9, width: max(0, bounds.width - x - 43), height: 18)
        disclosure.frame = CGRect(x: x, y: 0, width: max(0, bounds.width - x), height: bounds.height)
    }
}
