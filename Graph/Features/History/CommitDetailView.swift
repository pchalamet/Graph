import SwiftUI
import AppKit

/// Inspector content for the selected commit: author, sha, parents, refs, message and changed files.
struct CommitDetailView: View {
    private var browser: CommitBrowser { CommitBrowser(store: store) }
    @Bindable var store: RepositoryStore
    let commit: Commit
    var accent: Color = Palette.accent
    var bottom = false

    @AppStorage(CommitFilesViewMode.storageKey) private var filesMode = CommitFilesViewMode.tree
    @AppStorage(MarkdownDocument.enabledKey) private var renderMarkdown = true
    @State private var files: [CommitFile] = []
    @State private var loadingFiles = false
    @State private var filesError: String?
    @State private var copied = false
    @State private var hoveredFile: String?

    private var badges: [RefBadge] { RefBadge.make(from: commit.refs, isHead: commit.id == store.headSHA) }
    private var totalAdditions: Int { files.reduce(0) { $0 + $1.additions } }
    private var totalDeletions: Int { files.reduce(0) { $0 + $1.deletions } }

    var body: some View {
        Group {
            if bottom {
                HStack(spacing: 0) {
                    ScrollView { metadata.padding(12) }
                    Divider()
                    if store.showCommitFileTree {
                        snapshot
                    } else {
                        fileSection.padding(12)
                    }
                }
            } else if store.showCommitFileTree {
                snapshot
            } else {
                details
            }
        }
        .background(Color(nsColor: Palette.commitDetailBackground))
        .task(id: commit.id) { await loadFiles() }
    }

    private var snapshot: some View {
        SnapshotSidebar(repo: store.repo, sha: commit.id, path: store.commitPreview?.source.path,
                        select: { browser.preview(commit.id, $0, showFile: true) },
                        focusFilterToken: 0, close: { store.commitPreview = nil },
                        backToChanges: toggleTree)
            .id(commit.id)
    }

    private func toggleTree() {
        store.commitPreview = nil
        store.showCommitFileTree.toggle()
    }

