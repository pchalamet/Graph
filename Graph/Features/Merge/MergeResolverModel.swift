import SwiftUI
import Observation

struct MergeHeaderInfo: Equatable {
    var oursCommit: Commit?
    var theirsCommit: Commit?
    var oursSHA: String?
    var theirsSHA: String?
    var oursBranch: String
    var theirsBranch: String
    var inMerge: Bool

    static func shortSHA(_ s: String?) -> String { s.map { String($0.prefix(8)) } ?? "—" }
}

/// View model for the three-way conflict resolver of one repository window.
@MainActor
@Observable
final class MergeResolverModel {
    let store: RepositoryStore

    var sessions: [String: MergeFileSession] = [:]
    var loadErrors: [String: String] = [:]
    var selectedPath: String?
    var layout: MergeLayout = .empty
    var currentHunk: Int = 0
    var popoverHunk: Int?
    var header: MergeHeaderInfo?

    var isEditing = false
    var editText = ""
    private var editBaseline = ""

    /// Bumped to ask the pane to scroll to `scrollRow`.
    var scrollToken = 0
    var scrollRow = 0

    var confirmAbort = false
    private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var syntaxCache: [String: MergeFileSyntax] = [:]
    @ObservationIgnored private var syntaxTask: Task<Void, Never>?
    @ObservationIgnored private var syntaxGeneration = 0

    init(store: RepositoryStore) { self.store = store }

    // MARK: Derived

    var conflictPaths: [String] { store.status.conflicted.map(\.path) }
    var session: MergeFileSession? { selectedPath.flatMap { sessions[$0] } }

    /// Unresolved hunks over all files (unloaded files count as one).
    var totalUnresolved: Int {
        conflictPaths.reduce(0) { acc, p in
            if let s = sessions[p] { return acc + s.unresolvedCount }
            return acc + (loadErrors[p] == nil ? 1 : 0)
        }
    }

    func oursLabel(_ h: MergeHeaderInfo?) -> String { h?.oursBranch ?? "ours" }

    // MARK: Sync with store

    func sync() {
        let paths = Set(conflictPaths)
        for p in sessions.keys where !paths.contains(p) { sessions[p] = nil; syntaxCache[p] = nil }
        for p in loadErrors.keys where !paths.contains(p) { loadErrors[p] = nil }
        if selectedPath == nil || !paths.contains(selectedPath!) {
            selectedPath = conflictPaths.first
            isEditing = false
            relayout(resetCurrent: true)
        }
        loadMissing()
        Task { await loadHeader() }
    }

    func reloadAll() {
        sessions = [:]
        loadErrors = [:]
        syntaxCache = [:]
        syntaxTask?.cancel()
        isEditing = false
        loadMissing()
        Task { await loadHeader() }
    }

    private func loadMissing() {
        loadTask?.cancel()
        let todo = conflictPaths.filter { sessions[$0] == nil }
        guard !todo.isEmpty else { return }
        let repo = store.repo
        // Selected file first.
        let ordered = todo.sorted { ($0 == selectedPath ? 0 : 1) < ($1 == selectedPath ? 0 : 1) }
        loadTask = Task { [weak self] in
            for path in ordered {
                if Task.isCancelled { return }
                do {
                    let s = try await MergeLoader.load(repo: repo, path: path)
                    guard let self else { return }
                    if self.sessions[path] == nil, self.conflictPaths.contains(path) {
                        self.sessions[path] = s
                        if path == self.selectedPath { self.relayout(resetCurrent: true) }
                    }
                } catch {
                    self?.loadErrors[path] = error.localizedDescription
                }
            }
        }
    }

    func loadHeader() async {
        let repo = store.repo
        do {
            let heads = try await repo.mergeHeads()
            var ours: Commit?, theirs: Commit?
            if let sha = heads.ours { ours = (try? await repo.commit(sha)) ?? nil }
            if let sha = heads.theirs { theirs = (try? await repo.commit(sha)) ?? nil }
            let oursBranch = store.status.branch ?? store.currentBranch?.name ?? "HEAD"
            var theirsBranch = Self.branchName(fromMergeMessage: heads.message)
            if theirsBranch == nil, let sha = heads.theirs {
                theirsBranch = store.refs.first { $0.target == sha && $0.kind != .tag }?.name
            }
            let loaded = MergeHeaderInfo(oursCommit: ours, theirsCommit: theirs,
                                         oursSHA: heads.ours, theirsSHA: heads.theirs,
                                         oursBranch: oursBranch,
                                         theirsBranch: theirsBranch ?? MergeHeaderInfo.shortSHA(heads.theirs),
                                         inMerge: heads.theirs != nil)
            // Re-assigning an equal value still invalidates every view that reads `header`.
            if header != loaded { header = loaded }
        } catch {
            if header != nil { header = nil }
        }
    }

