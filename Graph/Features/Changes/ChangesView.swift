import SwiftUI
import AppKit

// MARK: - Changes (working copy)

struct ChangesView: View {
    @Bindable var store: RepositoryStore

    @State private var showBlame = false
    @State private var pendingDiscard: [FileChange] = []
    @State private var pendingHunkDiscard: PendingHunkDiscard?
    @State private var pendingLinesDiscard: PendingLinesDiscard?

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

    private var session: ChangesSessionState { store.sessionState.changes }

    /// Rebuilt only when the staged / unstaged files change, so reading it from `body` and handlers is free.
    private var index: ChangeListIndex { session.listCache.index(staged: store.status.staged, unstaged: store.status.unstaged) }
    private var activeChange: FileChange? { session.activeID.flatMap { index.change($0) } }

    var body: some View {
        VStack(spacing: 0) {
            if let op = store.status.operation {
                OperationBanner(store: store, operation: op)
            }
            mainContent
        }
        .alert("Discard hunk?", isPresented: Binding(get: { pendingHunkDiscard != nil }, set: { if !$0 { pendingHunkDiscard = nil } })) {
            Button("Discard Hunk", role: .destructive) {
                if let p = pendingHunkDiscard {
                    pendingHunkDiscard = nil
                    let targetSession = session
                    Task {
                        await store.performIndexUpdate("Discarding hunk…", success: "Hunk discarded") {
                            try await $0.applyHunk(.discard, path: p.path, hunk: p.hunk)
                        }
                        targetSession.diffRefresh += 1
                    }
                }
            }.disabled(store.hasPendingIndexUpdate)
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
                    let targetSession = session
                    Task {
                        await store.performIndexUpdate("Discarding lines…", success: "Lines discarded") {
                            try await $0.applyLines(.discard, path: p.path, hunk: p.hunk, selectedLines: p.lines)
                        }
                        targetSession.diffRefresh += 1
                    }
                }
            }.disabled(store.hasPendingIndexUpdate)
            Button("Cancel", role: .cancel) { pendingLinesDiscard = nil }
        } message: {
            if let p = pendingLinesDiscard {
                let n = p.lines.count
                Text("\(n) selected line\(n == 1 ? "" : "s") in “\((p.path as NSString).lastPathComponent)” will be reverted. This cannot be undone.")
            }
        }
    }

    private var mainContent: some View {
        Group {
            if store.status.staged.isEmpty && store.status.unstaged.isEmpty && store.status.operation == nil {
                ContentUnavailableView {
                    Label("Working Tree Clean", systemImage: "checkmark.circle")
                } description: {
                    if let branch = store.status.branch {
                        Text("No uncommitted changes on \(Text(branch).monospaced()).")
                    } else {
                        Text("No uncommitted changes in this checkout.")
                    }
                } actions: {
                    Button("View History") { store.sidebarSelection = .history }
                        .glassButtonStyle()
                        .controlSize(.large)
                        .pointingHandCursor()
                }
            } else {
                FixedLeadingSplit(width: Sizing.changesListWidth, trailingMin: Sizing.fileDiffMinWidth,
                                  storageKey: "changes.listWidth") {
                    leftColumn
                } trailing: {
                    diffPane
                }
            }
        }
        .onChange(of: session.selection) { _, new in
            if new.count == 1 { session.activeID = new.first }
            else if let a = session.activeID, new.contains(a) { }
            else { session.activeID = new.first ?? session.activeID }
        }
        .onChange(of: store.status) { _, _ in reconcileSelection() }
        .onChange(of: store.id) { _, _ in
            pendingDiscard = []
            pendingHunkDiscard = nil
            pendingLinesDiscard = nil
            reconcileSelection()
        }
        .onAppear { reconcileSelection() }
        .alert("Discard changes?", isPresented: Binding(get: { !pendingDiscard.isEmpty }, set: { if !$0 { pendingDiscard = [] } })) {
            Button("Discard", role: .destructive) {
                let items = pendingDiscard
                pendingDiscard = []
                Task { await store.performIndexUpdate("Discarding…", success: "Changes discarded") { try await $0.discard(items) } }
            }.disabled(store.hasPendingIndexUpdate)
            Button("Cancel", role: .cancel) { pendingDiscard = [] }
        } message: {
            Text(pendingDiscard.count == 1
                 ? "“\(pendingDiscard[0].fileName)” will be reverted. This cannot be undone."
                 : "\(pendingDiscard.count) files will be reverted. This cannot be undone.")
        }
    }

    // MARK: Left

    private var leftColumn: some View {
        @Bindable var changesSession = session
        let index = index
        return VStack(spacing: 0) {
            ChangeListView(
                repoID: store.id,
                scrollOffset: changesSession.listScroll,
                index: index,
                version: changesSession.listCache.version,
                selection: $changesSession.selection,
                stagingPaths: store.stagingPaths,
                isUpdatingIndex: store.isUpdatingIndex,
                actions: listActions
            )
            .frame(maxHeight: .infinity)

            CommitComposer(store: store)
                .padding(10)
        }
    }

    private var listActions: ChangeListActions {
        ChangeListActions(
            stage: { store.setFilesStaged($0, stage: true) },
            unstage: { store.setFilesStaged($0, stage: false) },
            discard: { pendingDiscard = $0 },
            stash: { items in store.presentStashSheet(paths: items.map(\.path)) },
            activate: { store.openDiff(source(for: $0)) },
            stageAll: { Task { await store.stageAllChanges() } },
            unstageAll: { Task { await store.unstageAllChanges() } },
            reveal: { items in
                NSWorkspace.shared.activateFileViewerSelecting(items.map { store.repo.url.appendingPathComponent($0.path) })
            },
            open: { NSWorkspace.shared.open(store.repo.url.appendingPathComponent($0.path)) },
            copyPaths: { items in
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(items.map(\.path).joined(separator: "\n"), forType: .string)
            },
            openSubmodule: { item in
                store.openSubmodule(at: store.repo.url.appendingPathComponent(item.path).path)
            },
            updateSubmodule: { item in
                Task { await store.updateSubmodule(at: item.path) }
            }
        )
    }

    // MARK: Right

    @ViewBuilder
    private var diffPane: some View {
        if let c = activeChange {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    FileStatusBadge(status: c.status)
                    Text(c.path).appFont(.control, .medium).lineLimit(1).truncationMode(.middle)
                    Text(c.staged ? "Staged" : "Unstaged")
                        .appFont(.micro, .medium).foregroundStyle(.secondary)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(.quaternary, in: Capsule())
                    Spacer()
                    Toggle(isOn: $showBlame) {
                        Label("Blame", systemImage: "person.text.rectangle")
                    }
                    .labelStyle(.iconOnly)
                    .toggleStyle(.button)
                    .pointingHandCursor()
                    .accessibilityIdentifier("changes-blame")
                    .help("Toggle Blame Annotations")
                    Button {
                        store.openDiff(source(for: c), showBlame: false)
                    } label: { Image(systemName: "arrow.up.forward.app") }
                    .buttonStyle(.borderless)
                    .pointingHandCursor()
                    .help("Open in Separate Window")
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                Divider()
                // Reuses the DiffViewModel & DiffTableView across file and repo switches, restoring cached diffs
                // and scroll/fold state immediately from `store.sessionState.changes`.
                DiffContentView(repo: store.repo, source: source(for: c),
                                refreshToken: "\(c.id)|\(c.additions)|\(c.deletions)|\(session.diffRefresh)|\(store.workingTreeVersion)",
                                findTriggerToken: store.focusDiffFindToken, showBlame: $showBlame,
                                fileID: c.id,
                                changesSession: session,
                                hunkActions: handleHunk,
                                lineActions: handleLines)
            }
        } else {
            ContentUnavailableView("Select a File", systemImage: "doc.text.magnifyingglass",
                                   description: Text("Choose a changed file to see its diff."))
        }
    }

    // MARK: Helpers

    private func source(for c: FileChange) -> DiffSource {
        c.staged ? .staged(path: c.path) : .workingTree(path: c.path)
    }

    private func handleHunk(_ action: HunkAction, _ entry: HunkEntry, _ path: String) {
        let targetSession = session
        guard let hunk = entry.hunk else {
            // Untracked file or gitlink pointer: nothing to split, stage or unstage it whole.
            Task {
                if action == .unstage {
                    await store.performIndexUpdate("Unstaging…", success: "Unstaged") { try await $0.unstage([path]) }
                } else {
                    await store.performIndexUpdate("Staging…", success: "Staged") { try await $0.stage([path]) }
                }
                targetSession.diffRefresh += 1
            }
            return
        }
        switch action {
        case .discard:
            pendingHunkDiscard = PendingHunkDiscard(path: path, hunk: hunk)
        case .stage:
            Task {
                await store.performIndexUpdate("Staging hunk…", success: "Hunk staged") { try await $0.applyHunk(.stage, path: path, hunk: hunk) }
                targetSession.diffRefresh += 1
            }
        case .unstage:
            Task {
                await store.performIndexUpdate("Unstaging hunk…", success: "Hunk unstaged") { try await $0.applyHunk(.unstage, path: path, hunk: hunk) }
                targetSession.diffRefresh += 1
            }
        case .clearSelection:
            break
        }
    }

    private func handleLines(_ action: HunkAction, _ hunk: RawHunk, _ lines: IndexSet, _ path: String) {
        let targetSession = session
        switch action {
        case .discard:
            pendingLinesDiscard = PendingLinesDiscard(path: path, hunk: hunk, lines: lines)
        case .stage:
            Task {
                let n = lines.count
                await store.performIndexUpdate("Staging lines…", success: "Staged \(n) line\(n == 1 ? "" : "s")") {
                    try await $0.applyLines(.stage, path: path, hunk: hunk, selectedLines: lines)
                }
                targetSession.diffRefresh += 1
            }
        case .unstage:
            Task {
                let n = lines.count
                await store.performIndexUpdate("Unstaging lines…", success: "Unstaged \(n) line\(n == 1 ? "" : "s")") {
                    try await $0.applyLines(.unstage, path: path, hunk: hunk, selectedLines: lines)
                }
                targetSession.diffRefresh += 1
            }
        case .clearSelection:
            break
        }
    }

    /// Keep selection valid when files move between sections or disappear.
    private func reconcileSelection() {
        let next = index.reconciled(selection: session.selection, activeID: session.activeID)
        if next.selection != session.selection { session.selection = next.selection }
        if next.activeID != session.activeID { session.activeID = next.activeID }
    }
}