    private var details: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                metadata
                if commit.parents.count == 2 {
                    Button("Review Merge Resolution…", systemImage: "arrow.triangle.merge") {
                        store.presentMergeReview(.commit(commit.id))
                    }.glassButtonStyle()
                }
                Divider()
                    .opacity(0.5)
                    .padding(.horizontal, 2)
                fileSection
            }
            .padding(12)
        }
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            if !badges.isEmpty { refsRow }
            message
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                AvatarView(name: commit.authorName, email: commit.authorEmail, size: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(commit.authorName).appFont(.subtitle, .semibold).lineLimit(1)
                    Text(commit.authorEmail)
                        .appFont(.detail).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                    Text(commit.date.longGraphDate)
                        .appFont(.detail).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button { store.showCommitInspector = false } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary).appFont(.heading)
                }
                .buttonStyle(.plain)
                .help("Close Inspector (⇧⌘B)")
            }

            Divider().opacity(0.5)

            VStack(alignment: .leading, spacing: 8) {
                labeled("Commit") {
                    HStack(spacing: 6) {
                        Text(commit.id)
                            .appFont(.caption, design: .monospaced)
                            .lineLimit(1).truncationMode(.middle)
                            .textSelection(.enabled)
                        Button { copySHA() } label: {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                .appFont(.caption)
                                .foregroundStyle(copied ? Palette.positive : Color.secondary)
                                .frame(width: 16)
                        }
                        .buttonStyle(.plain)
                        .help("Copy SHA (⇧⌘C)")
                    }
                }
                if !commit.parents.isEmpty {
                    labeled(commit.parents.count > 1 ? "Parents" : "Parent") {
                        HStack(spacing: 6) {
                            ForEach(commit.parents, id: \.self) { parent in
                                Button { selectParent(parent) } label: {
                                    Text(String(parent.prefix(8)))
                                        .appFont(.caption, design: .monospaced)
                                        .padding(.horizontal, 7).padding(.vertical, 2)
                                        .background(accent.opacity(0.16), in: Capsule())
                                        .foregroundStyle(accent)
                                }
                                .buttonStyle(.plain)
                                .help("Go to parent")
                            }
                        }
                    }
                }
            }
        }
        .padding(12)
        .glassCard(cornerRadius: Radius.panel)
    }

    private func labeled<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).appFont(.caption, .medium).foregroundStyle(.secondary)
                .frame(width: 52, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }

    private var refsRow: some View {
        FlowLayout(spacing: 6) {
            ForEach(badges) { RefBadgeView(badge: $0, color: accent) }
        }
    }

    // MARK: Message

    private var message: some View {
        VStack(alignment: .leading, spacing: 6) {
            Group {
                if renderMarkdown {
                    MarkdownView(source: commit.subject, inline: true)
                } else {
                    Text(verbatim: commit.subject)
                }
            }
            .appFont(.subtitle, .semibold)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            if !commit.body.isEmpty {
                Group {
                    if renderMarkdown {
                        MarkdownView(source: commit.body)
                    } else {
                        Text(verbatim: commit.body)
                    }
                }
                .appFont(.row)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 2)
    }

    // MARK: Files

    private var fileSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text(files.isEmpty && loadingFiles ? "Changed Files" : "Changed Files (\(files.count))")
                    .appFont(.detail, .semibold).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if !files.isEmpty {
                    HStack(spacing: 6) {
                        Text("+\(totalAdditions)").foregroundStyle(Palette.addition)
                        Text("−\(totalDeletions)").foregroundStyle(Palette.deletion)
                    }
                    .appFont(.detail, .medium, design: .monospaced)
                }
                Button {
                    filesMode = filesMode == .tree ? .list : .tree
                } label: {
                    Label(filesMode.toggleTitle, systemImage: filesMode.symbol)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("commit-files-mode")
                .help(filesMode.toggleTitle)
                Button(action: toggleTree) {
                    Label("Show All Files at Commit", systemImage: "folder")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .accessibilityIdentifier("commit-file-tree")
                .help("Show All Files at Commit")
            }
            .padding(.horizontal, 2)

            if bottom {
                ScrollView { fileRows }
            } else {
                fileRows
            }
        }
    }

    @ViewBuilder private var fileRows: some View {
        if loadingFiles && files.isEmpty {
            HStack { ProgressView().controlSize(.small); Text("Loading files…").foregroundStyle(.secondary) }
                .appFont(.control).padding(8)
        } else if let filesError {
            Label(filesError, systemImage: "exclamationmark.triangle").appFont(.control).foregroundStyle(.secondary)
        } else if files.isEmpty {
            Text("No file changes").appFont(.control).foregroundStyle(.secondary).padding(8)
        } else if filesMode == .tree {
            ChangedFilesTree(files: files) { file in fileRow(file, showDirectory: false) }
                .id(commit.id)
        } else {
            LazyVStack(spacing: 1) {
                ForEach(files) { file in fileRow(file, showDirectory: true) }
            }
        }
    }

    private func fileRow(_ file: CommitFile, showDirectory: Bool) -> some View {
        let name = (file.path as NSString).lastPathComponent
        let dir = (file.path as NSString).deletingLastPathComponent
        let selected = store.commitPreview?.source.path == file.path
        let background = selected ? Color.accentColor.opacity(0.16) : Color.primary.opacity(hoveredFile == file.id ? 0.07 : 0)
        return Button {
            browser.preview(commit.id, file.path, showFile: false)
        } label: {
            HStack(spacing: 8) {
                FileStatusBadge(status: file.status)
                VStack(alignment: .leading, spacing: 0) {
                    Text(name).appFont(.row, .medium).lineLimit(1).truncationMode(.middle)
                    if showDirectory && !dir.isEmpty {
                        Text(dir).appFont(.label).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }
                }
                Spacer(minLength: 4)
                if file.additions > 0 || file.deletions > 0 {
                    HStack(spacing: 4) {
                        if file.additions > 0 { Text("+\(file.additions)").foregroundStyle(Palette.addition) }
                        if file.deletions > 0 { Text("−\(file.deletions)").foregroundStyle(Palette.deletion) }
                    }
                    .appFont(.caption, .medium, design: .monospaced)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 5)
            .background(background,
                        in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("commit-diff:\(file.path)")
        .onHover { hoveredFile = $0 ? file.id : (hoveredFile == file.id ? nil : hoveredFile) }
        .help(file.oldPath.map { "\($0) → \(file.path)" } ?? file.path)
        .contextMenu {
            ForEach(browser.fileActions(at: commit.id, for: file), id: \.title) { action in
                if action.startsGroup { Divider() }
                Button(action.title, action: action.perform)
            }
        }
    }

    // MARK: Actions

    private func loadFiles() async {
        let sha = commit.id
        if let cached = store.cachedCommitFiles(for: sha) {
            files = cached
            filesError = nil
            loadingFiles = false
            return
        }
        files = []
        filesError = nil
        loadingFiles = true
        // A cancelled load must leave the state alone: it already belongs to the next commit's load.
        do {
            let result = try await store.loadCommitFiles(for: sha)
            guard !Task.isCancelled, sha == commit.id else { return }
            files = result
        } catch {
            guard !Task.isCancelled else { return }
            filesError = error.localizedDescription
        }
        loadingFiles = false
    }

    private func copySHA() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(commit.id, forType: .string)
        withAnimation { copied = true }
        Task {
            try? await Task.sleep(for: .seconds(1.4))
            withAnimation { copied = false }
        }
    }

    private func selectParent(_ sha: String) {
        if store.commits.contains(where: { $0.id == sha }) {
            store.selectedCommitID = sha
        } else {
            store.info("Parent \(sha.prefix(8)) is outside the loaded history")
        }
    }
}

/// Wrapping layout for badges and action clusters. Centers items vertically within each row;
/// when `balanced` is true, multi-row wraps distribute items evenly across the minimum line count.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var balanced: Bool = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let result = arrange(subviews, width: bounds.width)
        for (i, origin) in result.origins.enumerated() {
            subviews[i].place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y), proposal: .unspecified)
        }
    }

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (size: CGSize, origins: [CGPoint]) {
        arrange(sizes: subviews.map { $0.sizeThatFits(.unspecified) }, width: width)
    }

    func arrange(sizes: [CGSize], width: CGFloat) -> (size: CGSize, origins: [CGPoint]) {
        guard !sizes.isEmpty else { return (.zero, []) }

        let rows = layoutRows(for: sizes, width: width)
        var origins = Array(repeating: CGPoint.zero, count: sizes.count)
        var y: CGFloat = 0, maxX: CGFloat = 0

        for (rowIndex, range) in rows.enumerated() {
            if rowIndex > 0 { y += spacing }
            let rowHeight = range.reduce(CGFloat.zero) { max($0, sizes[$1].height) }
            var x: CGFloat = 0
            for i in range {
                let s = sizes[i]
                origins[i] = CGPoint(x: x, y: y + (rowHeight - s.height) / 2)
                x += s.width + spacing
            }
            maxX = max(maxX, x - spacing)
            y += rowHeight
        }
        return (CGSize(width: maxX, height: y), origins)
    }

    private func layoutRows(for sizes: [CGSize], width: CGFloat) -> [Range<Int>] {
        let greedy = greedyRows(for: sizes, width: width)
        guard balanced, greedy.count > 1, sizes.count > 2, sizes.count <= 16 else { return greedy }
        return balancedRows(for: sizes, lineCount: greedy.count, width: width) ?? greedy
    }

    private func greedyRows(for sizes: [CGSize], width: CGFloat) -> [Range<Int>] {
        var rows: [Range<Int>] = []
        var start = 0
        var rowWidth: CGFloat = 0
        for (i, s) in sizes.enumerated() {
            let nextWidth = rowWidth == 0 ? s.width : rowWidth + spacing + s.width
            if i > start, nextWidth > width {
                rows.append(start..<i)
                start = i
                rowWidth = s.width
            } else {
                rowWidth = nextWidth
            }
        }
        rows.append(start..<sizes.count)
        return rows
    }

    /// Finds a `lineCount`-row partition of `sizes` whose row widths fit within `width` and whose item counts
    /// are non-increasing, minimizing the widest row (and breaking ties by smallest width spread).
    private func balancedRows(for sizes: [CGSize], lineCount: Int, width: CGFloat) -> [Range<Int>]? {
        var bestRows: [Range<Int>]?
        var bestScore: (maxWidth: CGFloat, spread: CGFloat) = (.infinity, .infinity)
        var current: [Range<Int>] = []
        current.reserveCapacity(lineCount)

        func rowWidth(_ range: Range<Int>) -> CGFloat {
            var total: CGFloat = 0
            for i in range {
                if i > range.lowerBound { total += spacing }
                total += sizes[i].width
            }
            return total
        }

        func search(start: Int, remainingLines: Int, maxItems: Int, curMax: CGFloat, curMin: CGFloat) {
            let remainingItems = sizes.count - start
            if remainingLines == 1 {
                guard remainingItems >= 1, remainingItems <= maxItems else { return }
                let range = start..<sizes.count
                let w = rowWidth(range)
                guard remainingItems == 1 || w <= width else { return }
                let hi = max(curMax, w), lo = min(curMin, w)
                let score = (hi, hi - lo)
                if score.0 < bestScore.maxWidth - 0.5 ||
                    (abs(score.0 - bestScore.maxWidth) <= 0.5 && score.1 < bestScore.spread - 0.5) {
                    bestScore = score
                    bestRows = current + [range]
                }
                return
            }

            let minItems = max(1, (remainingItems + remainingLines - 1) / remainingLines)
            let upper = min(maxItems, remainingItems - (remainingLines - 1))
            guard minItems <= upper else { return }

            for count in minItems...upper {
                let end = start + count
                let range = start..<end
                let w = rowWidth(range)
                if count > 1, w > width { break }
                current.append(range)
                search(start: end, remainingLines: remainingLines - 1, maxItems: count,
                       curMax: max(curMax, w), curMin: min(curMin, w))
                current.removeLast()
            }
        }

        search(start: 0, remainingLines: lineCount, maxItems: sizes.count, curMax: 0, curMin: .infinity)
        return bestRows
    }
}

