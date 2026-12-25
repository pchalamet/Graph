import SwiftUI

struct InteractiveRebaseRequest: Identifiable, Equatable {
    enum Preset: Equatable {
        /// Standard interactive rebase of every commit after `baseSHA` (or `--root` if `nil`).
        case interactive(baseSHA: String?)
        /// Pre-selects `commitSHA` with `.reword` and focuses its message editor.
        case reword(commitSHA: String, baseSHA: String?)
        /// Pre-selects `commitSHA` with `.squash` into its parent.
        case squash(commitSHA: String, baseSHA: String?)
        /// Pre-selects `commitSHA` with `.drop`.
        case drop(commitSHA: String, baseSHA: String?)
    }

    let id = UUID()
    let preset: Preset

    var baseSHA: String? {
        switch preset {
        case .interactive(let b), .reword(_, let b), .squash(_, let b), .drop(_, let b): b
        }
    }

    var focusedCommitSHA: String? {
        switch preset {
        case .interactive: nil
        case .reword(let sha, _), .squash(let sha, _), .drop(let sha, _): sha
        }
    }
}

/// Visual interactive rebase editor: reorder, pick, reword, squash, fixup, and drop commits cleanly.
struct InteractiveRebaseSheet: View {
    @Bindable var store: RepositoryStore
    let request: InteractiveRebaseRequest
    @Environment(\.dismiss) private var dismiss

    @State private var entries: [RebaseEntry] = []
    @State private var selectedID: String?
    @State private var publishedSHAs: Set<String> = []
    @State private var autostash = false
    @State private var isLoading = true
    @State private var isSubmitting = false
    @State private var errorMessage: String?

    @State private var summaryDraft = ""
    @State private var bodyDraft = ""
    @FocusState private var summaryFocused: Bool

    private var plan: InteractiveRebasePlan {
        InteractiveRebasePlan(onto: request.baseSHA, entries: entries, autostash: autostash)
    }

    private var validationError: InteractiveRebasePlan.ValidationError? {
        isLoading ? nil : plan.validate()
    }

    private var selectedIndex: Int? {
        guard let selectedID else { return nil }
        return entries.firstIndex { $0.id == selectedID }
    }

    private var hasDirtyWorkingTree: Bool { !store.status.isClean }

    private var canStart: Bool {
        !isLoading && !isSubmitting && validationError == nil && (!hasDirtyWorkingTree || autostash)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()
            if isLoading {
                ProgressView("Loading commits…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                notices
                HSplitView {
                    commitListPane
                        .frame(minWidth: 360, idealWidth: 430, maxWidth: 540)
                    inspectorPane
                        .frame(minWidth: 280, maxWidth: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer
        }
        .frame(width: 780, height: 540)
        .background(Palette.surface)
        .interactiveDismissDisabled(isSubmitting)
        .task { await load() }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: Spacing.l) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Interactive Rebase")
                    .appFont(.title, .semibold)
                if let onto = request.baseSHA {
                    Text("Replaying commits on top of \(String(onto.prefix(8))) (oldest applied first)")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Replaying commits from repository root (oldest applied first)")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer()
            if !entries.isEmpty {
                Text(plan.summaryText)
                    .appFont(.caption, .medium)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, Spacing.m)
                    .padding(.vertical, Spacing.xs)
                    .glassCapsule()
            }
        }
        .padding(.horizontal, Spacing.huge)
        .padding(.vertical, Spacing.xl)
    }

    @ViewBuilder
    private var notices: some View {
        VStack(spacing: Spacing.s) {
            if !publishedSHAs.isEmpty {
                SheetNotice(
                    kind: .warning,
                    message: "\(publishedSHAs.count) commit\(publishedSHAs.count == 1 ? "" : "s") in this range already exist on a remote. Rewriting history will require Force Push (with Lease)."
                )
            }
            if hasDirtyWorkingTree && !autostash {
                SheetNotice(
                    kind: .info,
                    message: "You have uncommitted changes. Enable “Auto-stash uncommitted changes” below, or commit/stash them first."
                )
            }
            if let validationError {
                SheetNotice(kind: .error, message: validationError.description)
            }
            if let errorMessage {
                SheetNotice(kind: .error, message: errorMessage)
            }
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.top, (!publishedSHAs.isEmpty || (hasDirtyWorkingTree && !autostash) || validationError != nil || errorMessage != nil) ? Spacing.m : 0)
        .padding(.bottom, (!publishedSHAs.isEmpty || (hasDirtyWorkingTree && !autostash) || validationError != nil || errorMessage != nil) ? Spacing.s : 0)
    }

    // MARK: Left list

    private var commitListPane: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Commits (\(entries.count))")
                    .appFont(.caption, .semibold)
                    .foregroundStyle(.secondary)
                Spacer()
                Text("Drag to reorder · P R S F D")
                    .appFont(.micro)
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.s)
            Divider()