    /// "Merge branch 'x' into y" / "Merge remote-tracking branch 'origin/x'" → "x".
    nonisolated static func branchName(fromMergeMessage msg: String?) -> String? {
        guard let msg, let a = msg.firstIndex(of: "'") else { return nil }
        let rest = msg[msg.index(after: a)...]
        guard let b = rest.firstIndex(of: "'") else { return nil }
        let name = String(rest[..<b])
        return name.isEmpty ? nil : name
    }

    // MARK: Selection / layout

    func select(_ path: String) {
        guard path != selectedPath else { return }
        commitEditIfNeeded()
        isEditing = false
        selectedPath = path
        relayout(resetCurrent: true)
    }

    func relayout(resetCurrent: Bool = false) {
        guard let path = selectedPath, let s = session else { layout = .empty; return }
        var cached = syntaxCache[path]
        if cached == nil, let hit = MergeFileSyntax.cached(for: s) {
            syntaxCache[path] = hit
            cached = hit
        }
        layout = MergeLayout.build(s, syntax: cached)
        if cached == nil {
            scheduleSyntaxHighlight(for: s)
        }
        if resetCurrent || !s.hunks.contains(where: { $0.id == currentHunk }) {
            currentHunk = s.hunks.first(where: { s.resolution($0.id) == .unresolved })?.id ?? s.hunks.first?.id ?? 0
            requestScroll(toHunk: currentHunk)
        }
    }

