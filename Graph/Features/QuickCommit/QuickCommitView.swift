import AppKit
import SwiftUI

/// Compact 2-pane floating Quick Commit interface designed for fast review and AI-assisted commits.
struct QuickCommitView: View {
    let controller: QuickCommitController
    @Bindable var model: QuickCommitModel

    @FocusState private var focusedField: Field?
    @State private var listWidth: CGFloat = 270
    @State private var dragStartWidth: CGFloat?
    @State private var hoveredFileID: String?
    @State private var isCloseHovered = false
    @State private var identityEditor: IdentityTarget?
    @State private var pendingDiscardFiles: [FileChange] = []
    @State private var pendingHunkDiscard: PendingHunkDiscard?
    @State private var pendingLinesDiscard: PendingLinesDiscard?

    private enum Field { case summary, details }

    private struct IdentityTarget: Identifiable {
        let id: URL
    }

    private struct PendingHunkDiscard: Identifiable {
        let id = UUID()
        let path: String
        let hunk: RawHunk
    }

    private struct PendingLinesDiscard: Identifiable {
        let id = UUID()
        let path: String
        let hunk: RawHunk
        let lines: IndexSet
    }

    private var showsComposer: Bool {
        model.activeRepo != nil && (model.hasAnyChanges || model.amend || model.status.mergeInProgress)
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar
            Divider()
                .opacity(0.6)
            if let op = model.status.operation {
                operationBanner(op)
            } else if !model.status.conflicted.isEmpty {
                conflictBanner
            }
            if let error = model.errorMessage {
                feedbackBanner(kind: .error, text: error, showUndo: false) { model.errorMessage = nil }
            } else if let banner = model.statusBanner {
                feedbackBanner(kind: .success, text: banner, showUndo: model.lastActionWasCommit && model.canUndoLastCommit) {
                    model.statusBanner = nil
                }
            }
            if model.showsSummaryBanner || model.splitGroups.count >= 2 {
                aiReviewHeaderStrip
                Divider()
                    .opacity(0.5)
            }
            mainBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if showsComposer {
                Divider()
                    .opacity(0.6)
                composerBar
            }
        }
        .background(Palette.surface)
        .sheet(item: $identityEditor) { target in CommitIdentitySheet(repository: target.id) }
        .background(Color.clear.askpassPrompts(.quickCommit))
        .background(QuickCommitKeyHandler(
            onUp: { model.moveFocus(delta: -1) },
            onDown: { model.moveFocus(delta: 1) },
            onSpace: { model.toggleFocusedFile() },
            onSwitchDiff: { model.switchFocusedDiff() },
            onFocusSummary: { focusedField = .summary },
            onToggleAmend: { model.toggleAmend() },
            onUndoCommit: { Task { await model.undoLastCommit() } },
            onDiscardFocused: {
                if let file = model.focusedFile, !file.staged {
                    pendingDiscardFiles = [file]
                }
            },
            onEscape: { controller.dismiss(restoreFocus: true) }
        ))
        .alert("Discard changes?", isPresented: Binding(get: { !pendingDiscardFiles.isEmpty }, set: { if !$0 { pendingDiscardFiles = [] } })) {
            Button(discardConfirmButtonTitle, role: .destructive) {
                let items = pendingDiscardFiles
                pendingDiscardFiles = []
                Task { await model.discard(items) }
            }
            Button("Cancel", role: .cancel) { pendingDiscardFiles = [] }
        } message: {
            Text(discardConfirmMessage)
        }
        .alert("Discard hunk?", isPresented: Binding(get: { pendingHunkDiscard != nil }, set: { if !$0 { pendingHunkDiscard = nil } })) {
            Button("Discard Hunk", role: .destructive) {
                if let p = pendingHunkDiscard {
                    pendingHunkDiscard = nil
                    Task {
                        let entry = HunkEntry(block: 0, hunk: p.hunk)
                        await model.applyHunk(.discard, entry: entry, path: p.path)
                    }
                }
            }
            Button("Cancel", role: .cancel) { pendingHunkDiscard = nil }
        } message: {
            if let p = pendingHunkDiscard {
                Text("\(p.hunk.additions) added and \(p.hunk.deletions) removed line\(p.hunk.additions + p.hunk.deletions == 1 ? "" : "s") in “\((p.path as NSString).lastPathComponent)” will be reverted. This cannot be undone.")
            }
        }
        .alert("Discard selected lines?", isPresented: Binding(get: { pendingLinesDiscard != nil }, set: { if !$0 { pendingLinesDiscard = nil } })) {
            Button("Discard Lines", role: .destructive) {
                if let p = pendingLinesDiscard {
                    pendingLinesDiscard = nil
                    Task {
                        await model.applyLines(.discard, hunk: p.hunk, lines: p.lines, path: p.path)
                    }
                }
            }
            Button("Cancel", role: .cancel) { pendingLinesDiscard = nil }
        } message: {
            if let p = pendingLinesDiscard {
                let n = p.lines.count
                Text("\(n) selected line\(n == 1 ? "" : "s") in “\((p.path as NSString).lastPathComponent)” will be reverted. This cannot be undone.")
            }
        }
        .alert("Amend & force push?", isPresented: $model.confirmForcePushAmend) {
            Button("Amend & Force Push", role: .destructive) {
                Task { await model.commit(push: true, confirmedForcePush: true) }
            }
            Button("Cancel", role: .cancel) { model.confirmForcePushAmend = false }
        } message: {
            Text("Amending and pushing rewrites history on the remote branch using --force-with-lease.")
        }
        .alert("Undo published commit?", isPresented: $model.confirmUndoPublishedCommit) {
            Button("Undo Commit", role: .destructive) {
                Task { await model.undoLastCommit(confirmedPublished: true) }
            }
            Button("Cancel", role: .cancel) { model.confirmUndoPublishedCommit = false }
        } message: {
            Text("The last commit has already been pushed to a remote. Undoing it rewrites local history and will require a force push.")
        }
        .onAppear {
            model.onRequestClose = { [weak controller] in
                controller?.dismiss(restoreFocus: true)
            }
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: Spacing.m) {
            closeButton

            GlassGroup(spacing: Spacing.s) {
                HStack(spacing: Spacing.s) {
                    repoPicker

                    if let branch = model.status.branch {
                        HStack(spacing: Spacing.xs) {
                            Image(systemName: "arrow.triangle.branch")
                                .appFont(.micro)
                                .foregroundStyle(.secondary)
                            Text(branch)
                                .appFont(.caption, .medium, design: .monospaced)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, Spacing.m)
                        .padding(.vertical, Spacing.xs)
                        .frame(minHeight: 24)
                        .glassCapsule()
                    }
                }
            }

            if model.hasAnyChanges {
                Text("\(model.displayFiles.count) file\(model.displayFiles.count == 1 ? "" : "s")")
                    .appFont(.micro, .medium)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }

            Spacer(minLength: Spacing.m)

            if model.isScanningRepos || model.isLoadingStatus {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
            }

            GlassGroup(spacing: Spacing.s) {
                HStack(spacing: Spacing.s) {
                    if model.canSplitWithAI {
                        Button {
                            model.requestSplitWithAI()
                        } label: {
                            Label("Split", systemImage: "rectangle.split.2x1")
                                .appFont(.caption, .medium)
                        }
                        .glassButtonStyle()
                        .controlSize(.small)
                        .keyboardShortcut("s", modifiers: [.command, .shift])
                        .disabled(model.isGenerating)
                        .help("Group changes into atomic split commits with AI (⌘⇧S)")
                        .pointingHandCursor(!model.isGenerating)
                    }

                    Button {
                        model.refresh()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .appFont(.caption, .medium)
                    }
                    .glassButtonStyle()
                    .controlSize(.small)
                    .keyboardShortcut("r", modifiers: .command)
                    .help("Refresh Status (⌘R)")
                    .accessibilityLabel("Refresh Status")
                    .pointingHandCursor()

                    if let url = model.activeRepo?.url {
                        Button {
                            controller.openInFullGraph(url: url, draftMessage: model.currentDraftMessage)
                        } label: {
                            Label("Open in Graph", systemImage: "arrow.up.forward.app")
                                .appFont(.caption, .medium)
                        }
                        .glassButtonStyle()
                        .controlSize(.small)
                        .keyboardShortcut("o", modifiers: .command)
                        .help("Open this repository in Graph (⌘O)")
                        .pointingHandCursor()
                    }
                }
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.xs)
        .frame(minHeight: 44)
    }