            List(selection: $selectedID) {
                ForEach($entries) { $entry in
                    RebaseEntryRow(
                        entry: $entry,
                        isPublished: publishedSHAs.contains(entry.id),
                        isSelected: selectedID == entry.id,
                        canMoveUp: entries.first?.id != entry.id,
                        canMoveDown: entries.last?.id != entry.id,
                        onMoveUp: { moveEntry(entry.id, delta: -1) },
                        onMoveDown: { moveEntry(entry.id, delta: 1) }
                    )
                    .tag(entry.id)
                    .listRowInsets(EdgeInsets(top: 3, leading: 6, bottom: 3, trailing: 6))
                }
                .onMove { source, destination in
                    entries.move(fromOffsets: source, toOffset: destination)
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .onChange(of: selectedID) { _, _ in syncDraftFromSelection() }
            .onKeyPress(characters: CharacterSet(charactersIn: "prsfdPRSFD")) { press in
                guard !summaryFocused, let idx = selectedIndex else { return .ignored }
                switch press.characters.lowercased() {
                case "p": entries[idx].action = .pick
                case "r": entries[idx].action = .reword; summaryFocused = true
                case "s": entries[idx].action = .squash
                case "f": entries[idx].action = .fixup
                case "d": entries[idx].action = .drop
                default: return .ignored
                }
                return .handled
            }
        }
    }

    // MARK: Right inspector / message editor