    private func scheduleSyntaxHighlight(for session: MergeFileSession) {
        guard SyntaxSettings.isEnabled else { return }
        syntaxTask?.cancel()
        syntaxGeneration &+= 1
        let version = syntaxGeneration
        let path = session.path
        syntaxTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { MergeFileSyntax.compute(for: session) }
            let computed = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard let self, version == self.syntaxGeneration, !Task.isCancelled else { return }
            if let computed {
                self.syntaxCache[path] = computed
                if self.selectedPath == path, let current = self.sessions[path] {
                    self.layout = MergeLayout.build(current, syntax: computed)
                }
            }
        }
    }

    func requestScroll(toHunk id: Int) {
        guard let row = layout.hunkFirstRow[id] else { return }
        scrollRow = max(row - 2, 0)
        scrollToken += 1
    }

    // MARK: Navigation

    var hunkIndex: Int? { session?.hunks.firstIndex { $0.id == currentHunk } }

    func goto(delta: Int) {
        guard let s = session, !s.hunks.isEmpty else { return }
        let i = (hunkIndex ?? 0) + delta
        let wrapped = ((i % s.hunks.count) + s.hunks.count) % s.hunks.count
        currentHunk = s.hunks[wrapped].id
        requestScroll(toHunk: currentHunk)
    }

    func setCurrent(_ id: Int) { currentHunk = id }

    // MARK: Resolving

    func resolve(_ hunkID: Int? = nil, as r: ConflictResolution) {
        guard let path = selectedPath, var s = sessions[path] else { return }
        let id = hunkID ?? currentHunk
        if r == .base, s.hunks.first(where: { $0.id == id })?.base == nil { return }
        s.resolutions[id] = r
        sessions[path] = s
        relayout()
        if r != .unresolved, hunkID == nil,
           let next = s.hunks.first(where: { $0.id != id && s.resolution($0.id) == .unresolved && $0.id > id })
            ?? s.hunks.first(where: { $0.id != id && s.resolution($0.id) == .unresolved }) {
            currentHunk = next.id
            requestScroll(toHunk: next.id)
        }
    }

    /// Resolves every still-unresolved hunk of the selected file with one side.
    func resolveRemaining(as r: ConflictResolution) {
        guard let path = selectedPath else { return }
        resolveRemaining(in: path, as: r)
        relayout()
    }

    /// Same, for every loaded file. Files that are still loading are skipped.
    func resolveRemainingInAllFiles(as r: ConflictResolution) {
        for path in sessions.keys { resolveRemaining(in: path, as: r) }
        relayout()
    }

    private func resolveRemaining(in path: String, as r: ConflictResolution) {
        guard var s = sessions[path] else { return }
        if s.fileLevel != nil, r != .ours, r != .theirs { return }
        for h in s.hunks where s.resolution(h.id) == .unresolved {
            if r == .base, h.base == nil { continue }
            s.resolutions[h.id] = r
        }
        sessions[path] = s
    }

    var remainingCount: Int { session?.unresolvedCount ?? 0 }
    var readyFileCount: Int { sessions.values.filter(\.readyToResolve).count }

    func canTakeBase(_ id: Int) -> Bool { session?.hunks.first { $0.id == id }?.base != nil }

    // MARK: Manual editing

    func toggleEdit() {
        if isEditing {
            isEditing = false
            commitEditIfNeeded()
        } else {
            guard let s = session, s.fileLevel == nil else { return }
            editText = s.composedText
            editBaseline = editText
            isEditing = true
        }
    }

    private func commitEditIfNeeded() {
        guard isEditing, let path = selectedPath, var s = sessions[path], editText != editBaseline else { return }
        s.applyManualEdit(editText)
        sessions[path] = s
        syntaxCache[path] = nil
        relayout(resetCurrent: true)
    }

    func resetResult() {
        guard let path = selectedPath, var s = sessions[path] else { return }
        s.reset()
        sessions[path] = s
        syntaxCache[path] = nil
        isEditing = false
        relayout(resetCurrent: true)
    }

    // MARK: Finish

    var canMarkResolved: Bool {
        guard let s = session else { return false }
        if isEditing { return !ConflictParser.parse(editText).hasConflicts }
        return s.readyToResolve
    }

    func markResolved() async {
        guard let path = selectedPath else { return }
        if isEditing {
            guard var s = sessions[path] else { return }
            s.applyManualEdit(editText)
            sessions[path] = s
            isEditing = false
        }
        guard let s = sessions[path], s.readyToResolve else { return }
        let before = conflictPaths
        await store.perform("Resolving \(s.path)…", success: "Resolved \((s.path as NSString).lastPathComponent)") { repo in
            try await MergeLoader.finish(s, repo: repo)
        }
        sessions[path] = nil
        advance(after: path, from: before)
        sync()
    }

    /// Stages every file whose hunks are all resolved, in one operation.
    func markAllReadyResolved() async {
        if isEditing { commitEditIfNeeded(); isEditing = false }
        let ready = conflictPaths.compactMap { p in sessions[p].flatMap { $0.readyToResolve ? $0 : nil } }
        guard !ready.isEmpty else { return }
        let before = conflictPaths
        let anchor = selectedPath ?? before.first ?? ""
        await store.perform("Resolving \(ready.count) files…", success: "Resolved \(ready.count) file\(ready.count == 1 ? "" : "s")") { repo in
            for s in ready { try await MergeLoader.finish(s, repo: repo) }
        }
        for s in ready { sessions[s.path] = nil }
        advance(after: anchor, from: before)
        sync()
    }

    /// Moves the selection to the next file (wrapping) that still needs work, preferring files after `path`.
    func advance(after path: String, from before: [String]) {
        let remaining = conflictPaths
        guard !remaining.isEmpty else { selectedPath = nil; layout = .empty; return }
        let start = before.firstIndex(of: path) ?? 0
        let ordered = before[min(start, before.count)...] + before[..<min(start, before.count)]
        let candidates = ordered.filter { remaining.contains($0) }
        let next = candidates.first { sessions[$0]?.readyToResolve != true } ?? candidates.first ?? remaining[0]
        selectedPath = next
        isEditing = false
        relayout(resetCurrent: true)
    }

    func abortMerge() async {
        await store.perform("Aborting merge…", success: "Merge aborted") { repo in
            try await repo.mergeAbort()
        }
        store.sidebarSelection = .history
    }
}
