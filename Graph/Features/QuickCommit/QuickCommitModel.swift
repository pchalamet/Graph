import Foundation
import Observation

/// State and actions for a single Quick Commit session inside the floating panel.
@MainActor
@Observable
final class QuickCommitModel {
    enum StagingMode: Equatable {
        /// Git index is empty: files are selected locally and staged only when committing (Esc leaves index clean).
        case batch
        /// Git index already has staged entries: respects real git staging directly.
        case index
    }

    // Repositories
    private(set) var candidates: [DirtyRepoSummary] = []
    private(set) var activeRepo: GitRepository?
    private(set) var status = WorkingTreeStatus()
    private(set) var headSHA: String?
    private(set) var isScanningRepos = false
    private(set) var isLoadingStatus = false

    // File selection & diff
    private(set) var stagingMode: StagingMode = .batch
    private(set) var selectedBatchPaths: Set<String> = []
    var focusedFileID: String?
    private(set) var diffRefresh = 0

    // Composer & AI
    var summary = ""
    var details = ""
    private(set) var amend = false
    private(set) var isCommitting = false
    private(set) var committingLabel = ""
    private(set) var generationNote: String?
    private(set) var isMessageStale = false
    private(set) var previousMessage: (summary: String, details: String)?
    private(set) var lastActionWasCommit = false
    /// Short 1–2 sentence overview of pending changes shown at the top of Quick Commit.
    private(set) var changeSummary: String?
    var isSummaryDismissed = false
    /// AI-suggested atomic commit groups when multiple logical tasks are detected.
    private(set) var splitGroups: [AICommitGroup] = []
    private(set) var activeSplitGroupID: String?
    private(set) var isGenerating = false
    private(set) var isSplitting = false
    var errorMessage: String?
    var statusBanner: String?
    var confirmForcePushAmend = false
    var confirmUndoPublishedCommit = false

    @ObservationIgnored private var amendPrefilledMessage: String?
    @ObservationIgnored private var fullCommitMessageBackup: String?

    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var generationTask: Task<Void, Never>?
    @ObservationIgnored private var generationToken = 0
    @ObservationIgnored private var lastCandidateURLs: [URL] = []

    // Test / integration seams
    @ObservationIgnored var autoGenerateEnabled: () -> Bool = { QuickCommitSettings.autoGeneratesAI() }
    @ObservationIgnored var showAISummaryEnabled: () -> Bool = { QuickCommitSettings.showsAISummary() }
    @ObservationIgnored var closeAfterCommit: () -> Bool = { QuickCommitSettings.closesAfterCommit() }
    /// Optional legacy seam for tests that only stub plain commit message generation.
    @ObservationIgnored var generateMessageHandler: ((GitRepository, Set<String>?) async throws -> GeneratedCommitMessage)? = nil
    /// Optional seam for Phase 3 tests that stub unified AI review + split commit analysis.
    @ObservationIgnored var analyzeReviewHandler: ((GitRepository, [String], Set<String>?, Bool) async throws -> QuickCommitAIReview)? = nil
    @ObservationIgnored var onDidMutateRepo: ((URL) -> Void)? = { url in
        WorkspaceStore.shared.repoDidMutateExternally(url: url)
    }
    @ObservationIgnored var onRequestClose: (() -> Void)?

    /// Ordered file list displayed in the left column and traversed by ↑/↓.
    var displayFiles: [FileChange] {
        switch stagingMode {
        case .batch: status.unstaged
        case .index: status.staged + status.unstaged
        }
    }

    var focusedFile: FileChange? {
        guard let focusedFileID else { return nil }
        return displayFiles.first { $0.id == focusedFileID }
    }

    var hasAnyChanges: Bool {
        !status.staged.isEmpty || !status.unstaged.isEmpty
    }

