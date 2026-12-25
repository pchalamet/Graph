import SwiftUI

/// Root of the standalone diff window (`openWindow(id: "diff", value: DiffWindowRequest)`).
struct DiffWindow: View {
    @Environment(\.dismiss) private var dismiss
    let request: DiffWindowRequest
    let updateRequest: (DiffWindowRequest) -> Void
    @State private var model: DiffViewModel
    @State private var showInspector = true
    @State private var showInfo = false
    @State private var focusFilterToken = 0

    init(request: DiffWindowRequest, updateRequest: @escaping (DiffWindowRequest) -> Void) {
        self.updateRequest = updateRequest
        self.request = request
        let repo = GitRepository(url: URL(fileURLWithPath: request.repoPath))
        _model = State(initialValue: DiffViewModel(repo: repo, source: request.source, showBlame: request.showBlame))
        _showInspector = State(initialValue: !request.source.isObjectSnapshot)
    }

    var body: some View {
        @Bindable var model = model
        DiffBody(model: model, embedded: false)
            .frame(minWidth: Sizing.diffWindowMin.width, minHeight: Sizing.diffWindowMin.height)
            .navigationTitle(model.title)
            .navigationSubtitle(model.subtitle)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    if !model.isShowingVisualOrBinary {
                        Picker("Layout", selection: $model.mode) {
                            ForEach(DiffViewMode.allCases) { m in
                                Label(m.title, systemImage: m.symbol).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelStyle(.iconOnly)
                        .pointingHandCursor()
                        .help("Layout: Side by Side (⌘1), Blocks (⌘2), Unified (⌘3)")
                    }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    if !model.isShowingVisualOrBinary {
                        Toggle(isOn: $model.showBlame) {
                            Label("Blame", systemImage: "person.text.rectangle")
                        }
                        .pointingHandCursor()
                        .help("Show Blame Annotations (⌥⌘B)")
                        .disabled(model.source.isObjectSnapshot)
                    }
                    Button { showInfo.toggle() } label: {
                        Label("Info", systemImage: "info.circle")
                    }
                    .pointingHandCursor()
                    .help("Comparison Info (⌘I)")
                    .popover(isPresented: $showInfo, arrowEdge: .bottom) {
                        DiffInfoPopover(model: model)
                    }
                    Toggle(isOn: $showInspector) {
                        Label(request.showCommitFiles ? "Changed Files" : "History", systemImage: "sidebar.right")
                    }
                    .pointingHandCursor()
                    .help(request.showCommitFiles ? "Show Changed Files (⇧⌘B)" : "Show File History (⇧⌘B)")
                    .disabled(model.source.isObjectSnapshot)
                }
            }
            .inspector(isPresented: $showInspector) {
                Group {
                    if request.showCommitFiles {
                        CommitChangesPanel(model: model, focusFilterToken: focusFilterToken) { dismiss() }
                    } else {
                        FileHistoryPanel(model: model, focusFilterToken: focusFilterToken)
                    }
                }
                .inspectorColumnWidth(min: 260, ideal: 300, max: 440)
            }
            .focusedSceneValue(\.diffWindowActions, DiffWindowCommandActions(
                showCommitFiles: request.showCommitFiles,
                currentMode: model.mode,
                setMode: { model.mode = $0 },
                toggleHistory: { if !model.source.isObjectSnapshot { showInspector.toggle() } },
                toggleInfo: { showInfo.toggle() },
                toggleBlame: { if !model.source.isObjectSnapshot { model.showBlame.toggle() } },
                focusFind: { model.openFind() },
                focusFilter: { if !model.source.isObjectSnapshot { showInspector = true; focusFilterToken += 1 } }
            ))
            // Keep the window identity in sync when navigating the commit's files.
            .onChange(of: model.source) { _, source in
                guard request.showCommitFiles, source != request.source else { return }
                updateRequest(DiffWindowRequest(repoPath: request.repoPath, source: source, showCommitFiles: true))
            }
            .onChange(of: request) { _, r in
                model.setSource(r.source, repo: GitRepository(url: URL(fileURLWithPath: r.repoPath)))
                if r.source.isObjectSnapshot { showInspector = false; model.showBlame = false }
                if r.showBlame { model.showBlame = true }
            }
            .escapeToClose {
                if showInfo {
                    showInfo = false
                } else if model.isFindPresented && !model.isShowingVisualOrBinary {
                    model.closeFind()
                } else {
                    dismiss()
                }
            }
    }
}

/// Summary of both sides.
struct DiffInfoPopover: View {
    let model: DiffViewModel
    @State private var commitA: Commit?
    @State private var commitB: Commit?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            sideInfo("A", side: model.sideA, info: model.infoA, commit: commitA, active: false)
            Divider()
            sideInfo("B", side: model.sideB, info: model.infoB, commit: commitB, active: true)
            if let d = model.document {
                Divider()
                HStack(spacing: 14) {
                    stat("\(d.additions)", "Additions", Palette.addition)
                    stat("\(d.deletions)", "Deletions", Palette.deletion)
                    stat("\(d.changes)", "Changes", Palette.modification)
                    stat("\(d.blocks.count)", "Blocks", .secondary)
                }
            }
        }
        .padding(16)
        .frame(width: 340)
        .task(id: model.sideA.revision) {
            commitA = nil
            if let sha = model.sideA.revision.commitID { commitA = try? await model.repo.commit(sha) }
        }
        .task(id: model.sideB.revision) {
            commitB = nil
            if let sha = model.sideB.revision.commitID { commitB = try? await model.repo.commit(sha) }
        }
    }

    private func sideInfo(_ label: String, side: DiffSide, info: DiffSideInfo?, commit: Commit?, active: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            SideMarker(label: label, active: true, color: active ? Palette.accent : .secondary)
            VStack(alignment: .leading, spacing: 3) {
                Text(side.path).appFont(.control, .semibold).lineLimit(2).truncationMode(.middle)
                Text(side.revision.label).appFont(.caption, design: .monospaced).foregroundStyle(.secondary)
                if let commit {
                    Text(commit.subject).appFont(.micro).lineLimit(2)
                    Text("\(commit.authorName) · \(commit.date.graphDateTime)").appFont(.micro).foregroundStyle(.secondary)
                }
                if let binary = model.binaryPayload {
                    let sideData = label == "A" ? binary.a : binary.b
                    if sideData.exists {
                        Text("\(sideData.formattedSize)\(sideData.shortSHA256.map { " · \($0)" } ?? "")")
                            .appFont(.micro, design: .monospaced).foregroundStyle(.tertiary)
                    } else {
                        Text("Not present at this revision")
                            .appFont(.micro).foregroundStyle(.tertiary)
                    }
                } else if let info {
                    Text(info.exists ? "\(info.lineCount) lines" : "Not present at this revision")
                        .appFont(.micro).foregroundStyle(.tertiary)
                }
            }
        }
    }

    private func stat(_ value: String, _ title: String, _ color: Color) -> some View {
        VStack(spacing: 1) {
            Text(value).font(Font.app(.heading, .semibold).monospacedDigit()).foregroundStyle(color)
            Text(title).appFont(.micro).foregroundStyle(.secondary)
        }
    }
}