private struct ChangedFilesTree<Row: View>: View {
    let files: [CommitFile]
    let fileRow: (CommitFile) -> Row
    @State private var rows: [CommitFileDisplayRow] = []
    @State private var collapsed = Set<String>()

    private var visibleRows: [CommitFileDisplayRow] {
        collapsed.isEmpty ? rows : CommitFileDisplayRow.visibleRows(rows, collapsing: collapsed)
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 1) {
            ForEach(visibleRows, id: \.rowID) { row in
                switch row {
                case .folder(let name, let path, let depth):
                    Button {
                        if !collapsed.insert(path).inserted { collapsed.remove(path) }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: collapsed.contains(path) ? "chevron.right" : "chevron.down")
                                .font(.caption2).frame(width: 10)
                            Label(name, systemImage: "folder.fill")
                                .appFont(.control, .medium).lineLimit(1).truncationMode(.middle)
                        }
                        .foregroundStyle(.secondary)
                        .padding(.leading, CGFloat(depth) * 14 + 4)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help(path)
                    .accessibilityIdentifier("commit-folder:\(path)")
                    .accessibilityValue(collapsed.contains(path) ? "Collapsed" : "Expanded")
                case .file(let file, _, _, let depth):
                    fileRow(file).padding(.leading, CGFloat(depth) * 14)
                }
            }
        }
        .task(id: files) {
            let result = await CommitFileDisplayRow.treeRows(for: files)
            guard !Task.isCancelled else { return }
            rows = result
        }
    }
}