    var selectedCommitFileCount: Int {
        switch stagingMode {
        case .batch:
            return status.unstaged.filter { selectedBatchPaths.contains($0.path) }.count
        case .index:
            return status.staged.count
        }
    }

    var canGenerateMessage: Bool {
        guard activeRepo != nil, !isCommitting, status.conflicted.isEmpty else { return false }
        switch stagingMode {
        case .batch: return selectedCommitFileCount > 0
        case .index: return !status.staged.isEmpty || !status.unstaged.isEmpty
        }
    }

    var canSplitWithAI: Bool {
        activeRepo != nil
            && stagingMode == .batch
            && status.unstaged.count >= 2
            && !isCommitting
            && status.conflicted.isEmpty
            && status.operation == nil
    }

    var activeSplitGroup: AICommitGroup? {
        guard let activeSplitGroupID else { return nil }
        return splitGroups.first { $0.id == activeSplitGroupID }
    }

    var folderGroups: [FolderGroup] {
        stagingMode == .batch ? FileGrouping.folderGroups(for: status.unstaged) : []
    }

    var statusGroups: [FolderGroup] {
        stagingMode == .batch ? FileGrouping.statusGroups(for: status.unstaged) : []
    }

    var showsSummaryBanner: Bool {
        showAISummaryEnabled() && !isSummaryDismissed && changeSummary != nil
    }

    var canAmend: Bool {
        activeRepo != nil && headSHA != nil && !status.mergeInProgress
    }

    var canUndoLastCommit: Bool {
        activeRepo != nil && headSHA != nil && !isCommitting && status.operation == nil
    }

    var canCommit: Bool {
        let hasMessage = !summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasContent = selectedCommitFileCount > 0 || amend || status.mergeInProgress
        return activeRepo != nil && hasMessage && hasContent && !isCommitting && status.conflicted.isEmpty
    }

    var commitButtonTitle: String {
        if isCommitting { return committingLabel.isEmpty ? "Committing…" : committingLabel }
        if status.mergeInProgress { return "Commit Merge" }
        let verb = amend ? "Amend" : "Commit"
        switch stagingMode {
        case .index:
            return amend ? "Amend Commit" : "Commit"
        case .batch:
            let total = status.unstaged.count
            let count = selectedCommitFileCount
            if total > 0 && count == total { return "Stage All & \(verb)" }
            if count > 0 { return "Stage \(count) & \(verb)" }
            return amend ? "Amend Commit" : "Commit"
        }
    }

    var combinedMessage: String {
        let s = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let d = details.trimmingCharacters(in: .whitespacesAndNewlines)
        return d.isEmpty ? s : s + "\n\n" + d
    }

    var currentDraftMessage: String? {
        let msg = combinedMessage
        return msg.isEmpty ? nil : msg
    }