    private var closeButton: some View {
        Button {
            controller.dismiss(restoreFocus: true)
        } label: {
            Image(systemName: "xmark")
                .appFont(.nano, .bold)
                .foregroundStyle(isCloseHovered ? .primary : .secondary)
                .frame(width: 22, height: 22)
                .glassCapsule(interactive: true)
        }
        .buttonStyle(.plain)
        .onHover { isCloseHovered = $0 }
        .pointingHandCursor()
        .help("Close Quick Commit (Esc)")
        .accessibilityLabel("Close Quick Commit")
    }

    private var repoPicker: some View {
        Menu {
            let dirty = model.candidates.filter(\.isDirty)
            let clean = model.candidates.filter { !$0.isDirty }

            if !dirty.isEmpty {
                Section("With Changes") {
                    ForEach(dirty) { item in
                        Button {
                            model.switchRepository(to: item.url)
                        } label: {
                            HStack {
                                Text(item.name)
                                if let branch = item.branch {
                                    Text("· \(branch)")
                                }
                                Text("(\(item.changedFileCount))")
                            }
                        }
                    }
                }
            }
            if !clean.isEmpty {
                Section("Clean Repositories") {
                    ForEach(clean) { item in
                        Button {
                            model.switchRepository(to: item.url)
                        } label: {
                            Text(item.branch.map { "\(item.name) · \($0)" } ?? item.name)
                        }
                    }
                }
            }
            Divider()
            Button("Choose Repository…") {
                if let url = AppState.shared.chooseFolder() {
                    AppState.shared.noteOpened(url)
                    model.switchRepository(to: url)
                }
            }
        } label: {
            GlassMenuLabel(horizontalPadding: Spacing.l) {
                HStack(spacing: Spacing.s) {
                    Image(systemName: "folder.fill")
                        .appFont(.micro)
                        .foregroundStyle(Palette.accent)
                    Text(model.activeRepo?.name ?? "Select Repository")
                        .appFont(.control, .semibold)
                        .lineLimit(1)
                }
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .pointingHandCursor()
    }

    // MARK: - AI Summary & Split Groups Strip

    private var aiReviewHeaderStrip: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            if model.showsSummaryBanner, let summary = model.changeSummary {
                HStack(alignment: .top, spacing: Spacing.m) {
                    Image(systemName: "sparkles")
                        .appFont(.caption)
                        .foregroundStyle(Palette.accent)
                        .padding(.top, 1)
                    Text(summary)
                        .appFont(.caption)
                        .foregroundStyle(.primary.opacity(0.9))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: Spacing.s)
                    Button {
                        model.isSummaryDismissed = true
                    } label: {
                        Image(systemName: "xmark")
                            .appFont(.nano, .semibold)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.borderless)
                    .help("Hide summary")
                    .accessibilityLabel("Hide AI summary")
                    .pointingHandCursor()
                }
            }

            if model.splitGroups.count >= 2 && model.stagingMode == .batch {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: Spacing.s) {
                        splitChip(
                            title: "All",
                            count: model.status.unstaged.count,
                            isActive: model.activeSplitGroupID == nil
                        ) {
                            model.selectSplitGroup(nil)
                        }

                        ForEach(Array(model.splitGroups.enumerated()), id: \.element.id) { idx, group in
                            splitChip(
                                title: "\(idx + 1). \(group.title)",
                                count: group.paths.count,
                                isActive: model.activeSplitGroupID == group.id
                            ) {
                                model.selectSplitGroup(group)
                            }
                        }
                    }
                }
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.s)
        .background(Palette.accent.opacity(0.06))
    }

    private func splitChip(title: String, count: Int, isActive: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: Spacing.xs) {
                Text(title)
                    .appFont(.micro, isActive ? .semibold : .medium)
                    .lineLimit(1)
                Text("\(count)")
                    .appFont(.micro, .semibold, design: .monospaced)
                    .foregroundStyle(isActive ? Palette.onFill.opacity(0.9) : .secondary)
            }
            .foregroundStyle(isActive ? Palette.onFill : .primary)
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, 3)
            .background(
                Capsule().fill(isActive ? Palette.accent : Color.primary.opacity(0.08))
            )
            .overlay(
                Capsule().strokeBorder(isActive ? Color.clear : Color.primary.opacity(0.1), lineWidth: 0.5)
            )
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
    }

    // MARK: - Banners

    private func operationBanner(_ op: RepoOperation) -> some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Palette.conflict)
            Text("\(op.inProgressTitle). Open Graph to resolve or continue safely.")
                .appFont(.caption, .medium)
            Spacer()
            if let url = model.activeRepo?.url {
                Button("Open in Graph") {
                    controller.openInFullGraph(url: url, draftMessage: model.currentDraftMessage)
                }
                .glassButtonStyle(prominent: true)
                .controlSize(.small)
                .pointingHandCursor()
            }
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.m)
        .glassCard(cornerRadius: Radius.card)
        .padding(.horizontal, Spacing.m)
        .padding(.top, Spacing.s)
    }

    private var conflictBanner: some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(Palette.conflict)
            Text("\(model.status.conflicted.count) file\(model.status.conflicted.count == 1 ? "" : "s") with merge conflicts. Resolve them in Graph first.")
                .appFont(.caption, .medium)
            Spacer()
            if let url = model.activeRepo?.url {
                Button("Resolve in Graph") {
                    controller.openInFullGraph(url: url, draftMessage: model.currentDraftMessage)
                }
                .glassButtonStyle(prominent: true)
                .controlSize(.small)
                .pointingHandCursor()
            }
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.m)
        .glassCard(cornerRadius: Radius.card)
        .padding(.horizontal, Spacing.m)
        .padding(.top, Spacing.s)
    }

    private enum FeedbackKind { case error, success }

    private func feedbackBanner(kind: FeedbackKind, text: String, showUndo: Bool, onDismiss: @escaping () -> Void) -> some View {
        let color = kind == .error ? Palette.critical : Palette.positive
        let icon = kind == .error ? "exclamationmark.circle.fill" : "checkmark.circle.fill"
        return HStack(spacing: Spacing.m) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(text)
                .appFont(.caption)
                .lineLimit(2)
                .textSelection(.enabled)
            Spacer()
            if showUndo {
                Button("Undo Commit") {
                    Task { await model.undoLastCommit() }
                }
                .glassButtonStyle()
                .controlSize(.small)
                .pointingHandCursor()
            }
            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .appFont(.micro, .semibold)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Dismiss banner")
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.s)
        .glassCard(cornerRadius: Radius.card)
        .padding(.horizontal, Spacing.m)
        .padding(.top, Spacing.s)
    }

    // MARK: - Body

    @ViewBuilder
    private var mainBody: some View {
        if model.activeRepo == nil && !model.isScanningRepos {
            ContentUnavailableView {
                Label("No Recent Repositories", systemImage: "folder.badge.questionmark")
            } description: {
                Text("Open a repository in Graph once, or pick a folder here to start committing.")
            } actions: {
                Button("Choose Repository…") {
                    if let url = AppState.shared.chooseFolder() {
                        AppState.shared.noteOpened(url)
                        model.switchRepository(to: url)
                    }
                }
                .glassButtonStyle(prominent: true)
                .pointingHandCursor()
            }
        } else if !model.hasAnyChanges && !model.status.mergeInProgress && !model.isLoadingStatus && !model.isScanningRepos {
            ContentUnavailableView {
                Label("Working Tree Clean", systemImage: "checkmark.circle")
            } description: {
                if let name = model.activeRepo?.name {
                    Text("No uncommitted changes in \(name).")
                } else {
                    Text("No uncommitted changes.")
                }
            } actions: {
                HStack(spacing: Spacing.s) {
                    if model.canAmend {
                        Button("Amend Last Commit") {
                            model.setAmend(true)
                            focusedField = .summary
                        }
                        .glassButtonStyle()
                        .pointingHandCursor()
                    }
                    if model.canUndoLastCommit {
                        Button("Undo Last Commit") {
                            Task { await model.undoLastCommit() }
                        }
                        .glassButtonStyle()
                        .pointingHandCursor()
                    }
                    if let url = model.activeRepo?.url {
                        Button("Open in Graph") {
                            controller.openInFullGraph(url: url, draftMessage: nil)
                        }
                        .glassButtonStyle()
                        .pointingHandCursor()
                    }
                }
            }
        } else {
            HStack(spacing: 0) {
                fileListColumn
                    .frame(width: listWidth)
                resizeDivider
                diffColumn
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }

    private var fileListColumn: some View {
        VStack(spacing: 0) {
            HStack(spacing: Spacing.s) {
                Text(model.stagingMode == .batch ? "Changes" : "Staged & Unstaged")
                    .appFont(.micro, .semibold)
                    .foregroundStyle(.secondary)
                Spacer()
                if model.stagingMode == .batch && (!model.folderGroups.isEmpty || !model.statusGroups.isEmpty || model.canSplitWithAI) {
                    quickSelectMenu
                }
                Button(selectAllTitle) {
                    model.toggleAllSelection()
                }
                .buttonStyle(.borderless)
                .appFont(.micro, .medium)
                .foregroundStyle(Palette.accent)
                .pointingHandCursor()
            }
            .padding(.horizontal, Spacing.l)
            .frame(height: 30)

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if model.stagingMode == .index {
                            if !model.status.staged.isEmpty {
                                sectionHeader("Staged (\(model.status.staged.count))")
                                ForEach(model.status.staged) { file in
                                    fileRow(file)
                                }
                            }
                            if !model.status.unstaged.isEmpty {
                                sectionHeader("Unstaged (\(model.status.unstaged.count))")
                                ForEach(model.status.unstaged) { file in
                                    fileRow(file)
                                }
                            }
                        } else {
                            ForEach(model.status.unstaged) { file in
                                fileRow(file)
                            }
                        }
                    }
                    .padding(Spacing.s)
                }
                .onChange(of: model.focusedFileID) { _, id in
                    if let id {
                        withAnimation(.easeOut(duration: 0.12)) {
                            proxy.scrollTo(id, anchor: .center)
                        }
                    }
                }
            }
        }
    }

    private var quickSelectMenu: some View {
        Menu {
            if !model.folderGroups.isEmpty {
                Section("Select by Folder") {
                    ForEach(model.folderGroups) { group in
                        Button("\(group.label) (\(group.count))") {
                            model.selectQuickGroup(paths: group.paths)
                        }
                    }
                }
            }
            if !model.statusGroups.isEmpty {
                Section("Select by Status") {
                    ForEach(model.statusGroups) { group in
                        Button("\(group.label) (\(group.count))") {
                            model.selectQuickGroup(paths: group.paths)
                        }
                    }
                }
            }
            if model.canSplitWithAI {
                Divider()
                Button("Split into Commits with AI") {
                    model.requestSplitWithAI()
                }
                .disabled(model.isGenerating)
            }
        } label: {
            Image(systemName: "line.3.horizontal.decrease.circle")
                .appFont(.caption)
                .foregroundStyle(.secondary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Quick-select files by folder, status, or AI split")
        .accessibilityLabel("Quick-select files")
        .pointingHandCursor()
    }

    private var selectAllTitle: String {
        switch model.stagingMode {
        case .batch:
            return model.selectedCommitFileCount == model.status.unstaged.count ? "Deselect All" : "Select All"
        case .index:
            return model.status.unstaged.isEmpty ? "Unstage All" : "Stage All"
        }
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .appFont(.micro, .semibold)
            .foregroundStyle(.tertiary)
            .padding(.horizontal, Spacing.s)
            .padding(.top, Spacing.s)
            .padding(.bottom, Spacing.xxs)
    }

    private func fileRow(_ file: FileChange) -> some View {
        let isFocused = model.focusedFileID == file.id
        let isChecked = model.isSelected(file)

        return HStack(spacing: Spacing.s) {
            Button {
                model.toggleSelection(file)
            } label: {
                Image(systemName: isChecked ? "checkmark.square.fill" : "square")
                    .appFont(.control)
                    .foregroundStyle(isChecked ? Palette.accent : Color.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isChecked ? "Exclude \(file.fileName) from commit" : "Include \(file.fileName) in commit")
            .pointingHandCursor()

            FileStatusBadge(status: file.status)

            VStack(alignment: .leading, spacing: 0) {
                Text(file.fileName)
                    .appFont(.control, isFocused ? .medium : .regular)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !file.directory.isEmpty {
                    Text(file.directory)
                        .appFont(.micro)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }

            Spacer(minLength: 4)

            if !file.staged && hoveredFileID == file.id {
                Button {
                    pendingDiscardFiles = [file]
                } label: {
                    Image(systemName: file.status == .untracked ? "trash" : "arrow.uturn.backward")
                        .appFont(.micro, .semibold)
                        .foregroundStyle(Palette.critical)
                        .frame(width: 20, height: 20)
                        .background(Palette.critical.opacity(0.14), in: RoundedRectangle(cornerRadius: Radius.badge, style: .continuous))
                }
                .buttonStyle(.plain)
                .help(file.status == .untracked ? "Move untracked file to Trash (⌘⌫)" : "Discard changes (⌘⌫)")
                .accessibilityLabel(file.status == .untracked ? "Move \(file.fileName) to Trash" : "Discard changes to \(file.fileName)")
                .pointingHandCursor()
            } else if file.additions > 0 || file.deletions > 0 {
                HStack(spacing: 3) {
                    if file.additions > 0 {
                        Text("+\(file.additions)").foregroundStyle(Palette.addition)
                    }
                    if file.deletions > 0 {
                        Text("−\(file.deletions)").foregroundStyle(Palette.deletion)
                    }
                }
                .appFont(.micro, .medium, design: .monospaced)
            }
        }
        .padding(.horizontal, Spacing.s)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                .fill(isFocused ? Palette.accent.opacity(0.18) : (hoveredFileID == file.id ? Color.primary.opacity(0.06) : Color.clear))
        )
        .contentShape(Rectangle())
        .onHover { inside in
            hoveredFileID = inside ? file.id : (hoveredFileID == file.id ? nil : hoveredFileID)
        }
        .onTapGesture {
            model.focusedFileID = file.id
        }
        .contextMenu {
            fileContextMenu(for: file)
        }
        .id(file.id)
    }

    @ViewBuilder
    private func fileContextMenu(for file: FileChange) -> some View {
        let isChecked = model.isSelected(file)
        if model.stagingMode == .batch {
            Button(isChecked ? "Exclude from Commit" : "Include in Commit") {
                model.toggleSelection(file)
            }
        } else {
            Button(file.staged ? "Unstage File" : "Stage File") {
                model.toggleSelection(file)
            }
        }

        if !file.staged {
            Button(file.status == .untracked ? "Delete File…" : "Discard Changes…", role: .destructive) {
                pendingDiscardFiles = [file]
            }
        }

        Divider()

        if let repoURL = model.activeRepo?.url {
            let fileURL = repoURL.appendingPathComponent(file.path)
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([fileURL])
            }
            if file.status != .deleted {
                Button("Open File") {
                    NSWorkspace.shared.open(fileURL)
                }
            }
        }
        Button("Copy Relative Path") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(file.path, forType: .string)
        }
    }

    private var discardConfirmButtonTitle: String {
        if pendingDiscardFiles.count == 1, pendingDiscardFiles[0].status == .untracked {
            return "Move to Trash"
        }
        if !pendingDiscardFiles.isEmpty && pendingDiscardFiles.allSatisfy({ $0.status == .untracked }) {
            return "Move to Trash"
        }
        return "Discard"
    }

    private var discardConfirmMessage: String {
        guard let first = pendingDiscardFiles.first else { return "" }
        if pendingDiscardFiles.count == 1 {
            if first.status == .untracked {
                return "“\(first.fileName)” is untracked and will be moved to the Trash (or permanently deleted if Trash is unavailable)."
            }
            return "Changes to “\(first.fileName)” will be reverted. This cannot be undone."
        }
        let untrackedCount = pendingDiscardFiles.filter { $0.status == .untracked }.count
        let trackedCount = pendingDiscardFiles.count - untrackedCount
        if untrackedCount == pendingDiscardFiles.count {
            return "\(untrackedCount) untracked files will be moved to the Trash (or permanently deleted if Trash is unavailable)."
        }
        if untrackedCount == 0 {
            return "Changes to \(trackedCount) tracked files will be reverted. This cannot be undone."
        }
        return "Changes to \(trackedCount) tracked file\(trackedCount == 1 ? "" : "s") will be reverted (cannot be undone) and \(untrackedCount) untracked file\(untrackedCount == 1 ? "" : "s") will be moved to the Trash."
    }

    private var resizeDivider: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: 1)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .columnResizeCursor()
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { drag in
                                let start = dragStartWidth ?? listWidth
                                dragStartWidth = start
                                listWidth = min(400, max(210, start + drag.translation.width))
                            }
                            .onEnded { _ in dragStartWidth = nil }
                    )
            }
    }

    @ViewBuilder
    private var diffColumn: some View {
        if let repo = model.activeRepo, let file = model.focusedFile {
            let stagedBase = file.staged ? model.headSHA ?? "" : ""
            VStack(spacing: 0) {
                diffSourceHeader(for: file)
                Divider()
                DiffContentView(
                    repo: repo,
                    source: model.diffSource(for: file),
                    refreshToken: "\(file.id)|\(file.additions)|\(file.deletions)|\(model.diffRefresh)",
                    hunkActions: { action, entry, path in
                        if action == .discard, let hunk = entry.hunk {
                            pendingHunkDiscard = PendingHunkDiscard(path: path, hunk: hunk)
                        } else {
                            Task { await model.applyHunk(action, entry: entry, path: path) }
                        }
                    },
                    lineActions: { action, hunk, lines, path in
                        if action == .discard {
                            pendingLinesDiscard = PendingLinesDiscard(path: path, hunk: hunk, lines: lines)
                        } else {
                            Task { await model.applyLines(action, hunk: hunk, lines: lines, path: path) }
                        }
                    }
                )
                .id("\(repo.url.path)|\(file.id)|\(stagedBase)")
            }
        } else {
            ContentUnavailableView(
                "Select a File",
                systemImage: "doc.text.magnifyingglass",
                description: Text("Use ↑/↓ to browse changes and Space to include or skip files.")
            )
        }
    }

    private func diffSourceHeader(for file: FileChange) -> some View {
        Group {
            if let alternate = model.alternateDiffFile(for: file) {
                let staged = file.staged ? file : alternate
                let unstaged = file.staged ? alternate : file
                Picker("Diff Source", selection: $model.focusedFileID) {
                    Text("Staged").tag(Optional(staged.id))
                    Text("Unstaged").tag(Optional(unstaged.id))
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .disabled(model.isLoadingStatus)
                .help("Switch between staged and unstaged diffs (⇧Space)")
            } else {
                Text(file.staged ? "Staged Diff" : "Unstaged Diff")
                    .appFont(.micro, .semibold)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, Spacing.l)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 30)
    }

    // MARK: - Composer

    private var composerBar: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            HStack(spacing: Spacing.m) {
                TextField("Commit summary (⌘L)", text: $model.summary)
                    .textFieldStyle(.plain)
                    .appFont(.body, .medium)
                    .focused($focusedField, equals: .summary)

                subjectCounter
                CommitMarkdownPreview(summary: model.summary, details: model.details)
                generateButton
            }

            Divider()

            ZStack(alignment: .topLeading) {
                TextEditor(text: $model.details)
                    .appFont(.control)
                    .scrollContentBackground(.hidden)
                    .frame(height: 48)
                    .padding(.horizontal, -5)
                    .focused($focusedField, equals: .details)
                if model.details.isEmpty {
                    Text("Description (optional)")
                        .appFont(.control)
                        .foregroundStyle(.tertiary)
                        .allowsHitTesting(false)
                }
            }

            HStack(spacing: Spacing.m) {
                Toggle("Amend", isOn: Binding(
                    get: { model.amend },
                    set: { model.setAmend($0) }
                ))
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .disabled(!model.canAmend)
                .help("Amend the previous commit (⌥⌘A)")

                composerStatusNote
                    .lineLimit(1)
                Spacer(minLength: Spacing.m)

                if let repo = model.activeRepo {
                    CommitIdentityButton(repository: repo.url, branch: model.status.branch,
                                         authorRef: model.status.commitAuthorRef(amending: model.amend, head: model.headSHA)) {
                        identityEditor = IdentityTarget(id: repo.url)
                    }
                    .id(controller.isPresented)
                    .layoutPriority(1)
                }

                GlassGroup(spacing: Spacing.s) {
                    HStack(spacing: Spacing.s) {
                        Button {
                            Task { await model.commit(push: false) }
                        } label: {
                            Text(model.commitButtonTitle)
                                .frame(minWidth: 90)
                        }
                        .glassButtonStyle(prominent: true)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!model.canCommit)
                        .pointingHandCursor(model.canCommit)
                        .help("Commit (⌘↩)")

                        Button {
                            Task { await model.commit(push: true) }
                        } label: {
                            Label("Push", systemImage: "arrow.up")
                        }
                        .glassButtonStyle()
                        .keyboardShortcut(.return, modifiers: [.command, .shift])
                        .disabled(!model.canCommit)
                        .pointingHandCursor(model.canCommit)
                        .help(model.amend ? "Amend & Force Push with Lease (⇧⌘↩)" : "Commit & Push (⇧⌘↩)")

                        moreCommitMenu
                    }
                }
            }
        }
        .padding(Spacing.xl)
    }

    private var moreCommitMenu: some View {
        Menu {
            Button(model.amend ? "Amend & Force Push (with Lease)" : "Commit & Push") {
                Task { await model.commit(push: true) }
            }
            .disabled(!model.canCommit)

            Divider()

            Button("Undo Last Commit") {
                Task { await model.undoLastCommit() }
            }
            .disabled(!model.canUndoLastCommit)
        } label: {
            GlassMenuLabel(showIndicator: false, horizontalPadding: Spacing.m) {
                Image(systemName: "chevron.down")
                    .appFont(.micro, .semibold)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .pointingHandCursor()
        .help("More actions: Commit & Push (⇧⌘↩), Undo Last Commit (⌥⌘Z)")
        .accessibilityLabel("More commit actions")
    }

    @ViewBuilder
    private var composerStatusNote: some View {
        HStack(spacing: Spacing.s) {
            if model.isGenerating {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.65)
                Text("\(model.isSplitting ? "Splitting" : "Generating") with \(AISettings.load().provider.displayName)…")
                    .appFont(.micro)
                    .foregroundStyle(.secondary)
            } else if model.isMessageStale {
                Image(systemName: "exclamationmark.triangle.fill")
                    .appFont(.micro)
                    .foregroundStyle(Palette.warning)
                Text("Selection changed")
                    .appFont(.micro)
                    .foregroundStyle(.secondary)
                Button("Regenerate") { model.startGeneration() }
                    .buttonStyle(.borderless)
                    .appFont(.micro, .medium)
                    .foregroundStyle(Palette.accent)
                    .pointingHandCursor()
            } else if let note = model.generationNote {
                Image(systemName: "sparkles")
                    .appFont(.micro)
                    .foregroundStyle(.tertiary)
                Text(note)
                    .appFont(.micro)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if model.previousMessage != nil {
                    Button("Restore") { model.restorePreviousMessage() }
                        .buttonStyle(.borderless)
                        .appFont(.micro, .medium)
                        .foregroundStyle(Palette.accent)
                        .pointingHandCursor()
                }
            } else if model.stagingMode == .batch {
                Text("\(model.selectedCommitFileCount) of \(model.status.unstaged.count) selected · staged on commit")
                    .appFont(.micro)
                    .foregroundStyle(.tertiary)
            } else {
                Text("Committing \(model.status.staged.count) staged file\(model.status.staged.count == 1 ? "" : "s")")
                    .appFont(.micro)
                    .foregroundStyle(.tertiary)
            }
        }
    }

    private var subjectCounter: some View {
        let count = model.summary.count
        let color: Color = count > 72 ? Palette.critical : (count > 50 ? Palette.warning : Color.secondary.opacity(0.6))
        return Text("\(count)")
            .appFont(.micro, count > 50 ? .semibold : .regular, design: .monospaced)
            .foregroundStyle(color)
            .padding(.horizontal, count > 50 ? 5 : 0)
            .padding(.vertical, 1)
            .background(count > 50 ? color.opacity(0.14) : Color.clear, in: Capsule())
    }

    private var generateButton: some View {
        Button {
            model.toggleGeneration()
        } label: {
            ZStack {
                if model.isGenerating {
                    ProgressView().controlSize(.small).scaleEffect(0.65)
                } else {
                    Image(systemName: "sparkles")
                        .foregroundStyle(model.canGenerateMessage ? Palette.accent : Color.secondary)
                }
            }
            .frame(width: 20, height: 20)
            .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .keyboardShortcut("g", modifiers: [.command, .shift])
        .disabled(!model.isGenerating && !model.canGenerateMessage)
        .help(model.isGenerating ? "Cancel AI generation (⌘⇧G)" : "Generate commit message with AI (⌘⇧G)")
        .accessibilityLabel(model.isGenerating ? "Cancel AI generation" : "Generate commit message with AI")
        .pointingHandCursor(model.isGenerating || model.canGenerateMessage)
    }
}

// MARK: - Panel key navigation

/// Routes Quick Commit shortcuts while letting text editors handle ordinary typing.
private struct QuickCommitKeyHandler: NSViewRepresentable {
    let onUp: () -> Void
    let onDown: () -> Void
    let onSpace: () -> Void
    let onSwitchDiff: () -> Bool
    let onFocusSummary: () -> Void
    let onToggleAmend: () -> Void
    let onUndoCommit: () -> Void
    let onDiscardFocused: () -> Void
    let onEscape: () -> Void

    func makeNSView(context: Context) -> MonitorView {
        MonitorView(
            onUp: onUp,
            onDown: onDown,
            onSpace: onSpace,
            onSwitchDiff: onSwitchDiff,
            onFocusSummary: onFocusSummary,
            onToggleAmend: onToggleAmend,
            onUndoCommit: onUndoCommit,
            onDiscardFocused: onDiscardFocused,
            onEscape: onEscape
        )
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        nsView.onUp = onUp
        nsView.onDown = onDown
        nsView.onSpace = onSpace
        nsView.onSwitchDiff = onSwitchDiff
        nsView.onFocusSummary = onFocusSummary
        nsView.onToggleAmend = onToggleAmend
        nsView.onUndoCommit = onUndoCommit
        nsView.onDiscardFocused = onDiscardFocused
        nsView.onEscape = onEscape
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: ()) {
        nsView.stop()
    }

    final class MonitorView: NSView {
        var onUp: () -> Void
        var onDown: () -> Void
        var onSpace: () -> Void
        var onSwitchDiff: () -> Bool
        var onFocusSummary: () -> Void
        var onToggleAmend: () -> Void
        var onUndoCommit: () -> Void
        var onDiscardFocused: () -> Void
        var onEscape: () -> Void
        private var monitor: Any?

        init(onUp: @escaping () -> Void, onDown: @escaping () -> Void, onSpace: @escaping () -> Void,
             onSwitchDiff: @escaping () -> Bool,
             onFocusSummary: @escaping () -> Void, onToggleAmend: @escaping () -> Void,
             onUndoCommit: @escaping () -> Void, onDiscardFocused: @escaping () -> Void,
             onEscape: @escaping () -> Void) {
            self.onUp = onUp
            self.onDown = onDown
            self.onSpace = onSpace
            self.onSwitchDiff = onSwitchDiff
            self.onFocusSummary = onFocusSummary
            self.onToggleAmend = onToggleAmend
            self.onUndoCommit = onUndoCommit
            self.onDiscardFocused = onDiscardFocused
            self.onEscape = onEscape
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stop()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                return self.handle(event)
            }
        }

        private func handle(_ event: NSEvent) -> NSEvent? {
            let mods = event.modifierFlags.intersection([.command, .option, .control, .shift])

            // Escape closes the panel unless a sheet (like Askpass) is currently attached.
            if event.keyCode == 53 && mods.isEmpty && window?.attachedSheet == nil {
                onEscape()
                return nil
            }

            // ⌘L focuses the summary text field.
            if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "l" {
                onFocusSummary()
                return nil
            }

            // ⌥⌘A toggles Amend; ⌥⌘Z undoes the last commit.
            if mods == [.command, .option] {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "a": onToggleAmend(); return nil
                case "z": onUndoCommit(); return nil
                default: break
                }
            }

            // ⌃N / ⌃P navigate files even while typing in Summary/Description.
            if mods == .control {
                switch event.charactersIgnoringModifiers?.lowercased() {
                case "n": onDown(); return nil
                case "p": onUp(); return nil
                default: break
                }
            }

            // Do not hijack arrow keys, Space, ⇧Space, or ⌘⌫ while editing text.
            let isEditingText = window?.firstResponder is NSTextView
            guard !isEditingText else { return event }

            if mods == .shift && event.keyCode == 49 && !event.isARepeat && window?.attachedSheet == nil && onSwitchDiff() {
                return nil
            }

            // ⌘⌫ discards the currently focused unstaged file.
            if mods == .command && (event.keyCode == 51 || event.keyCode == 117) {
                onDiscardFocused()
                return nil
            }

            guard mods.isEmpty else { return event }

            switch event.keyCode {
            case 126: onUp(); return nil      // ↑
            case 125: onDown(); return nil    // ↓
            case 49:  onSpace(); return nil   // Space
            default:  return event
            }
        }

        func stop() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit {
            if let monitor { NSEvent.removeMonitor(monitor) }
        }
    }
}
