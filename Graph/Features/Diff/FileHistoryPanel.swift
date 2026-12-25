import SwiftUI

/// "History of <file>" panel: pick which revision is shown in pane A / B.
struct FileHistoryPanel: View {
    let model: DiffViewModel
    var focusFilterToken: Int = 0
    @State private var commits: [Commit] = []
    @State private var loading = false
    @State private var error: String?
    @State private var filter = ""
    @FocusState private var filterFocused: Bool

    private var path: String { model.sideB.path }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                Text("History of \((path as NSString).lastPathComponent)")
                    .appFont(.body, .bold)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                if loading { ProgressView().controlSize(.small) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4, pinnedViews: [.sectionHeaders]) {
                    if filter.isEmpty {
                        WorkingCopyHistoryRow(model: model)
                    }
                    ForEach(groups, id: \.year) { group in
                        Section {
                            ForEach(group.commits) { c in
                                FileHistoryRow(commit: c, model: model,
                                               isA: c.id == highlightedA, isB: model.sideB.revision.commitID == c.id)
                            }
                        } header: {
                            Text(group.year)
                                .appFont(.caption, .semibold)
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 8).padding(.vertical, 4)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.ultraThinMaterial) // pinned: must hide rows scrolling beneath
                        }
                    }
                    if let error {
                        Text(error).appFont(.micro).foregroundStyle(.secondary).padding()
                    } else if !loading, commits.isEmpty {
                        Text("No committed history for this file.")
                            .appFont(.control).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity).padding(.top, 20)
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, 8)
            }

            Divider()
            HStack(spacing: 6) {
                Image(systemName: "line.3.horizontal.decrease.circle").foregroundStyle(.secondary)
                TextField("Filter Commits", text: $filter)
                    .textFieldStyle(.plain)
                    .focused($filterFocused)
                    .onKeyPress(.escape) {
                        guard !filter.isEmpty else { return .ignored }
                        filter = ""
                        return .handled
                    }
                if !filter.isEmpty {
                    Button { filter = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .pointingHandCursor()
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 6)
            .glassCapsule()
            .padding(10)
            .help("Filter Commits (⌘F)")
        }
        .task(id: path) { await load() }
        .onChange(of: focusFilterToken) { _, _ in filterFocused = true }
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let list = try await model.repo.fileHistory(path: path)
            guard !Task.isCancelled else { return }
            commits = list
            error = nil
        } catch {
            commits = []
            self.error = error.localizedDescription
        }
    }

    private var filtered: [Commit] {
        let q = filter.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return commits }
        return commits.filter {
            $0.subject.lowercased().contains(q) || $0.authorName.lowercased().contains(q)
                || $0.id.hasPrefix(q) || $0.body.lowercased().contains(q)
        }
    }

    private var groups: [(year: String, commits: [Commit])] {
        var out: [(year: String, commits: [Commit])] = []
        let cal = Calendar.current
        for c in filtered {
            let y = String(cal.component(.year, from: c.date))
            if out.last?.year == y { out[out.count - 1].commits.append(c) } else { out.append((y, [c])) }
        }
        return out
    }

    /// The row whose content pane A shows. A parent commit that didn't touch the file maps to the
    /// next older row after B.
    private var highlightedA: String? {
        guard let a = model.sideA.revision.commitID else { return nil }
        if commits.contains(where: { $0.id == a }) { return a }
        if let b = model.sideB.revision.commitID, let i = commits.firstIndex(where: { $0.id == b }), i + 1 < commits.count {
            return commits[i + 1].id
        }
        if model.sideB.revision == .workingTree || model.sideB.revision == .index {
            return commits.first?.id
        }
        return nil
    }
}

/// A / B chip toggles.
private struct SideChips: View {
    let isA: Bool
    let isB: Bool
    let setA: () -> Void
    let setB: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            Button(action: setA) { SideMarker(label: "A", active: isA) }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help("Show in A")
            Button(action: setB) { SideMarker(label: "B", active: isB) }
                .buttonStyle(.plain)
                .pointingHandCursor()
                .help("Show in B")
        }
    }
}

private struct ShaChip: View {
    let sha: String
    var body: some View {
        Text(String(sha.prefix(8)))
            .appFont(.label, design: .monospaced)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6).padding(.vertical, 1.5)
            .background(Color.secondary.opacity(0.12), in: Capsule())
            .textSelection(.enabled)
    }
}

/// Selected-row background: purple glass for B, faint fill on hover.
private struct HistoryRowBackground: ViewModifier {
    let selected: Bool
    let hover: Bool
    func body(content: Content) -> some View {
        if selected {
            content.glassCard(cornerRadius: Radius.row, tint: Palette.accent)
        } else {
            content.background(Color.secondary.opacity(hover ? 0.08 : 0), in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        }
    }
}

struct WorkingCopyHistoryRow: View {
    let model: DiffViewModel
    @State private var hover = false