    var hasDraftText: Bool {
        !(summary + details).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: - Loading

    func load(explicitRepoURL: URL? = nil, candidateURLs: [URL]) {
        cancelPendingWork()
        errorMessage = nil
        statusBanner = nil
        confirmForcePushAmend = false
        confirmUndoPublishedCommit = false
        lastCandidateURLs = candidateURLs

        loadTask = Task { [weak self] in
            guard let self else { return }
            await self.performLoad(explicitRepoURL: explicitRepoURL, candidateURLs: candidateURLs)
        }
    }

    func refresh() {
        guard let repo = activeRepo else {
            load(explicitRepoURL: nil, candidateURLs: lastCandidateURLs)
            return
        }
        errorMessage = nil
        loadTask?.cancel()
        loadTask = Task { [weak self] in
            guard let self else { return }
            await self.reloadStatus(for: repo, preserveSelection: true, allowAutoGenerate: false)
            await self.refreshCandidatesOnly()
        }
    }

    func switchRepository(to url: URL) {
        let targetCanonical = GitRepository.canonicalPath(url.path)
        if let activeRepo, GitRepository.canonicalPath(activeRepo.url.path) == targetCanonical {
            return
        }
        cancelPendingWork()
        resetComposer()
        errorMessage = nil
        statusBanner = nil

        loadTask = Task { [weak self] in
            guard let self else { return }
            await self.openAndLoad(url: url, allowAutoGenerate: true)
        }
    }

    func cancelPendingWork() {
        loadTask?.cancel()
        loadTask = nil
        cancelGeneration()
    }

    private func performLoad(explicitRepoURL: URL?, candidateURLs: [URL]) async {
        isScanningRepos = true
        defer { isScanningRepos = false }

        if let explicitRepoURL {
            // Open the requested repository immediately while populating the switcher list concurrently.
            let allCandidates = [explicitRepoURL] + candidateURLs
            async let scanned = DirtyRepoScanner.scan(candidates: allCandidates)
            await openAndLoad(url: explicitRepoURL, allowAutoGenerate: true)
            let list = await scanned
            guard !Task.isCancelled else { return }
            candidates = list
            return
        }

        let scanned = await DirtyRepoScanner.scan(candidates: candidateURLs)
        guard !Task.isCancelled else { return }
        candidates = scanned

        if let best = scanned.first {
            let sameRepo = activeRepo.map { GitRepository.canonicalPath($0.url.path) == best.canonicalPath } ?? false
            await openAndLoad(url: best.url, allowAutoGenerate: !sameRepo || !hasDraftText)
        } else {
            activeRepo = nil
            status = WorkingTreeStatus()
            selectedBatchPaths = []
            focusedFileID = nil
        }
    }

    private func openAndLoad(url: URL, allowAutoGenerate: Bool) async {
        isLoadingStatus = true
        defer { isLoadingStatus = false }

        do {
            let repo = try await GitRepository.open(url)
            guard !Task.isCancelled else { return }
            let changedRepo = activeRepo.map { GitRepository.canonicalPath($0.url.path) != GitRepository.canonicalPath(repo.url.path) } ?? true
            activeRepo = repo
            if changedRepo {
                resetComposer()
            }
            await reloadStatus(for: repo, preserveSelection: !changedRepo, allowAutoGenerate: allowAutoGenerate)
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    func reloadStatus(for repo: GitRepository, preserveSelection: Bool, allowAutoGenerate: Bool) async {
        isLoadingStatus = true
        defer { isLoadingStatus = false }

        do {
            async let nextStatusTask = repo.status()
            async let headTask = repo.headSHA()
            let nextStatus = try await nextStatusTask
            let nextHead = try? await headTask
            guard !Task.isCancelled else { return }
            headSHA = nextHead
            if headSHA == nil {
                amend = false
                amendPrefilledMessage = nil
            }
            applyStatus(nextStatus, preserveSelection: preserveSelection)
            diffRefresh += 1

            if allowAutoGenerate,
               autoGenerateEnabled(),
               !hasDraftText,
               !amend,
               canGenerateMessage,
               nextStatus.operation == nil {
                startGeneration()
            }
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
    }

    /// Updates staging mode, selection, and focused file from a fresh `WorkingTreeStatus`.
    func applyStatus(_ next: WorkingTreeStatus, preserveSelection: Bool) {
        let oldMode = stagingMode
        let previousFile = preserveSelection ? focusedFile : nil
        status = next

        if !next.staged.isEmpty {
            stagingMode = .index
            selectedBatchPaths = []
            splitGroups = []
            activeSplitGroupID = nil
        } else {
            stagingMode = .batch
            let validPaths = Set(next.unstaged.map(\.path))
            if preserveSelection && oldMode == .batch && !selectedBatchPaths.isEmpty {
                let kept = selectedBatchPaths.intersection(validPaths)
                selectedBatchPaths = kept.isEmpty ? validPaths : kept
            } else {
                selectedBatchPaths = validPaths
            }
            pruneSplitGroups(validPaths: validPaths)
        }

        if next.isClean {
            changeSummary = nil
            splitGroups = []
            activeSplitGroupID = nil
            fullCommitMessageBackup = nil
        }

        reconcileFocusedFile(previousFile: previousFile)
    }

    private func reconcileFocusedFile(previousFile: FileChange? = nil) {
        let files = displayFiles
        if let current = focusedFileID, files.contains(where: { $0.id == current }) {
            return
        }
        focusedFileID = previousFile.flatMap { alternateDiffFile(for: $0)?.id } ?? files.first?.id
    }

    private func refreshCandidatesOnly() async {
        var urls = lastCandidateURLs
        if let active = activeRepo?.url {
            urls.insert(active, at: 0)
        }
        let scanned = await DirtyRepoScanner.scan(candidates: urls)
        guard !Task.isCancelled else { return }
        candidates = scanned
    }

    // MARK: - Selection & Staging

    func isSelected(_ file: FileChange) -> Bool {
        switch stagingMode {
        case .batch: return selectedBatchPaths.contains(file.path)
        case .index: return file.staged
        }
    }

    func toggleSelection(_ file: FileChange) {
        errorMessage = nil
        switch stagingMode {
        case .batch:
            if selectedBatchPaths.contains(file.path) {
                selectedBatchPaths.remove(file.path)
            } else {
                selectedBatchPaths.insert(file.path)
            }
            activeSplitGroupID = nil
            markMessageStaleIfNeeded()
        case .index:
            guard let repo = activeRepo else { return }
            let path = file.path
            let wasStaged = file.staged
            Task { [weak self] in
                guard let self else { return }
                do {
                    if wasStaged {
                        try await repo.unstage([path])
                    } else {
                        try await repo.stage([path])
                    }
                    self.onDidMutateRepo?(repo.url)
                    self.markMessageStaleIfNeeded()
                    await self.reloadStatus(for: repo, preserveSelection: true, allowAutoGenerate: false)
                } catch {
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func toggleAllSelection() {
        errorMessage = nil
        switch stagingMode {
        case .batch:
            let all = Set(status.unstaged.map(\.path))
            if selectedBatchPaths == all {
                selectedBatchPaths.removeAll()
            } else {
                selectedBatchPaths = all
            }
            activeSplitGroupID = nil
            markMessageStaleIfNeeded()
        case .index:
            guard let repo = activeRepo else { return }
            let shouldUnstageAll = status.unstaged.isEmpty && !status.staged.isEmpty
            Task { [weak self] in
                guard let self else { return }
                do {
                    if shouldUnstageAll {
                        try await repo.unstageAll()
                    } else {
                        try await repo.stageAll()
                    }
                    self.onDidMutateRepo?(repo.url)
                    self.markMessageStaleIfNeeded()
                    await self.reloadStatus(for: repo, preserveSelection: true, allowAutoGenerate: false)
                } catch {
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    func moveFocus(delta: Int) {
        let files = displayFiles
        guard !files.isEmpty else { return }
        guard let current = focusedFileID,
              let idx = files.firstIndex(where: { $0.id == current }) else {
            focusedFileID = files.first?.id
            return
        }
        let next = min(max(idx + delta, 0), files.count - 1)
        focusedFileID = files[next].id
    }

    func toggleFocusedFile() {
        guard let focusedFile else { return }
        toggleSelection(focusedFile)
    }

    func alternateDiffFile(for file: FileChange) -> FileChange? {
        let otherChanges = file.staged ? status.unstaged : status.staged
        return otherChanges.first { $0.path == file.path }
    }

    func switchFocusedDiff() -> Bool {
        guard !isLoadingStatus, let focusedFile, let alternate = alternateDiffFile(for: focusedFile) else { return false }
        focusedFileID = alternate.id
        return true
    }

    func diffSource(for file: FileChange) -> DiffSource {
        file.staged ? .staged(path: file.path) : .workingTree(path: file.path)
    }

    // MARK: - Split Groups & Folder Quick-Select

    func selectSplitGroup(_ group: AICommitGroup?) {
        guard stagingMode == .batch else { return }
        errorMessage = nil

        if let group {
            if activeSplitGroupID == nil && hasDraftText {
                fullCommitMessageBackup = combinedMessage
            }
            let validPaths = Set(status.unstaged.map(\.path))
            let targetPaths = group.pathSet.intersection(validPaths)
            guard !targetPaths.isEmpty else { return }

            activeSplitGroupID = group.id
            selectedBatchPaths = targetPaths
            setDraftMessage(group.commitMessage)
            generationNote = "Split group: \(group.title) (\(targetPaths.count) file\(targetPaths.count == 1 ? "" : "s"))"
            isMessageStale = false

            if let firstFile = status.unstaged.first(where: { targetPaths.contains($0.path) }) {
                focusedFileID = firstFile.id
            }
        } else {
            activeSplitGroupID = nil
            selectedBatchPaths = Set(status.unstaged.map(\.path))
            if let full = fullCommitMessageBackup, !full.isEmpty {
                setDraftMessage(full)
                generationNote = "All changes (\(selectedBatchPaths.count) files)"
                isMessageStale = false
            } else {
                markMessageStaleIfNeeded()
            }
            reconcileFocusedFile()
        }
    }

    func selectQuickGroup(paths: Set<String>) {
        guard stagingMode == .batch else { return }
        let validPaths = Set(status.unstaged.map(\.path))
        let target = paths.intersection(validPaths)
        guard !target.isEmpty else { return }

        activeSplitGroupID = nil
        selectedBatchPaths = target
        if let firstFile = status.unstaged.first(where: { target.contains($0.path) }) {
            focusedFileID = firstFile.id
        }
        markMessageStaleIfNeeded()
    }

    private func pruneSplitGroups(validPaths: Set<String>) {
        guard !splitGroups.isEmpty else { return }
        let updated = splitGroups.compactMap { group -> AICommitGroup? in
            let remaining = group.paths.filter { validPaths.contains($0) }
            guard !remaining.isEmpty else { return nil }
            return AICommitGroup(id: group.id, title: group.title, paths: remaining, commitMessage: group.commitMessage)
        }
        splitGroups = updated
        if let activeID = activeSplitGroupID, !updated.contains(where: { $0.id == activeID }) {
            activeSplitGroupID = nil
        }
    }

    // MARK: - AI Commit Message & Review

    func toggleGeneration() {
        if generationTask != nil {
            cancelGeneration()
            return
        }
        startGeneration(forceSplit: false)
    }

    private func cancelGeneration() {
        generationToken &+= 1
        generationTask?.cancel()
        generationTask = nil
        isGenerating = false
        isSplitting = false
    }

    func requestSplitWithAI() {
        guard canSplitWithAI else { return }
        startGeneration(forceSplit: true)
    }

    func startGeneration(forceSplit: Bool = false) {
        guard let repo = activeRepo else { return }
        guard forceSplit ? canSplitWithAI : canGenerateMessage else { return }

        cancelGeneration()
        let token = generationToken
        errorMessage = nil
        isMessageStale = false
        isGenerating = true
        isSplitting = forceSplit

        let before = (summary: summary, details: details)
        let validPaths: [String]
        let onlyPaths: Set<String>?
        if stagingMode == .batch {
            validPaths = status.unstaged.map(\.path)
            if forceSplit {
                onlyPaths = Set(validPaths)
            } else {
                onlyPaths = selectedBatchPaths
            }
        } else {
            validPaths = status.staged.isEmpty ? status.unstaged.map(\.path) : status.staged.map(\.path)
            onlyPaths = nil
        }

        let useUnifiedReview = forceSplit || analyzeReviewHandler != nil || (showAISummaryEnabled() && generateMessageHandler == nil)

        generationTask = Task { [weak self] in
            guard let self else { return }
            defer {
                if self.generationToken == token {
                    self.generationTask = nil
                    self.isGenerating = false
                    self.isSplitting = false
                }
            }
            do {
                if useUnifiedReview {
                    let review: QuickCommitAIReview
                    if let customReview = self.analyzeReviewHandler {
                        review = try await customReview(repo, validPaths, onlyPaths, forceSplit)
                    } else {
                        review = try await QuickCommitAIAnalyzer().analyze(
                            repo: repo,
                            validPaths: validPaths,
                            onlyPaths: onlyPaths,
                            forceSplit: forceSplit
                        )
                    }
                    try Task.checkCancellation()
                    self.applyAIReview(review, previousDraft: before, autoSelectFirstGroup: forceSplit)
                } else {
                    let result: GeneratedCommitMessage
                    if let customGen = self.generateMessageHandler {
                        result = try await customGen(repo, onlyPaths)
                    } else {
                        result = try await CommitMessageGenerator().generate(repo: repo, onlyPaths: onlyPaths)
                    }
                    try Task.checkCancellation()
                    let hadText = !(before.summary + before.details).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    self.previousMessage = hadText ? before : nil
                    self.setDraftMessage(result.text)
                    self.generationNote = result.note
                    self.isMessageStale = false
                }
            } catch is CancellationError {
                // User cancelled or switched repos.
            } catch {
                self.errorMessage = error.localizedDescription
            }
        }
    }

    private func applyAIReview(
        _ review: QuickCommitAIReview,
        previousDraft: (summary: String, details: String),
        autoSelectFirstGroup: Bool
    ) {
        let hadText = !(previousDraft.summary + previousDraft.details).trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        previousMessage = hadText ? previousDraft : nil

        if let s = review.summary, !s.isEmpty {
            changeSummary = s
            isSummaryDismissed = false
        }

        if stagingMode == .batch && review.groups.count >= 2 {
            splitGroups = review.groups
            fullCommitMessageBackup = review.commitMessage
            if autoSelectFirstGroup, let first = review.groups.first {
                selectSplitGroup(first)
                return
            }
        } else if autoSelectFirstGroup {
            splitGroups = []
            activeSplitGroupID = nil
            statusBanner = "Changes look like a single cohesive commit"
        }

        if !review.commitMessage.isEmpty {
            setDraftMessage(review.commitMessage)
        }
        generationNote = review.note
        isMessageStale = false
    }

    func restorePreviousMessage() {
        guard let prev = previousMessage else { return }
        summary = prev.summary
        details = prev.details
        previousMessage = nil
        generationNote = nil
        isMessageStale = false
    }

    private func markMessageStaleIfNeeded() {
        if generationNote != nil || isGenerating {
            isMessageStale = true
        }
    }

    private func resetComposer() {
        summary = ""
        details = ""
        amend = false
        amendPrefilledMessage = nil
        generationNote = nil
        isMessageStale = false
        previousMessage = nil
        changeSummary = nil
        isSummaryDismissed = false
        splitGroups = []
        activeSplitGroupID = nil
        fullCommitMessageBackup = nil
        confirmForcePushAmend = false
        confirmUndoPublishedCommit = false
    }

    // MARK: - Amend, Undo & Hunk Actions

    func setAmend(_ enabled: Bool) {
        guard enabled != amend else { return }
        if enabled, !canAmend { return }
        amend = enabled
        errorMessage = nil
        if enabled {
            Task { [weak self] in
                await self?.prefillAmendMessage()
            }
        } else if let prefilled = amendPrefilledMessage, combinedMessage == prefilled {
            summary = ""
            details = ""
            amendPrefilledMessage = nil
        }
    }

    func toggleAmend() {
        setAmend(!amend)
    }

    private func prefillAmendMessage() async {
        guard let repo = activeRepo, let sha = headSHA,
              let commit = try? await repo.commit(sha) else { return }
        guard amend else { return }
        if !hasDraftText || combinedMessage == amendPrefilledMessage {
            setDraftMessage(commit.fullMessage)
            amendPrefilledMessage = combinedMessage
        }
    }

    private func setDraftMessage(_ message: String) {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        let lines = trimmed.components(separatedBy: "\n")
        summary = lines.first ?? ""
        details = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    @discardableResult
    func undoLastCommit(confirmedPublished: Bool = false) async -> Bool {
        guard let repo = activeRepo, canUndoLastCommit else { return false }
        // Keep a second Undo from checking the same HEAD while this check is suspended.
        isCommitting = true
        committingLabel = "Undoing…"
        defer {
            isCommitting = false
            committingLabel = ""
        }
        if !confirmedPublished, (try? await repo.isHeadPublished()) == true {
            confirmUndoPublishedCommit = true
            return false
        }
        confirmUndoPublishedCommit = false
        cancelGeneration()
        errorMessage = nil
        statusBanner = nil
        lastActionWasCommit = false
        do {
            let restored = try await repo.undoLastCommit()
            if hasDraftText && combinedMessage != amendPrefilledMessage {
                previousMessage = (summary, details)
            }
            amend = false
            amendPrefilledMessage = nil
            generationNote = nil
            isMessageStale = false
            setDraftMessage(restored)
            statusBanner = "Last commit undone"
            onDidMutateRepo?(repo.url)
            await reloadStatus(for: repo, preserveSelection: false, allowAutoGenerate: false)
            await refreshCandidatesOnly()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    func applyHunk(_ action: HunkAction, entry: HunkEntry, path: String) async {
        guard let repo = activeRepo else { return }
        errorMessage = nil
        do {
            if let hunk = entry.hunk {
                let op: GitRepository.HunkOperation
                switch action {
                case .stage: op = .stage
                case .unstage: op = .unstage
                case .discard: op = .discard
                case .clearSelection: return
                }
                try await repo.applyHunk(op, path: path, hunk: hunk)
            } else {
                // Untracked file: stage it whole.
                guard action == .stage else { return }
                try await repo.stage([path])
            }
            onDidMutateRepo?(repo.url)
            markMessageStaleIfNeeded()
            await reloadStatus(for: repo, preserveSelection: true, allowAutoGenerate: false)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func applyLines(_ action: HunkAction, hunk: RawHunk, lines: IndexSet, path: String) async {
        guard let repo = activeRepo else { return }
        let op: GitRepository.HunkOperation
        switch action {
        case .stage: op = .stage
        case .unstage: op = .unstage
        case .discard: op = .discard
        case .clearSelection: return
        }
        errorMessage = nil
        do {
            try await repo.applyLines(op, path: path, hunk: hunk, selectedLines: lines)
            onDidMutateRepo?(repo.url)
            markMessageStaleIfNeeded()
            await reloadStatus(for: repo, preserveSelection: true, allowAutoGenerate: false)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    func discard(_ files: [FileChange]) async -> Bool {
        guard let repo = activeRepo else { return false }
        let targets = files.filter { !$0.staged }
        guard !targets.isEmpty else { return false }

        errorMessage = nil
        lastActionWasCommit = false
        do {
            try await repo.discard(targets)
            for file in targets {
                selectedBatchPaths.remove(file.path)
            }
            onDidMutateRepo?(repo.url)
            markMessageStaleIfNeeded()
            statusBanner = targets.count == 1
                ? "Discarded \(targets[0].fileName)"
                : "Discarded \(targets.count) files"
            await reloadStatus(for: repo, preserveSelection: true, allowAutoGenerate: false)
            await refreshCandidatesOnly()
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    // MARK: - Commit & Push

    @discardableResult
    func commit(push: Bool = false, confirmedForcePush: Bool = false) async -> Bool {
        guard let repo = activeRepo, canCommit else { return false }
        let isAmend = amend
        isCommitting = true
        committingLabel = isAmend ? "Amending…" : "Committing…"
        defer {
            isCommitting = false
            committingLabel = ""
        }
        if push && isAmend && !confirmedForcePush {
            let published = (try? await repo.isHeadPublished()) == true
            if published || status.upstream != nil {
                confirmForcePushAmend = true
                return false
            }
        }
        confirmForcePushAmend = false

        cancelGeneration()
        errorMessage = nil
        statusBanner = nil
        lastActionWasCommit = false
        let message = combinedMessage
        let pathsToStage: [String]
        if stagingMode == .batch {
            pathsToStage = status.unstaged
                .map(\.path)
                .filter { selectedBatchPaths.contains($0) }
                .sorted()
        } else {
            pathsToStage = []
        }

        let committedGroupID = activeSplitGroupID
        let remainingGroupsSnapshot = splitGroups.filter { group in
            group.id != committedGroupID && !Set(group.paths).isSubset(of: Set(pathsToStage))
        }
        let hasRemainingSplitGroup = committedGroupID != nil && !remainingGroupsSnapshot.isEmpty
        let savedSummary = changeSummary

        do {
            if !pathsToStage.isEmpty {
                // Keep a batch selection out of the index while its Git identity still needs configuring.
                let authorRef = status.commitAuthorRef(amending: isAmend, head: headSHA)
                _ = try await CommitIdentitySettings(repository: repo.url).resolved(authorFrom: authorRef)
                committingLabel = "Staging…"
                try await repo.stage(pathsToStage)
            }
            committingLabel = isAmend ? "Amending…" : "Committing…"
            try await repo.commit(message: message, amend: isAmend)
            onDidMutateRepo?(repo.url)
        } catch {
            errorMessage = error.localizedDescription
            return false
        }

        if hasRemainingSplitGroup {
            summary = ""
            details = ""
            amend = false
            amendPrefilledMessage = nil
            generationNote = nil
            isMessageStale = false
            previousMessage = nil
            splitGroups = remainingGroupsSnapshot
            activeSplitGroupID = nil
            changeSummary = savedSummary
        } else {
            resetComposer()
        }
        lastActionWasCommit = true

        if push {
            committingLabel = "Pushing…"
            do {
                try await AskpassSession.interactive(scope: .quickCommit, label: "Push \(repo.name)") {
                    _ = try await repo.push(forceWithLease: isAmend)
                }
                onDidMutateRepo?(repo.url)
            } catch is CancellationError {
                statusBanner = isAmend ? "Amended (push cancelled)" : "Committed (push cancelled)"
                await reloadStatus(for: repo, preserveSelection: false, allowAutoGenerate: false)
                await refreshCandidatesOnly()
                return true
            } catch {
                errorMessage = "\(isAmend ? "Amended" : "Committed"), but push failed: \(error.localizedDescription)"
                await reloadStatus(for: repo, preserveSelection: false, allowAutoGenerate: false)
                await refreshCandidatesOnly()
                return true
            }
        }

        if hasRemainingSplitGroup {
            await reloadStatus(for: repo, preserveSelection: false, allowAutoGenerate: false)
            await refreshCandidatesOnly()
            if let nextGroup = splitGroups.first {
                selectSplitGroup(nextGroup)
                statusBanner = "Committed · Next group: \(nextGroup.title)"
                return true
            }
        }

        if closeAfterCommit() {
            onRequestClose?()
        } else {
            if isAmend {
                statusBanner = push ? "Amended & pushed" : "Commit amended"
            } else {
                statusBanner = push ? "Committed & pushed" : "Committed"
            }
            await reloadStatus(for: repo, preserveSelection: false, allowAutoGenerate: false)
            await refreshCandidatesOnly()
        }
        return true
    }
}