    @ViewBuilder
    private var inspectorPane: some View {
        if let idx = selectedIndex {
            let entry = entries[idx]
            VStack(alignment: .leading, spacing: Spacing.l) {
                HStack(spacing: Spacing.m) {
                    Text(entry.shortSHA)
                        .appFont(.control, .semibold, design: .monospaced)
                        .padding(.horizontal, 7).padding(.vertical, 2)
                        .background(Palette.accent.opacity(0.14), in: Capsule())
                        .foregroundStyle(Palette.accent)
                    Text(entry.authorName)
                        .appFont(.control, .medium)
                        .lineLimit(1)
                    Spacer()
                    Text(entry.date.graphDateTime)
                        .appFont(.micro)
                        .foregroundStyle(.secondary)
                }

                Picker("Action", selection: Binding(
                    get: { entries[idx].action },
                    set: { newAction in
                        entries[idx].action = newAction
                        if newAction == .reword { summaryFocused = true }
                    }
                )) {
                    ForEach(RebaseAction.allCases) { act in
                        Text(act.title).tag(act)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text(entry.action.summary)
                    .appFont(.detail)
                    .foregroundStyle(.secondary)

                Divider()

                if entry.action == .drop {
                    ContentUnavailableView(
                        "Commit Will Be Dropped",
                        systemImage: "trash",
                        description: Text("Changes from \(entry.shortSHA) will be removed from the rebased branch.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if entry.action == .fixup {
                    ContentUnavailableView(
                        "Message Discarded (Fixup)",
                        systemImage: "arrow.turn.left.up",
                        description: Text("Changes from \(entry.shortSHA) fold into the previous commit while keeping that commit’s message.")
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    messageEditor(for: idx)
                }
            }
            .padding(Spacing.xl)
        } else {
            ContentUnavailableView("Select a Commit", systemImage: "list.bullet.rectangle")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func messageEditor(for idx: Int) -> some View {
        let isEditable = entries[idx].action == .reword || entries[idx].action == .squash
        return VStack(alignment: .leading, spacing: Spacing.m) {
            HStack {
                Text(entries[idx].action == .squash ? "Message Contributed to Squash" : "Commit Message")
                    .appFont(.caption, .semibold)
                    .foregroundStyle(.secondary)
                Spacer()
                if !isEditable {
                    Button("Switch to Reword to Edit") {
                        entries[idx].action = .reword
                        summaryFocused = true
                    }
                    .glassButtonStyle()
                    .controlSize(.small)
                    .pointingHandCursor()
                } else {
                    Text("\(summaryDraft.count)")
                        .appFont(.micro, .medium, design: .monospaced)
                        .foregroundStyle(summaryDraft.count > 72 ? Palette.critical : (summaryDraft.count > 50 ? Palette.warning : .secondary))
                }
            }

            TextField("Summary", text: $summaryDraft)
                .textFieldStyle(.roundedBorder)
                .appFont(.body, .medium)
                .focused($summaryFocused)
                .disabled(!isEditable || isSubmitting)
                .onChange(of: summaryDraft) { _, _ in commitDraftToEntry(idx) }

            TextEditor(text: $bodyDraft)
                .appFont(.control)
                .scrollContentBackground(.hidden)
                .padding(Spacing.s)
                .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .disabled(!isEditable || isSubmitting)
                .onChange(of: bodyDraft) { _, _ in commitDraftToEntry(idx) }
                .frame(maxHeight: .infinity)
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: Spacing.m) {
            Toggle("Auto-stash uncommitted changes", isOn: $autostash)
                .toggleStyle(.checkbox)
                .appFont(.control)
                .disabled(isSubmitting)

            if isSubmitting {
                SheetProgress(label: "Rebasing…")
            }

            Spacer()

            GlassGroup(spacing: Spacing.m) {
                HStack(spacing: Spacing.m) {
                    Button("Cancel") { dismiss() }
                        .glassButtonStyle()
                        .keyboardShortcut(.cancelAction)
                        .disabled(isSubmitting)
                        .pointingHandCursor(!isSubmitting)

                    Button("Start Rebase") { startRebase() }
                        .glassButtonStyle(prominent: true)
                        .disabled(!canStart)
                        .pointingHandCursor(canStart)
                }
            }
        }
        .padding(.horizontal, Spacing.huge)
        .padding(.vertical, Spacing.l)
    }

    // MARK: Data & actions

    private func load() async {
        isLoading = true
        errorMessage = nil
        autostash = hasDirtyWorkingTree
        do {
            let commits = try await store.repo.rebaseableCommits(onto: request.baseSHA)
            let published = try await store.repo.publishedSHAs(among: commits.map(\.id))
            var built = commits.map { RebaseEntry(commit: $0) }
            switch request.preset {
            case .interactive:
                break
            case .reword(let sha, _):
                if let i = built.firstIndex(where: { $0.id == sha }) { built[i].action = .reword }
            case .squash(let sha, _):
                if let i = built.firstIndex(where: { $0.id == sha }) { built[i].action = .squash }
            case .drop(let sha, _):
                if let i = built.firstIndex(where: { $0.id == sha }) { built[i].action = .drop }
            }
            entries = built
            publishedSHAs = published
            selectedID = request.focusedCommitSHA ?? built.first?.id
            syncDraftFromSelection()
            isLoading = false
            if case .reword = request.preset { summaryFocused = true }
        } catch {
            errorMessage = error.localizedDescription
            isLoading = false
        }
    }

    private func syncDraftFromSelection() {
        guard let idx = selectedIndex else {
            summaryDraft = ""; bodyDraft = ""; return
        }
        let msg = entries[idx].effectiveMessage
        let lines = msg.components(separatedBy: "\n")
        summaryDraft = lines.first ?? ""
        bodyDraft = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func commitDraftToEntry(_ idx: Int) {
        guard entries.indices.contains(idx),
              entries[idx].action == .reword || entries[idx].action == .squash else { return }
        let trimmedBody = bodyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        let combined = trimmedBody.isEmpty ? summaryDraft : "\(summaryDraft)\n\n\(trimmedBody)"
        if combined != entries[idx].originalMessage {
            entries[idx].editedMessage = combined
        } else {
            entries[idx].editedMessage = nil
        }
    }

    private func moveEntry(_ id: String, delta: Int) {
        guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
        let target = idx + delta
        guard entries.indices.contains(target) else { return }
        entries.swapAt(idx, target)
    }

    private func startRebase() {
        guard canStart else { return }
        errorMessage = nil
        isSubmitting = true
        let currentPlan = plan
        Task {
            do {
                try await store.runInteractiveRebase(currentPlan)
                isSubmitting = false
                dismiss()
            } catch {
                isSubmitting = false
                // If git paused on conflicts, dismiss so the user resolves them in Conflicts / OperationBanner.
                if store.status.operation == .rebase && !store.status.conflicted.isEmpty {
                    dismiss()
                } else {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}

private struct RebaseEntryRow: View {
    @Binding var entry: RebaseEntry
    let isPublished: Bool
    let isSelected: Bool
    let canMoveUp: Bool
    let canMoveDown: Bool
    let onMoveUp: () -> Void
    let onMoveDown: () -> Void

    private var actionColor: Color {
        switch entry.action {
        case .pick: Palette.accent
        case .reword: Palette.modification
        case .squash: Palette.addition
        case .fixup: Palette.rebaseFixup
        case .drop: Palette.deletion
        }
    }

    var body: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: "line.3.horizontal")
                .appFont(.micro)
                .foregroundStyle(.tertiary)

            if entry.action.foldsIntoPrevious {
                Image(systemName: "arrow.turn.left.up")
                    .appFont(.micro, .semibold)
                    .foregroundStyle(actionColor)
            }

            Menu {
                ForEach(RebaseAction.allCases) { act in
                    Button {
                        entry.action = act
                    } label: {
                        if entry.action == act { Label(act.title, systemImage: "checkmark") }
                        else { Text(act.title) }
                    }
                }
            } label: {
                Text(entry.action.title)
                    .appFont(.micro, .semibold)
                    .foregroundStyle(actionColor)
                    .frame(width: 56)
                    .padding(.vertical, 2)
                    .background(actionColor.opacity(0.14), in: Capsule())
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()

            VStack(alignment: .leading, spacing: 1) {
                Text(entry.effectiveMessage.components(separatedBy: "\n").first ?? entry.originalSubject)
                    .appFont(.row, entry.action == .drop ? .regular : .medium)
                    .strikethrough(entry.action == .drop)
                    .foregroundStyle(entry.action == .drop ? .tertiary : .primary)
                    .lineLimit(1)
                HStack(spacing: Spacing.s) {
                    Text(entry.shortSHA)
                        .appFont(.micro, design: .monospaced)
                        .foregroundStyle(.secondary)
                    Text(entry.authorName)
                        .appFont(.micro)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                    if isPublished {
                        Image(systemName: "cloud")
                            .appFont(.nano)
                            .foregroundStyle(Palette.warning)
                            .help("Already pushed to a remote")
                    }
                }
            }

            Spacer(minLength: 4)

            if isSelected {
                HStack(spacing: 2) {
                    Button(action: onMoveUp) {
                        Image(systemName: "chevron.up").appFont(.micro)
                    }
                    .buttonStyle(.borderless)
                    .disabled(!canMoveUp)
                    .help("Move commit earlier")
                    .accessibilityLabel("Move commit up")
                    Button(action: onMoveDown) {
                        Image(systemName: "chevron.down").appFont(.micro)
                    }
                    .buttonStyle(.borderless)
                    .disabled(!canMoveDown)
                    .help("Move commit later")
                    .accessibilityLabel("Move commit down")
                }
            }
        }
        .padding(.vertical, 3)
        .padding(.leading, entry.action.foldsIntoPrevious ? Spacing.l : 0)
        .opacity(entry.action == .drop ? 0.65 : 1)
    }
}