// MARK: - Commit composer

private struct CommitComposer: View {
    @Bindable var store: RepositoryStore
    @State private var committing = false
    @State private var compactActions = true
    @State private var generationTask: Task<Void, Never>?
    @FocusState private var summaryFocused: Bool

    private var draft: CommitComposerSessionState { store.sessionState.changes.composer }
    private var isGenerating: Bool { generationTask != nil }
    private var hasChanges: Bool { !store.status.staged.isEmpty || !store.status.unstaged.isEmpty }

    private var canCommit: Bool {
        let hasMessage = !draft.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasContent = !store.status.staged.isEmpty || draft.amend || store.status.mergeInProgress
        return hasMessage && hasContent && !committing && !store.hasPendingIndexUpdate
    }

    var body: some View {
        @Bindable var draft = draft
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Summary", text: $draft.summary)
                    .textFieldStyle(.plain)
                    .appFont(.body, .medium)
                    .focused($summaryFocused)
                subjectCounter
                generateButton
            }
            Divider()
            ZStack(alignment: .topLeading) {
                TextEditor(text: $draft.details)
                    .appFont(.control)
                    .scrollContentBackground(.hidden)
                    .frame(height: 64)
                    .padding(.horizontal, -5)
                if draft.details.isEmpty {
                    Text("Description").appFont(.control).foregroundStyle(.tertiary).allowsHitTesting(false)
                }
            }
            if draft.generationNote != nil || draft.previousMessage != nil {
                generationFootnote
            }
            if compactActions { identityButton }
            HStack(spacing: 6) {
                Toggle("Amend", isOn: $draft.amend).toggleStyle(.checkbox).controlSize(.small)
                    .help("Amend the previous commit (⌥⌘A)")
                Spacer()
                if !compactActions { identityButton }
                GlassGroup(spacing: Spacing.s) {
                    HStack(spacing: Spacing.s) {
                        Button {
                            commit()
                        } label: {
                            Text(draft.amend ? "Amend Commit" : (store.status.mergeInProgress ? "Commit Merge" : "Commit"))
                                .frame(minWidth: 70)
                        }
                        .glassButtonStyle(prominent: true)
                        .keyboardShortcut(.return, modifiers: .command)
                        .disabled(!canCommit)
                        .pointingHandCursor(canCommit)
                        .help("Commit staged changes (⌘↩)")
                        commitMenu
                    }
                }
            }
        }
        .background {
            // ⇧⌘↩ commits and pushes (menu items alone are not reliable key equivalents).
            Button("") { commit(push: true) }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled(!canCommit)
                .opacity(0).frame(width: 0, height: 0).accessibilityHidden(true)
        }
        .padding(12)
        .onGeometryChange(for: Bool.self) { $0.size.width < Sizing.commitIdentityInlineWidth } action: { compactActions = $0 }
        .glassCard(cornerRadius: Radius.panel)
        .onAppear { prefillMerge(); consumeRestoredMessage() }
        .onChange(of: store.id) { _, _ in
            generationTask?.cancel()
            generationTask = nil
            prefillMerge()
            consumeRestoredMessage()
        }
        .onChange(of: store.restoredCommitMessage) { _, _ in consumeRestoredMessage() }
        .onChange(of: store.focusCommitSummaryToken) { _, _ in summaryFocused = true }
        .onChange(of: store.toggleAmendToken) { _, _ in draft.amend.toggle() }
        .onChange(of: store.status.mergeInProgress) { _, _ in prefillMerge() }
        .onChange(of: draft.amend) { _, on in
            if on { Task { await prefillAmend() } }
            else if let p = draft.prefilled, combined == p { draft.summary = ""; draft.details = ""; draft.prefilled = nil }
        }
        .onDisappear { generationTask?.cancel() }
    }

    private var identityButton: some View {
        CommitIdentityButton(repository: store.repo.url, branch: store.status.branch,
                             authorRef: store.status.commitAuthorRef(amending: draft.amend, head: store.headSHA)) {
            store.showCommitIdentity = true
        }
    }

    // MARK: Subject length / commit menu

    private enum SubjectLength { case ok, warn, error }
    private var subjectLength: SubjectLength {
        draft.summary.count > 72 ? .error : (draft.summary.count > 50 ? .warn : .ok)
    }

    private var subjectCounter: some View {
        let color: Color = switch subjectLength {
        case .ok: Color.secondary.opacity(0.6)
        case .warn: Palette.warning
        case .error: Palette.critical
        }
        return Text("\(draft.summary.count)")
            .appFont(.micro, subjectLength == .ok ? .regular : .semibold, design: .monospaced)
            .foregroundStyle(color)
            .padding(.horizontal, subjectLength == .ok ? 0 : 5).padding(.vertical, 1)
            .background(subjectLength == .ok ? Color.clear : color.opacity(0.14), in: Capsule())
            .help(subjectHelp)
    }

    private var subjectHelp: String {
        switch subjectLength {
        case .ok: "Summary length (aim for 50 or fewer)"
        case .warn: "\(draft.summary.count) characters: summaries over 50 are often truncated in git logs"
        case .error: "\(draft.summary.count) characters: over 72, this will wrap or truncate almost everywhere"
        }
    }

    private var commitMenu: some View {
        Menu {
            Button("Commit & Push") { commit(push: true) }
                .disabled(!canCommit)
            Divider()
            Button("Undo Last Commit") { Task { await store.undoLastCommit() } }
                .disabled(store.headSHA == nil)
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
        .help("More commit actions: Commit & Push (⇧⌘↩), Undo Last Commit (⌥⌘Z)")
    }

    /// Puts the message of an undone commit back into the composer (keeping any text it replaces restorable).
    private func consumeRestoredMessage() {
        guard let message = store.restoredCommitMessage else { return }
        store.restoredCommitMessage = nil
        let hadText = !(draft.summary + draft.details).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if hadText, combined != draft.prefilled { draft.previousMessage = (draft.summary, draft.details) }
        setMessage(message)
        draft.generationNote = nil
        draft.amend = false
        summaryFocused = true
    }

    // MARK: AI generation

    private var generateButton: some View {
        Button(action: toggleGeneration) {
            ZStack {
                if isGenerating {
                    ProgressView().controlSize(.small).scaleEffect(0.65)
                } else {
                    Image(systemName: "sparkles").foregroundStyle(hasChanges ? Palette.accent : Color.secondary)
                }
            }
            .frame(width: 18, height: 18)
        }
        .buttonStyle(.borderless)
        .keyboardShortcut("g", modifiers: [.command, .shift])
        .disabled(!isGenerating && !hasChanges)
        .pointingHandCursor(isGenerating || hasChanges)
        .help(generateHelp)
    }

    private var generateHelp: String {
        if isGenerating { return "Generating commit message… click to cancel (⌘⇧G)" }
        if !hasChanges { return "No changes to describe. Edit or stage some files first." }
        let source = store.status.staged.isEmpty ? "Nothing is staged, so unstaged changes will be used" : "Uses your staged changes"
        return "Generate commit message with \(AISettings.load().provider.displayName) (⌘⇧G). \(source)."
    }

    private var generationFootnote: some View {
        HStack(spacing: 6) {
            Image(systemName: "sparkles").appFont(.micro).foregroundStyle(.tertiary)
            if let note = draft.generationNote {
                Text(note).appFont(.micro).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            if draft.previousMessage != nil {
                Button("Restore previous", action: restorePreviousMessage)
                    .buttonStyle(.borderless).appFont(.micro)
                    .foregroundStyle(Palette.accent)
                    .pointingHandCursor()
                    .help("Put back the message you had before generating")
            }
        }
    }

    private func toggleGeneration() {
        if let task = generationTask { task.cancel(); return }
        let repo = store.repo
        let targetDraft = draft
        let before = (summary: targetDraft.summary, details: targetDraft.details)
        generationTask = Task {
            defer { generationTask = nil }
            do {
                let result = try await CommitMessageGenerator().generate(repo: repo)
                try Task.checkCancellation()
                let hadText = !(before.summary + before.details).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                targetDraft.previousMessage = hadText ? before : nil
                let lines = result.text.components(separatedBy: "\n")
                targetDraft.summary = lines.first ?? ""
                targetDraft.details = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                targetDraft.generationNote = result.note
            } catch is CancellationError {
                // User cancelled; leave the message untouched.
            } catch {
                store.show(error)
            }
        }
    }

    private func restorePreviousMessage() {
        guard let previous = draft.previousMessage else { return }
        draft.summary = previous.summary
        draft.details = previous.details
        draft.previousMessage = nil
        draft.generationNote = nil
    }

    private var combined: String { draft.details.isEmpty ? draft.summary : draft.summary + "\n\n" + draft.details }

    private func setMessage(_ msg: String) {
        let trimmed = msg.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.components(separatedBy: "\n")
        draft.summary = parts.first ?? ""
        draft.details = parts.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        draft.prefilled = combined
    }

    private func prefillAmend() async {
        let targetDraft = draft
        guard let sha = store.headSHA, let c = try? await store.repo.commit(sha) else { return }
        if targetDraft.summary.isEmpty || targetDraft.summary == targetDraft.prefilled {
            let trimmed = c.fullMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            let parts = trimmed.components(separatedBy: "\n")
            targetDraft.summary = parts.first ?? ""
            targetDraft.details = parts.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            targetDraft.prefilled = targetDraft.details.isEmpty ? targetDraft.summary : targetDraft.summary + "\n\n" + targetDraft.details
        }
    }

    private func prefillMerge() {
        let targetDraft = draft
        guard store.status.mergeInProgress, targetDraft.summary.isEmpty else { return }
        let repo = store.repo
        Task {
            guard let dir = try? await repo.raw(["rev-parse", "--git-dir"]).trimmingCharacters(in: .whitespacesAndNewlines) else { return }
            let base = dir.hasPrefix("/") ? URL(fileURLWithPath: dir) : repo.url.appendingPathComponent(dir)
            let file = base.appendingPathComponent("MERGE_MSG")
            if let text = try? String(contentsOf: file, encoding: .utf8) {
                let cleaned = text.components(separatedBy: "\n").filter { !$0.hasPrefix("#") }.joined(separator: "\n")
                if targetDraft.summary.isEmpty {
                    let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
                    let parts = trimmed.components(separatedBy: "\n")
                    targetDraft.summary = parts.first ?? ""
                    targetDraft.details = parts.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    targetDraft.prefilled = targetDraft.details.isEmpty ? targetDraft.summary : targetDraft.summary + "\n\n" + targetDraft.details
                }
            }
        }
    }

    private func commit(push: Bool = false) {
        guard canCommit else { return }
        let targetDraft = draft
        let message = combined.trimmingCharacters(in: .whitespacesAndNewlines)
        let isAmend = targetDraft.amend
        committing = true
        Task {
            let committed = await store.performIndexUpdate(
                isAmend ? "Amending…" : "Committing…",
                success: isAmend ? "Commit amended" : "Committed",
                reload: .full
            ) {
                try await $0.commit(message: message, amend: isAmend)
            }
            committing = false
            if committed {
                targetDraft.summary = ""; targetDraft.details = ""; targetDraft.amend = false; targetDraft.prefilled = nil
                targetDraft.previousMessage = nil; targetDraft.generationNote = nil
                if push { await store.push() }
            }
        }
    }
}

// MARK: - Operation in progress

/// Banner shown while a merge / rebase / cherry-pick / revert is paused.
private struct OperationBanner: View {
    @Bindable var store: RepositoryStore
    let operation: RepoOperation
    @State private var confirmAbort = false

    private var conflictCount: Int { store.status.conflicted.count }
    private var canContinue: Bool { conflictCount == 0 && !store.hasPendingIndexUpdate }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: conflictCount > 0 ? "exclamationmark.triangle.fill" : "arrow.triangle.merge")
                .foregroundStyle(Palette.conflict)
            VStack(alignment: .leading, spacing: 1) {
                Text(operation.inProgressTitle).appFont(.caption, .semibold)
                Text(detail).appFont(.micro).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            GlassGroup(spacing: Spacing.s) {
                HStack(spacing: Spacing.s) {
                    if conflictCount > 0 {
                        Button("Resolve Conflicts") { store.sidebarSelection = .conflicts }
                            .glassButtonStyle()
                            .pointingHandCursor()
                    }
                    if operation.canSkip {
                        Button("Skip") { Task { await store.advanceOperation(.skip) } }
                            .glassButtonStyle()
                            .disabled(store.hasPendingIndexUpdate)
                            .pointingHandCursor(!store.hasPendingIndexUpdate)
                            .help("Drop the current step and move on")
                    }
                    Button("Abort…", role: .destructive) { confirmAbort = true }
                        .glassButtonStyle()
                        .disabled(store.hasPendingIndexUpdate)
                        .pointingHandCursor(!store.hasPendingIndexUpdate)
                    Button("Continue") { Task { await store.advanceOperation(.continue) } }
                        .glassButtonStyle(prominent: true)
                        .disabled(!canContinue)
                        .pointingHandCursor(canContinue)
                        .help(conflictCount > 0 ? "Resolve all conflicts first" : "Continue the \(operation.noun)")
                }
            }
        }
        .controlSize(.small)
        .padding(.horizontal, 12).padding(.vertical, 8)
        .glassCard(cornerRadius: Radius.card)
        .padding(.horizontal, 10).padding(.top, 8).padding(.bottom, 2)
        .confirmationDialog("Abort \(operation.noun)?", isPresented: $confirmAbort, titleVisibility: .visible) {
            Button("Abort \(operation.title)", role: .destructive) { Task { await store.advanceOperation(.abort) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Everything done so far is thrown away and the repository returns to how it was before the \(operation.noun) started.")
        }
    }

    private var detail: String {
        if conflictCount > 0 {
            return "\(conflictCount) file\(conflictCount == 1 ? " has" : "s have") conflicts. Resolve them, then continue."
        }
        switch operation {
        case .merge: return "All conflicts are resolved. Continue to create the merge commit."
        case .rebase: return "No conflicts. Continue to apply the remaining commits."
        case .cherryPick: return "No conflicts. Continue to commit the picked changes."
        case .revert: return "No conflicts. Continue to commit the revert."
        case .am: return "A patch didn’t apply. Fix the files and stage them, then continue, or skip that patch."
        }
    }
}

// MARK: - Stash detail

struct StashDetailView: View {
    @Bindable var store: RepositoryStore
    let stash: Stash

    @State private var files: [CommitFile] = []
    @State private var selected: String?
    @State private var loaded = false
    @State private var confirmDrop = false

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            FixedLeadingSplit(width: Sizing.stashListWidth, trailingMin: Sizing.fileDiffMinWidth,
                              storageKey: "stash.listWidth") {
                if !loaded {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if files.isEmpty {
                    ContentUnavailableView("No Tracked Changes", systemImage: "tray")
                } else {
                    List(files, selection: $selected) { f in
                        HStack(spacing: 8) {
                            FileStatusBadge(status: f.status)
                            VStack(alignment: .leading, spacing: 0) {
                                Text((f.path as NSString).lastPathComponent).lineLimit(1)
                                let dir = (f.path as NSString).deletingLastPathComponent
                                if !dir.isEmpty {
                                    Text(dir).appFont(.micro).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.head)
                                }
                            }
                            Spacer(minLength: 4)
                            HStack(spacing: 4) {
                                if f.additions > 0 { Text("+\(f.additions)").foregroundStyle(Palette.addition) }
                                if f.deletions > 0 { Text("−\(f.deletions)").foregroundStyle(Palette.deletion) }
                            }
                            .appFont(.label, .medium, design: .monospaced)
                        }
                        .tag(f.id)
                    }
                    .listStyle(.inset)
                    .scrollContentBackground(.hidden)
                }
            } trailing: {
                if let path = selected {
                    DiffContentView(repo: store.repo, source: .commit(sha: stash.sha, path: path)).id(path)
                } else {
                    ContentUnavailableView("Select a File", systemImage: "doc.text.magnifyingglass")
                }
            }
        }
        .task(id: stash.sha) {
            let stashSession = store.sessionState.stash
            if let cached = stashSession.filesCacheBySHA[stash.sha] {
                files = cached
                let saved = stashSession.selectedFileBySHA[stash.sha]
                selected = (saved != nil && cached.contains(where: { $0.id == saved })) ? saved : cached.first?.id
                loaded = true
                return
            }
            loaded = false
            let fetched = (try? await store.repo.commitFiles(stash.sha)) ?? []
            stashSession.filesCacheBySHA[stash.sha] = fetched
            files = fetched
            let saved = stashSession.selectedFileBySHA[stash.sha]
            selected = (saved != nil && fetched.contains(where: { $0.id == saved })) ? saved : fetched.first?.id
            loaded = true
        }
        .onChange(of: selected) { _, newValue in
            store.sessionState.stash.selectedFileBySHA[stash.sha] = newValue
        }
        .confirmationDialog("Drop \(stash.ref)?", isPresented: $confirmDrop, titleVisibility: .visible) {
            Button("Drop Stash", role: .destructive) {
                store.sidebarSelection = .history
                Task { await store.dropStash(stash) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("You can restore dropped stashes during this session from the toast or Reflog.") }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "tray.full.fill").appFont(.title).foregroundStyle(Palette.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text(stash.message).appFont(.body, .bold).lineLimit(2)
                Text("\(stash.ref) · \(stash.date.graphDateTime)").appFont(.micro).foregroundStyle(.secondary)
            }
            Spacer()
            GlassGroup(spacing: 8) {
                HStack(spacing: 8) {
                    Button("Apply") {
                        let ref = stash.ref
                        Task { await store.perform("Applying stash…", success: "Stash applied") { try await $0.stashApply(ref) } }
                    }
                    .glassButtonStyle()
                    .pointingHandCursor()
                    Button("Pop") {
                        let ref = stash.ref
                        store.sidebarSelection = .changes
                        Task { await store.perform("Popping stash…", success: "Stash popped") { try await $0.stashPop(ref) } }
                    }
                    .glassButtonStyle(prominent: true)
                    .pointingHandCursor()
                    Button("Drop", role: .destructive) { confirmDrop = true }
                        .glassButtonStyle()
                        .pointingHandCursor()
                }
            }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
    }
}

