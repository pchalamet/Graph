import SwiftUI

/// Kaleidoscope-style three-way merge resolver. Shown when `store.sidebarSelection == .conflicts`.
struct MergeConflictView: View {
    @Bindable var store: RepositoryStore
    @State private var model: MergeResolverModel
    @State private var showAbortConfirm = false
    @State private var showFileList = true

    init(store: RepositoryStore, model: MergeResolverModel? = nil) {
        self.store = store
        _model = State(initialValue: model ?? MergeResolverModel(store: store))
    }

    var body: some View {
        Group {
            if store.status.conflicted.isEmpty {
                if store.status.mergeInProgress { resolvedState } else { emptyState }
            } else {
                resolver
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { model.sync() }
        .onChange(of: model.conflictPaths) { _, _ in model.sync() }
        .confirmationDialog("Abort the merge?", isPresented: $showAbortConfirm, titleVisibility: .visible) {
            Button("Abort Merge", role: .destructive) { Task { await model.abortMerge() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("All conflict resolutions will be discarded and the branch returns to its state before the merge.")
        }
    }

    // MARK: States

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Merge in Progress", systemImage: "arrow.triangle.merge")
        } description: {
            Text("When a merge produces conflicts, they show up here so you can resolve them side by side.")
        }
    }

    private var resolvedState: some View {
        ContentUnavailableView {
            Label("All Conflicts Resolved", systemImage: "checkmark.circle")
        } description: {
            resolvedDescription
        } actions: {
            GlassGroup(spacing: Spacing.m) {
                HStack(spacing: Spacing.m) {
                    if store.status.operation != nil {
                        Button("Changes Made While Resolving…", systemImage: "doc.text.magnifyingglass") {
                            store.presentMergeReview(.resolutionChanges)
                        }
                        .glassButtonStyle()
                        .controlSize(.large)
                        .pointingHandCursor()
                    }
                    Button("Abort Merge…", role: .destructive) { showAbortConfirm = true }
                        .glassButtonStyle()
                        .controlSize(.large)
                        .pointingHandCursor()
                    Button("Review in Changes") { store.sidebarSelection = .changes }
                        .glassButtonStyle(prominent: true)
                        .controlSize(.large)
                        .pointingHandCursor()
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    @ViewBuilder
    private var resolvedDescription: some View {
        let stagedCount = store.status.staged.count
        if let h = model.header, h.inMerge {
            if stagedCount > 0 {
                Text("Merging \(Text(h.theirsBranch).monospaced()) into \(Text(h.oursBranch).monospaced()) with \(stagedCount) staged \(stagedCount == 1 ? "file" : "files"). Review the result and commit from Changes.")
            } else {
                Text("Merging \(Text(h.theirsBranch).monospaced()) into \(Text(h.oursBranch).monospaced()). Review the result and commit from Changes.")
            }
        } else if stagedCount > 0 {
            Text("\(stagedCount) staged \(stagedCount == 1 ? "file is" : "files are") ready. Review the result and commit the merge from Changes.")
        } else {
            Text("Review the staged result and commit the merge from Changes.")
        }
    }

    // MARK: Main layout

    private var resolver: some View {
        GeometryReader { geo in
            let totalWidth = max(360, geo.size.width)
            let fileListW: CGFloat = showFileList ? (totalWidth >= 1020 ? 220 : (totalWidth >= 820 ? 196 : 168)) : 0
            let resolverW = max(320, totalWidth - (showFileList ? fileListW + 1 : 0))
            let conn: CGFloat = resolverW < 680 ? 36 : MergeMetrics.connector
            let colW = max(80, floor((resolverW - 2 * conn) / 3))

            HStack(spacing: 0) {
                if showFileList {
                    MergeFileList(model: model)
                        .frame(width: fileListW)
                    Divider()
                }
                VStack(spacing: 0) {
                    MergeTopBar(
                        model: model,
                        availableWidth: resolverW,
                        showFileList: $showFileList,
                        canReviewResolution: store.status.operation != nil,
                        openResolutionReview: { store.presentMergeReview(.resolutionChanges) }
                    )
                    MergeHeaderCards(
                        header: model.header,
                        fileLevelTitle: model.session?.fileLevel?.title,
                        availableWidth: resolverW
                    )
                    .equatable()
                    .padding(.horizontal, resolverW < 680 ? Spacing.m : Spacing.xxl)
                    .padding(.bottom, Spacing.l)
                    Divider()
                    panes(colW: colW, conn: conn, resolverW: resolverW)
                    Divider()
                    MergeBottomBar(
                        model: model,
                        showAbortConfirm: $showAbortConfirm,
                        availableWidth: resolverW
                    )
                }
                .frame(width: resolverW, height: geo.size.height, alignment: .topLeading)
                .clipped()
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
    }

    private func panes(colW: CGFloat, conn: CGFloat, resolverW: CGFloat) -> some View {
        VStack(spacing: 0) {
            MergeBreadcrumbs(model: model, colW: colW, conn: conn)
            Divider()
            if let s = model.session {
                if model.isEditing {
                    MergeEditPanes(model: model, session: s, colW: colW, conn: conn)
                } else {
                    MergeRowsScroll(model: model, colW: colW, conn: conn)
                }
            } else if let path = model.selectedPath, let err = model.loadErrors[path] {
                ContentUnavailableView("Couldn't load \(path)", systemImage: "exclamationmark.triangle", description: Text(err))
            } else {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: resolverW, alignment: .topLeading)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .background(Palette.surface)
        .clipped()
    }
}

enum MergeMetrics {
    static let connector: CGFloat = 44
    static let rowHeight: CGFloat = 19
    static let numberWidth: CGFloat = 44
}

// MARK: - Top bar

private struct MergeTopBar: View {
    let model: MergeResolverModel
    let availableWidth: CGFloat
    @Binding var showFileList: Bool
    let canReviewResolution: Bool
    let openResolutionReview: () -> Void

    private var compactStats: Bool { availableWidth < 820 }
    private var compactReviewButton: Bool { availableWidth < 940 }
    private var iconOnlyReviewButton: Bool { availableWidth < 680 }

    private var title: String {
        guard let s = model.session else { return model.selectedPath.map { ($0 as NSString).lastPathComponent } ?? "Conflicts" }
        let l = model.layout
        let name = (s.path as NSString).lastPathComponent
        if compactStats {
            return "\(name) · +\(l.additions) −\(l.deletions) ~\(l.changes) · \(s.hunks.count) conflict\(s.hunks.count == 1 ? "" : "s")"
        }
        return "\(name) — \(l.additions) Additions, \(l.deletions) Deletions, \(l.changes) Changes, \(s.hunks.count) Conflicts"
    }

    var body: some View {
        HStack(spacing: Spacing.m) {
            Button {
                withAnimation(.easeOut(duration: 0.16)) { showFileList.toggle() }
            } label: {
                Image(systemName: "sidebar.left")
                    .foregroundStyle(showFileList ? Palette.accent : .secondary)
            }
            .glassButtonStyle()
            .controlSize(.small)
            .pointingHandCursor()
            .help(showFileList ? "Hide conflicted files sidebar" : "Show conflicted files sidebar")

            Text(title)
                .appFont(.body, .bold)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)

            if canReviewResolution {
                Button(action: openResolutionReview) {
                    if iconOnlyReviewButton {
                        Image(systemName: "doc.text.magnifyingglass")
                    } else {
                        Label(compactReviewButton ? "Resolution Diff…" : "Changes Made While Resolving…",
                              systemImage: "doc.text.magnifyingglass")
                            .lineLimit(1)
                    }
                }
                .glassButtonStyle()
                .controlSize(.small)
                .pointingHandCursor()
                .help("Inspect changes made while resolving against AUTO_MERGE")
            }

            statusCapsule
        }
        .padding(.horizontal, availableWidth < 680 ? Spacing.m : Spacing.huge)
        .padding(.vertical, Spacing.l)
    }

    /// The glass stays constant; "all resolved" is a cheap tint laid over it. Swapping the glass tint
    /// (or animating it) re-renders the glass and costs ~150ms per toggle.
    private var statusCapsule: some View {
        let n = model.totalUnresolved
        let done = n == 0
        let labelText: String = if done {
            availableWidth < 700 ? "Resolved" : "All Conflicts Resolved"
        } else {
            availableWidth < 700 ? "\(n) Unresolved" : "\(n) Unresolved Conflict\(n == 1 ? "" : "s")"
        }
        return HStack(spacing: Spacing.s) {
            Text(labelText)
                .appFont(availableWidth < 700 ? .control : .body, .semibold)
                .lineLimit(1)
            Image(systemName: done ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .foregroundStyle(done ? Palette.addition : Palette.conflict)
        }
        .padding(.horizontal, availableWidth < 700 ? Spacing.l : Spacing.huge)
        .padding(.vertical, 6)
        .glassCapsule()
        .overlay { Capsule().fill(Palette.addition.opacity(done ? 0.2 : 0)).allowsHitTesting(false) }
        .fixedSize()
    }
}

// MARK: - Bottom bar

private struct MergeBottomBar: View {
    let model: MergeResolverModel
    @Binding var showAbortConfirm: Bool
    let availableWidth: CGFloat

    private var fullActionLabels: Bool { availableWidth >= 1040 }
    private var showPrimaryText: Bool { availableWidth >= 760 }
    private var compactCounter: Bool { availableWidth < 800 }
    private var tightSpacing: Bool { availableWidth < 680 }

    var body: some View {
        let s = model.session
        let count = s?.hunks.count ?? 0
        let idx = (model.hunkIndex ?? 0) + 1
        let currentRes = s?.resolution(model.currentHunk) ?? .unresolved
        let fileLevel = s?.fileLevel != nil

        return HStack(spacing: tightSpacing ? Spacing.s : Spacing.xl) {
            HStack(spacing: tightSpacing ? Spacing.xs : Spacing.m) {
                if count > 0 {
                    Text(compactCounter ? "\(idx)/\(count)" : "Conflict \(idx) of \(count)")
                        .appFont(.control, .medium)
                        .monospacedDigit()
                        .lineLimit(1)
                    Image(systemName: currentRes == .unresolved ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(currentRes == .unresolved ? Palette.conflict : Palette.addition)
                } else {
                    Text(s == nil ? "Loading…" : (compactCounter ? "None" : "No conflict markers"))
                        .appFont(.control)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                GlassGroup(spacing: 4) {
                    HStack(spacing: 2) {
                        Button { model.goto(delta: -1) } label: { Image(systemName: "chevron.up") }
                            .help("Previous conflict (⌥⌘↑)")
                            .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                            .pointingHandCursor(!(count < 2 || model.isEditing))
                        Button { model.goto(delta: 1) } label: { Image(systemName: "chevron.down") }
                            .help("Next conflict (⌥⌘↓)")
                            .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                            .pointingHandCursor(!(count < 2 || model.isEditing))
                    }
                    .glassButtonStyle()
                    .disabled(count < 2 || model.isEditing)
                }
            }
            .fixedSize(horizontal: true, vertical: false)

            Spacer(minLength: Spacing.xs)

            GlassGroup(spacing: tightSpacing ? 3 : 6) {
                let actionsEnabled = count > 0 && !model.isEditing
                HStack(spacing: tightSpacing ? 3 : 6) {
                    resolveButton(.ours, "Take A (ours) (⌃1)", current: currentRes, enabled: actionsEnabled) { Image(systemName: "a.square.fill") }
                        .keyboardShortcut("1", modifiers: .control)
                    resolveButton(.theirs, "Take B (theirs) (⌃2)", current: currentRes, enabled: actionsEnabled) { Image(systemName: "b.square.fill") }
                        .keyboardShortcut("2", modifiers: .control)
                    resolveButton(.oursThenTheirs, "Take A, then B (⌃3)", current: currentRes, enabled: actionsEnabled && !fileLevel) {
                        HStack(spacing: 1) { Image(systemName: "a.square"); Image(systemName: "arrow.right").appFont(.nano, .bold); Image(systemName: "b.square") }
                    }
                    .keyboardShortcut("3", modifiers: .control)
                    resolveButton(.theirsThenOurs, "Take B, then A (⌃4)", current: currentRes, enabled: actionsEnabled && !fileLevel) {
                        HStack(spacing: 1) { Image(systemName: "b.square"); Image(systemName: "arrow.right").appFont(.nano, .bold); Image(systemName: "a.square") }
                    }
                    .keyboardShortcut("4", modifiers: .control)
                    if model.canTakeBase(model.currentHunk) {
                        resolveButton(.base, "Take the common ancestor (BASE)", current: currentRes, enabled: actionsEnabled) { Image(systemName: "clock.arrow.circlepath") }
                    }
                    Button { model.resolve(as: .unresolved) } label: { Image(systemName: "arrow.uturn.backward") }
                        .help("Mark this conflict unresolved again (⌃0)")
                        .keyboardShortcut("0", modifiers: .control)
                        .glassButtonStyle()
                        .disabled(currentRes == .unresolved)
                        .pointingHandCursor(actionsEnabled && currentRes != .unresolved)
                }
                .disabled(count == 0 || model.isEditing)
            }

            Spacer(minLength: Spacing.xs)

            fileActions
                .fixedSize(horizontal: true, vertical: false)
        }
        .controlSize(tightSpacing ? .small : .regular)
        .padding(.horizontal, tightSpacing ? Spacing.m : Spacing.xxl)
        .padding(.vertical, Spacing.l)
        .frame(width: availableWidth)
        .background(Palette.surface)
        .clipped()
    }

    @ViewBuilder
    private var fileActions: some View {
        let s = model.session
        let fileLevel = s?.fileLevel != nil
        let compact = !fullActionLabels
        GlassGroup(spacing: compact ? Spacing.xs : Spacing.m) {
            HStack(spacing: compact ? Spacing.xs : Spacing.m) {
                if s?.edited == true {
                    Button { model.resetResult() } label: {
                        if compact { Image(systemName: "arrow.counterclockwise") }
                        else { Label("Reset", systemImage: "arrow.counterclockwise").lineLimit(1) }
                    }
                    .help("Discard manual edits and reload the conflict from the working tree")
                    .glassButtonStyle()
                    .pointingHandCursor()
                }
                resolveAllMenu(compact: compact)

                Button { model.toggleEdit() } label: {
                    if compact {
                        Image(systemName: model.isEditing ? "checkmark" : "pencil")
                    } else {
                        Label(model.isEditing ? "Done Editing" : "Edit Result",
                              systemImage: model.isEditing ? "checkmark" : "pencil").lineLimit(1)
                    }
                }
                .help("Edit the merged result as plain text (⌘E)")
                .keyboardShortcut("e", modifiers: .command)
                .glassButtonStyle()
                .disabled(s == nil || fileLevel)
                .pointingHandCursor(s != nil && !fileLevel)

                Button { Task { await model.markResolved() } } label: {
                    if showPrimaryText {
                        Label(fullActionLabels ? "Mark as Resolved" : "Mark Resolved",
                              systemImage: "checkmark.circle").lineLimit(1)
                    } else {
                        Image(systemName: "checkmark.circle")
                    }
                }
                .help("Write the result and stage \(model.selectedPath ?? "the file") (⌘↩)")
                .keyboardShortcut(.return, modifiers: .command)
                .glassButtonStyle(prominent: true)
                .disabled(!model.canMarkResolved)
                .pointingHandCursor(model.canMarkResolved)

                Button(role: .destructive) { showAbortConfirm = true } label: {
                    if compact {
                        Image(systemName: "xmark.octagon")
                    } else {
                        Label("Abort Merge", systemImage: "xmark.octagon").lineLimit(1)
                    }
                }
                .help("Abort the merge and discard all resolutions")
                .glassButtonStyle()
                .pointingHandCursor()
            }
        }
    }

    /// Native menu: bulk resolve the remaining hunks of this file or of every loaded file, then stage them.
    private func resolveAllMenu(compact: Bool) -> some View {
        Menu {
            Section("This file") {
                Button("Take A for Remaining Conflicts") { model.resolveRemaining(as: .ours) }
                    .keyboardShortcut("1", modifiers: [.control, .option])
                Button("Take B for Remaining Conflicts") { model.resolveRemaining(as: .theirs) }
                    .keyboardShortcut("2", modifiers: [.control, .option])
                Button("Take A, then B for Remaining Conflicts") { model.resolveRemaining(as: .oursThenTheirs) }
                    .disabled(model.session?.fileLevel != nil)
            }
            Section("All files") {
                Button("Take A in All Files") { model.resolveRemainingInAllFiles(as: .ours) }
                Button("Take B in All Files") { model.resolveRemainingInAllFiles(as: .theirs) }
                Button("Mark All Ready Files as Resolved") { Task { await model.markAllReadyResolved() } }
                    .disabled(model.readyFileCount == 0)
            }
        } label: {
            GlassMenuLabel(showIndicator: !compact, horizontalPadding: compact ? Spacing.m : Spacing.l) {
                if compact {
                    Image(systemName: "checklist")
                } else {
                    Label("Resolve All", systemImage: "checklist").lineLimit(1)
                }
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .disabled(model.isEditing || model.session == nil)
        .pointingHandCursor(!model.isEditing && model.session != nil)
        .help("Resolve every remaining conflict in this file or in all files")
    }

    private func resolveButton<L: View>(_ r: ConflictResolution, _ help: String, current: ConflictResolution,
                                        enabled: Bool = true, @ViewBuilder label: () -> L) -> some View {
        Button { model.resolve(as: r) } label: { label().frame(minWidth: tightSpacing ? 18 : 22) }
            .help(help)
            .glassButtonStyle()
            .disabled(!enabled)
            .pointingHandCursor(enabled)
            .overlay(
                Capsule()
                    .strokeBorder(Palette.accent, lineWidth: current == r ? 2 : 0)
            )
    }
}

// MARK: - File list

private struct MergeFileList: View {
    let model: MergeResolverModel
    @State private var hoveredPath: String?
    @State private var reloadHovered = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Conflicted Files").appFont(.control, .semibold).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button { model.reloadAll() } label: {
                    Image(systemName: "arrow.clockwise")
                        .foregroundStyle(reloadHovered ? .primary : .secondary)
                        .padding(4)
                        .background(reloadHovered ? Color.primary.opacity(0.08) : .clear,
                                    in: RoundedRectangle(cornerRadius: Radius.badge, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { reloadHovered = $0 }
                .pointingHandCursor()
                .help("Reload conflicts from the working tree (discards unsaved choices)")
            }
            .padding(.horizontal, 12).padding(.vertical, 10)
            Divider()
            ScrollView {
                LazyVStack(spacing: 2) {
                    ForEach(model.conflictPaths, id: \.self) { path in row(path) }
                }
                .padding(6)
            }
        }
        .background(.regularMaterial)
    }

    private func row(_ path: String) -> some View {
        let s = model.sessions[path]
        let resolved = s?.readyToResolve ?? false
        let name = (path as NSString).lastPathComponent
        let dir = (path as NSString).deletingLastPathComponent
        let selected = model.selectedPath == path
        let hovered = hoveredPath == path && !selected
        return Button { model.select(path) } label: {
            HStack(spacing: 8) {
                Image(systemName: resolved ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(resolved ? Palette.addition : Palette.conflict)
                    .appFont(.body)
                VStack(alignment: .leading, spacing: 1) {
                    Text(name).appFont(.row, .medium).lineLimit(1).truncationMode(.middle)
                    if !dir.isEmpty {
                        Text(dir).appFont(.label).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }
                }
                Spacer(minLength: 4)
                if let s, !s.hunks.isEmpty {
                    Text("\(s.resolvedCount)/\(s.hunks.count)")
                        .appFont(.label, .semibold, design: .rounded)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(
                selected ? Color.accentColor.opacity(0.18) : (hovered ? Color.primary.opacity(0.06) : .clear),
                in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hoveredPath = $0 ? path : (hoveredPath == path ? nil : hoveredPath) }
        .pointingHandCursor()
        .help(path)
    }
}

// MARK: - Header cards

private struct MergeHeaderCards: View, Equatable {
    let header: MergeHeaderInfo?
    let fileLevelTitle: String?
    let availableWidth: CGFloat

    private var compactStrip: Bool { availableWidth < 640 }
    private var compactCards: Bool { availableWidth < 880 }

    var body: some View {
        if compactStrip {
            HStack(spacing: Spacing.m) {
                compactBranchBadge(marker: "A", color: Palette.mergeOurs,
                                   branch: header?.oursBranch ?? "HEAD", sha: header?.oursSHA)
                Spacer(minLength: Spacing.xs)
                VStack(spacing: 1) {
                    Text(header?.inMerge == false ? "Operation Conflict" : "Merge Conflict")
                        .appFont(.caption, .semibold)
                        .foregroundStyle(Palette.warning)
                        .lineLimit(1)
                    if let title = fileLevelTitle {
                        Text(title).appFont(.micro, .medium).foregroundStyle(Palette.conflict).lineLimit(1)
                    }
                }
                Spacer(minLength: Spacing.xs)
                compactBranchBadge(marker: "B", color: Palette.mergeTheirs,
                                   branch: header?.theirsBranch ?? "theirs", sha: header?.theirsSHA)
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
            .glassCard(cornerRadius: Radius.card)
        } else {
            HStack(alignment: .center, spacing: compactCards ? Spacing.m : Spacing.xl) {
                CommitCard(commit: header?.oursCommit, sha: header?.oursSHA, marker: "A", compact: compactCards)
                middle.frame(minWidth: 0, maxWidth: .infinity)
                CommitCard(commit: header?.theirsCommit, sha: header?.theirsSHA, marker: "B", compact: compactCards)
            }
        }
    }

    private func compactBranchBadge(marker: String, color: Color, branch: String, sha: String?) -> some View {
        HStack(spacing: Spacing.s) {
            SideMarker(label: marker, color: color)
            Text(branch)
                .appFont(.control, .semibold)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(MergeHeaderInfo.shortSHA(sha))
                .appFont(.micro, .medium, design: .monospaced)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 1)
                .background(Color.secondary.opacity(0.14), in: Capsule())
        }
        .frame(minWidth: 0)
    }

    private var middle: some View {
        VStack(spacing: 3) {
            Text(header?.inMerge == false ? "Conflict during Operation" : "Conflict during Merge")
                .appFont(compactCards ? .control : .subtitle, .semibold)
                .foregroundStyle(Palette.warning)
                .lineLimit(1)
            if let h = header {
                Text("Merging \(h.theirsBranch) (\(MergeHeaderInfo.shortSHA(h.theirsSHA))) into \(h.oursBranch) (\(MergeHeaderInfo.shortSHA(h.oursSHA)))")
                    .appFont(.detail).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).lineLimit(2)
            }
            if let title = fileLevelTitle {
                Text(title).appFont(.caption, .medium).foregroundStyle(Palette.conflict).lineLimit(1)
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: compactCards ? 44 : 52)
    }
}

private struct CommitCard: View {
    let commit: Commit?
    let sha: String?
    let marker: String
    var compact: Bool = false

    private var sideColor: Color { marker == "A" ? Palette.mergeOurs : Palette.mergeTheirs }

    var body: some View {
        HStack(spacing: compact ? Spacing.s : Spacing.l) {
            SideMarker(label: marker, color: sideColor)
            if !compact {
                AvatarView(name: commit?.authorName ?? "?", email: commit?.authorEmail ?? "", size: 28)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(commit?.authorName ?? "—").appFont(.row, .bold).lineLimit(1)
                Text(commit?.subject ?? (sha == nil ? "No commit" : "Loading…"))
                    .appFont(.detail).foregroundStyle(.secondary).lineLimit(1)
            }
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 3) {
                Text(MergeHeaderInfo.shortSHA(sha))
                    .appFont(.label, .medium, design: .monospaced)
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Color.secondary.opacity(0.15), in: Capsule())
                if !compact {
                    Text(commit?.date.shortGraphDate ?? "")
                        .appFont(.label).foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, compact ? Spacing.m : Spacing.xl)
        .padding(.vertical, compact ? Spacing.s : 9)
        .frame(minWidth: 0, maxWidth: .infinity)
        .glassCard(cornerRadius: Radius.panel)
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(sideColor)
                .frame(width: 3)
                .padding(.vertical, 8)
                .padding(.leading, 3)
        }
    }
}