    var body: some View {
        let path = model.sideB.path
        let isA = model.sideA.revision == .workingTree
        let isB = model.sideB.revision == .workingTree
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                SideChips(isA: isA, isB: isB,
                          setA: { model.setSides(a: DiffSide(revision: .workingTree, path: path)) },
                          setB: { model.setSides(b: DiffSide(revision: .workingTree, path: path)) })
                Text("Working Copy").appFont(.control, .bold)
                Spacer()
                Image(systemName: "pencil.and.outline").foregroundStyle(.secondary).appFont(.micro)
            }
            Text("Current file on disk, including uncommitted changes")
                .appFont(.detail).foregroundStyle(.secondary).lineLimit(2)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(HistoryRowBackground(selected: isB, hover: hover))
        .contentShape(Rectangle())
        .onHover { hover = $0 }
    }
}

struct FileHistoryRow: View {
    let commit: Commit
    let model: DiffViewModel
    let isA: Bool
    let isB: Bool
    @State private var hover = false
    @State private var showInfo = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                SideChips(isA: isA, isB: isB, setA: showInA, setB: showInB)
                Text(commit.authorName)
                    .appFont(.control, .bold)
                    .lineLimit(1)
                Spacer(minLength: 4)
                ShaChip(sha: commit.id)
            }
            Text(commit.subject)
                .appFont(.detail)
                .foregroundStyle(isB ? .primary : .secondary)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Text(commit.date.shortGraphDate)
                    .appFont(.label).monospacedDigit()
                    .foregroundStyle(.tertiary)
                Spacer()
                Button { showInfo.toggle() } label: {
                    Image(systemName: "info.circle")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .opacity(hover || showInfo || isB ? 1 : 0)
                .pointingHandCursor()
                .help("Commit Info")
                .popover(isPresented: $showInfo, arrowEdge: .leading) {
                    CommitInfoPopover(commit: commit, model: model, isA: isA, isB: isB)
                }
                .dismissesOnEscape($showInfo)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(HistoryRowBackground(selected: isB, hover: hover))
        .overlay {
            if isA && !isB {
                RoundedRectangle(cornerRadius: Radius.row, style: .continuous)
                    .strokeBorder(Palette.accent.opacity(0.45), lineWidth: 1)
            }
        }
        .contentShape(Rectangle())
        .onHover { hover = $0 }
        .onTapGesture(count: 2) { model.compareWithPrevious(sha: commit.id, path: model.sideB.path) }
        .help("Double-click to compare with previous")
    }

    private func showInA() { model.setSides(a: DiffSide(revision: .commit(commit.id), path: model.sideA.path)) }
    private func showInB() { model.setSides(b: DiffSide(revision: .commit(commit.id), path: model.sideB.path)) }
}

struct CommitInfoPopover: View {
    let commit: Commit
    let model: DiffViewModel
    let isA: Bool
    let isB: Bool
    @State private var files: [CommitFile]?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                AvatarView(name: commit.authorName, email: commit.authorEmail, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(commit.authorName)
                        .appFont(.body, .bold)
                        .foregroundStyle(Palette.accent)
                    Text(commit.date.longGraphDate)
                        .appFont(.micro)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                ShaChip(sha: commit.id)
            }

            HStack(spacing: 8) {
                Text("Show in:").appFont(.control).foregroundStyle(.secondary)
                GlassGroup(spacing: 4) {
                    HStack(spacing: 4) {
                        sideButton("A", active: isA) {
                            model.setSides(a: DiffSide(revision: .commit(commit.id), path: model.sideA.path))
                        }
                        sideButton("B", active: isB) {
                            model.setSides(b: DiffSide(revision: .commit(commit.id), path: model.sideB.path))
                        }
                    }
                }
                Spacer()
                Button("Compare with Previous") {
                    model.compareWithPrevious(sha: commit.id, path: model.sideB.path)
                }
                .glassButtonStyle()
                .pointingHandCursor()
            }

            HStack {
                if let files {
                    Label("\(files.count) File\(files.count == 1 ? "" : "s")", systemImage: "doc.on.doc")
                        .appFont(.control)
                } else {
                    ProgressView().controlSize(.small)
                }
                Spacer()
                Menu {
                    ForEach(files ?? []) { f in
                        Button {
                            model.setSource(.commit(sha: commit.id, path: f.path))
                        } label: {
                            Text("\(f.status.letter)  \(f.path)  +\(f.additions) −\(f.deletions)")
                        }
                    }
                } label: {
                    GlassMenuLabel {
                        Text("Open Changeset").appFont(.control)
                    }
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(files?.isEmpty ?? true)
                .pointingHandCursor(!(files?.isEmpty ?? true))
            }

            Divider()
            ScrollView {
                Text(commit.fullMessage)
                    .appFont(.control)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 180)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(16)
        .frame(width: 360)
        .task { files = (try? await model.repo.commitFiles(commit.id)) ?? [] }
    }

    private func sideButton(_ label: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label)
                .appFont(.caption, .bold, design: .rounded)
                .frame(width: 22)
        }
        .glassButtonStyle(prominent: active)
        .tint(active ? Palette.accent : nil)
        .pointingHandCursor()
    }
}