// MARK: - Split

/// Two panes with a draggable divider where only the leading pane has a width of its own.
///
/// Used instead of `HSplitView`: that wraps each pane in its own hosting view and re-proposes sizes to both on every
/// layout, so opening / closing the sidebar (which resizes this whole screen on every animation frame) re-laid out the
/// file list and the commit composer (a `List`, a `TextEditor` and glass controls) each frame. Here the leading pane
/// is always proposed the same fixed width, so SwiftUI reuses its layout and only the trailing pane follows the window.
private struct FixedLeadingSplit<Leading: View, Trailing: View>: View {
    let width: (min: CGFloat, ideal: CGFloat, max: CGFloat)
    let trailingMin: CGFloat
    @AppStorage private var stored: Double
    @State private var dragStart: Double?
    private let leading: Leading
    private let trailing: Trailing

    init(width: (min: CGFloat, ideal: CGFloat, max: CGFloat), trailingMin: CGFloat, storageKey: String,
         @ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing) {
        self.width = width
        self.trailingMin = trailingMin
        _stored = AppStorage(wrappedValue: Double(width.ideal), storageKey)
        self.leading = leading()
        self.trailing = trailing()
    }

    private var leadingWidth: CGFloat { min(width.max, max(width.min, CGFloat(stored))) }

    var body: some View {
        HStack(spacing: 0) {
            leading
                .frame(width: leadingWidth)
                .frame(maxHeight: .infinity)
            handle
                .zIndex(1)   // above both panes, so the whole grab area (which overlaps them) takes the drag
            trailing
                .frame(minWidth: trailingMin, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    /// A 1pt separator with a wider hit area for dragging.
    private var handle: some View {
        Rectangle()
            .fill(Color(nsColor: .separatorColor))
            .frame(width: 1)
            .frame(maxHeight: .infinity)
            .overlay {
                Color.clear
                    .frame(width: 9)
                    .contentShape(Rectangle())
                    .columnResizeCursor()
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { drag in
                                let start = dragStart ?? Double(leadingWidth)
                                dragStart = start
                                let next = min(Double(width.max), max(Double(width.min), start + drag.translation.width))
                                if next != stored { stored = next }
                            }
                            .onEnded { _ in dragStart = nil }
                    )
            }
    }
}
