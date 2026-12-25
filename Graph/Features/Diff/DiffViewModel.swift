import SwiftUI

enum DiffViewMode: String, CaseIterable, Identifiable, Sendable {
    case sideBySide, blocks, unified
    var id: String { rawValue }
    var title: String {
        switch self { case .sideBySide: "Side by Side"; case .blocks: "Blocks"; case .unified: "Unified" }
    }
    var symbol: String {
        switch self {
        case .sideBySide: "rectangle.split.2x1"
        case .blocks: "rectangle.split.1x2"
        case .unified: "rectangle"
        }
    }
}

/// How `.svg` files are shown (Visual preview by default, with 1-click switch to XML Code diff).
enum SVGDisplayMode: String, CaseIterable, Identifiable, Sendable {
    case visual, code
    var id: String { rawValue }
}

/// What a per-hunk / per-line button does.
enum HunkAction: Sendable { case stage, unstage, discard, clearSelection }

/// A git hunk shown next to the change block it belongs to. `hunk == nil` means the whole file
/// (untracked files cannot be split, so they are staged in one go).
struct HunkEntry: Equatable, Sendable {
    let block: Int
    let hunk: RawHunk?
}

/// How a newly opened diff starts out. The buttons in a diff's bottom bar change only that diff.
struct DiffPreferences: Equatable, Sendable {
    static let modeKey = "graph.diff.mode"
    static let wrapLinesKey = "graph.diff.wrapLines"
    static let ignoreWhitespaceKey = "graph.diff.ignoreWhitespace"
    static let defaultMode = DiffViewMode.sideBySide
    static let defaultWrapLines = false
    static let defaultIgnoreWhitespace = false

    var mode = defaultMode
    var wrapLines = defaultWrapLines
    var ignoreWhitespace = defaultIgnoreWhitespace

    static func load(_ defaults: UserDefaults = .standard) -> DiffPreferences {
        DiffPreferences(mode: defaults.string(forKey: modeKey).flatMap(DiffViewMode.init(rawValue:)) ?? defaultMode,
                        wrapLines: defaults.object(forKey: wrapLinesKey) as? Bool ?? defaultWrapLines,
                        ignoreWhitespace: defaults.object(forKey: ignoreWhitespaceKey) as? Bool ?? defaultIgnoreWhitespace)
    }
}

/// State of one diff (shared by the standalone window and the embeddable view).
@Observable @MainActor
final class DiffViewModel {
    private(set) var repo: GitRepository
    private(set) var source: DiffSource
    private(set) var comparison: DiffLoader.CommitComparison?
    private(set) var sideA: DiffSide
    private(set) var sideB: DiffSide
    private(set) var result: DiffLoadResult?
    /// Bumped every time `result` / `hunkEntries` are replaced, so views can tell without comparing documents.
    private(set) var resultVersion = 0
    private(set) var isLoading = false
    @ObservationIgnored private var sidesResolved = false

    var mode = DiffPreferences.defaultMode { didSet { if oldValue != mode { recomputeFind(jumpToFirst: false) } } }
    var svgDisplayMode: SVGDisplayMode = .visual
    var ignoreWhitespace = DiffPreferences.defaultIgnoreWhitespace {
        didSet {
            if oldValue != ignoreWhitespace, !isRestoringSessionState {
                reload()
                if showBlame { loadBlame(force: true) }
            }
        }
    }
    var wrapLines = DiffPreferences.defaultWrapLines
    var showBlame = false {
        didSet {
            if oldValue != showBlame, !isRestoringSessionState {
                // A pending diff resolves the correct side (including deletions) before loading blame.
                if showBlame && !isLoading { loadBlame() }
                else { cancelBlame() }
            }
        }
    }
    private(set) var blameDocument: BlameDocument?
    /// Pre-formatted relative date strings keyed by commit SHA so 120 Hz row drawing allocates zero formatters.
    private(set) var blameDates: [String: String] = [:]
    private(set) var blameTargetSide: DiffPaneSide = .b
    private(set) var isLoadingBlame = false
    private(set) var blameError: String?
    private(set) var blameVersion = 0
    var currentChange = 0
    /// Bumped to ask the content view to scroll to `currentChange`.
    var scrollRequest = 0
    var expandedSideBySide: Set<Int> = []
    var expandedUnified: Set<Int> = []
    var horizontalOffset: CGFloat = 0
    /// Non-observable live vertical scroll offset written by `DiffTableView` during 120Hz scrolling.
    @ObservationIgnored var verticalScrollOffset: CGFloat = 0
    /// Target vertical offset to restore when returning to a previously viewed file/tab.
    @ObservationIgnored var restoredScrollY: CGFloat?
    /// Bumped when `restoredScrollY` should be applied by `DiffTableView`.
    private(set) var scrollRestoreToken = 0
    /// Optional Changes pane session state & LRU cache (nil for standalone Diff/Compare windows).
    @ObservationIgnored var changesSession: ChangesSessionState?
    @ObservationIgnored var sessionFileID: String?
    // A small cache for the immutable text diffs of this inspector's commit only.
    @ObservationIgnored private var previewCache: DiffResultCache?
    @ObservationIgnored private var activeRefreshToken = ""
    @ObservationIgnored private var isRestoringSessionState = false

    // MARK: Find in diff
    var isFindPresented = false
    var findQuery = "" { didSet { if oldValue != findQuery { recomputeFind(jumpToFirst: true) } } }
    var findCaseSensitive = false { didSet { if oldValue != findCaseSensitive { recomputeFind(jumpToFirst: true) } } }
    var findWholeWord = false { didSet { if oldValue != findWholeWord { recomputeFind(jumpToFirst: true) } } }
    private(set) var findResult: DiffSearchResult = .empty
    private(set) var currentMatchIndex = 0
    var focusFindToken = 0
    struct RowScrollTarget: Equatable {
        let token: Int
        let rowIndex: Int
        let column: Int?
    }
    private(set) var rowScrollTarget: RowScrollTarget?
    private var rowScrollToken = 0

    var activeFindMatch: DiffSearchMatch? {
        guard isFindPresented, findResult.matches.indices.contains(currentMatchIndex) else { return nil }
        return findResult.matches[currentMatchIndex]
    }

    /// Hunk buttons are only offered for working-copy diffs that opt in (the Changes screen).
    var hunkEditing = false
    /// Block index -> hunk, for the current document.
    private(set) var hunkEntries: [Int: HunkEntry] = [:]
    /// Lookup from 1-based old/new line numbers to `(hunkIndex, lineIndex)` for line-level staging.
    private(set) var lineLookup: (byOldLine: [Int: HunkLineTarget], byNewLine: [Int: HunkLineTarget]) = ([:], [:])
    /// Individual changed lines currently selected in the gutter for line-level staging/unstaging/discarding.
    private(set) var selectedLines: Set<HunkLineTarget> = []
    @ObservationIgnored var lastSelectedLine: HunkLineTarget?
    @ObservationIgnored var hunkHandler: ((HunkAction, HunkEntry, String) -> Void)?
    @ObservationIgnored var lineHandler: ((HunkAction, RawHunk, IndexSet, String) -> Void)?

    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var blameTask: Task<Void, Never>?
    @ObservationIgnored private var reloadDebounce: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var blameGeneration = 0

    /// - Parameter hunkEditing: offers Stage / Unstage / Discard per hunk. Such a diff never starts out ignoring
    ///   whitespace, because the buttons can't be offered then.
    init(repo: GitRepository, source: DiffSource, comparison: DiffLoader.CommitComparison? = nil,
         hunkEditing: Bool = false, showBlame: Bool = false, preferences: DiffPreferences = .load()) {
        mode = preferences.mode
        wrapLines = preferences.wrapLines
        let editing = hunkEditing && !source.isObjectSnapshot
        ignoreWhitespace = preferences.ignoreWhitespace && !editing
        self.hunkEditing = editing
        self.showBlame = showBlame && !source.isObjectSnapshot
        self.repo = repo
        self.source = source
        self.comparison = comparison
        if comparison != nil { previewCache = DiffResultCache(limit: 4) }
        let p = source.path
        // Provisional sides until `resolve` runs (commit parents / HEAD need git).
        switch source {
        case .workingTree: sideA = DiffSide(revision: .index, path: p); sideB = DiffSide(revision: .workingTree, path: p)
        case .staged: sideA = DiffSide(revision: .empty, path: p); sideB = DiffSide(revision: .index, path: p)
        case .commit(let sha, _): sideA = DiffSide(revision: .empty, path: p); sideB = DiffSide(revision: .commit(sha), path: p)
        case .compare(let a, let b, _, let oldPath): sideA = DiffSide(revision: .commit(a), path: oldPath ?? p); sideB = DiffSide(revision: .commit(b), path: p)
        case .snapshots(let a, let b): sideA = a; sideB = b
        }
    }

    var document: DiffDocument? {
        switch result {
        case .document(let d, _, _), .svg(let d, _, _, _): return d
        default: return nil
        }
    }
    var infoA: DiffSideInfo? {
        switch result {
        case .document(_, let a, _), .svg(_, let a, _, _): return a
        case .binary(let p): return DiffSideInfo(exists: p.a.exists, lineCount: 0)
        case .submodule(let p): return DiffSideInfo(exists: p.oldSHA != nil, lineCount: 0)
        default: return nil
        }
    }
    var infoB: DiffSideInfo? {
        switch result {
        case .document(_, _, let b), .svg(_, _, let b, _): return b
        case .binary(let p): return DiffSideInfo(exists: p.b.exists, lineCount: 0)
        case .submodule(let p): return DiffSideInfo(exists: p.newSHA != nil, lineCount: 0)
        default: return nil
        }
    }
    var binaryPayload: BinaryDiffPayload? {
        switch result {
        case .binary(let p), .svg(_, _, _, let p): return p
        default: return nil
        }
    }
    /// True when the active view is showing `ImageDiffView`, `BinaryPreviewView`, or `SubmoduleDiffView` rather than text diff rows.
    var isShowingVisualOrBinary: Bool {
        switch result {
        case .binary, .submodule: true
        case .svg: svgDisplayMode == .visual
        default: false
        }
    }

    var layout: DiffLayout? {
        guard let d = document else { return nil }
        return mode == .sideBySide ? d.sideBySide : d.unified
    }

    var expanded: Set<Int> {
        get { mode == .sideBySide ? expandedSideBySide : expandedUnified }
        set { if mode == .sideBySide { expandedSideBySide = newValue } else { expandedUnified = newValue } }
    }

    var title: String { "\(sideA.fileName) (\(sideA.revision.label)) | \(sideB.fileName) (\(sideB.revision.label))" }

    var subtitle: String {
        switch result {
        case .document(let d, _, _):
            if d.isIdentical { return "No Changes" }
            return "\(d.additions) Additions, \(d.deletions) Deletions, \(d.changes) Changes"
        case .svg(let d, _, _, let p):
            if svgDisplayMode == .visual {
                return p.formattedDelta.map { "SVG · \($0)" } ?? "SVG · \(p.statusLabel)"
            }
            if d.isIdentical { return "No Changes" }
            return "\(d.additions) Additions, \(d.deletions) Deletions, \(d.changes) Changes"
        case .binary(let p):
            if let delta = p.formattedDelta { return "\(p.formatLabel) · \(delta)" }
            return "\(p.formatLabel) · \(p.statusLabel)"
        case .submodule(let p):
            if let delta = p.deltaLabel { return "Submodule · \(delta)" }
            return "Submodule · \(p.statusLabel)"
        case .notFound: return "File Not Found"
        case .failed: return "Error"
        case nil: return "Loading…"
        }
    }

    // MARK: Loading

    /// Starts (or restarts) loading. Call from `.task` / `.onAppear`.
    func start() {
        if result == nil && loadTask == nil {
            if tryRestoreFromSessionCache() {
                return
            }
            reload(keepPosition: restoredScrollY != nil)
        }
    }

    func snapshotSessionState() -> DiffViewSessionState {
        DiffViewSessionState(
            mode: mode,
            wrapLines: wrapLines,
            ignoreWhitespace: ignoreWhitespace,
            showBlame: showBlame,
            svgDisplayMode: svgDisplayMode,
            expandedSideBySide: expandedSideBySide,
            expandedUnified: expandedUnified,
            horizontalOffset: horizontalOffset,
            verticalScrollY: verticalScrollOffset,
            currentChange: currentChange,
            isFindPresented: isFindPresented,
            findQuery: findQuery,
            findCaseSensitive: findCaseSensitive,
            findWholeWord: findWholeWord
        )
    }

    func saveCurrentSessionState() {
        guard let changesSession, let sessionFileID else { return }
        changesSession.saveDiffState(snapshotSessionState(), for: sessionFileID)
    }

    /// Switches the diff viewer to a file (possibly in a different repository), persisting the outgoing
    /// file's scroll/view state and restoring the incoming file's state + cached `DiffLoadResult` at 0ms when fresh.
    func bindSession(
        repo: GitRepository,
        source: DiffSource,
        fileID: String?,
        refreshToken: String,
        changesSession: ChangesSessionState?
    ) {
        let sameSession = (self.changesSession === changesSession)
            && (self.sessionFileID == fileID)
            && (self.repo.url == repo.url)
            && (self.source == source)

        if sameSession {
            if activeRefreshToken != refreshToken {
                activeRefreshToken = refreshToken
                reloadSoon(keepPosition: true)
            }
            return
        }

        // Persist outgoing file's interactive state before switching.
        saveCurrentSessionState()

        self.changesSession = changesSession
        self.sessionFileID = fileID
        comparison = nil
        self.repo = repo
        self.source = source
        self.activeRefreshToken = refreshToken
        self.sidesResolved = false

        cancelBlame()
        loadTask?.cancel()
        loadTask = nil
        reloadDebounce?.cancel()
        reloadDebounce = nil

        let saved = fileID.flatMap { changesSession?.diffState(for: $0) }
        applySessionState(saved)

        if tryRestoreFromSessionCache() {
            if showBlame { loadBlame(force: false) }
            return
        }

        reload(keepPosition: saved != nil)
    }

    private func applySessionState(_ saved: DiffViewSessionState?) {
        isRestoringSessionState = true
        defer { isRestoringSessionState = false }
        if let saved {
            mode = saved.mode
            wrapLines = saved.wrapLines
            ignoreWhitespace = saved.ignoreWhitespace && !hunkEditing
            showBlame = saved.showBlame
            svgDisplayMode = saved.svgDisplayMode
            expandedSideBySide = saved.expandedSideBySide
            expandedUnified = saved.expandedUnified
            horizontalOffset = saved.horizontalOffset
            verticalScrollOffset = saved.verticalScrollY
            restoredScrollY = saved.verticalScrollY
            currentChange = saved.currentChange
            isFindPresented = saved.isFindPresented
            findQuery = saved.findQuery
            findCaseSensitive = saved.findCaseSensitive
            findWholeWord = saved.findWholeWord
            selectedLines = []
            lastSelectedLine = nil
        } else {
            let prefs = DiffPreferences.load()
            mode = prefs.mode
            wrapLines = prefs.wrapLines
            ignoreWhitespace = prefs.ignoreWhitespace && !hunkEditing
            showBlame = false
            svgDisplayMode = .visual
            restoredScrollY = nil
            verticalScrollOffset = 0
            isFindPresented = false
            findQuery = ""
            findCaseSensitive = false
            findWholeWord = false
            resetViewState()
        }
    }

    private func cacheKey(token: String, ignoreWhitespace: Bool, highlight: Bool) -> String? {
        guard !token.isEmpty else { return nil }
        return "\(token)|ws=\(ignoreWhitespace ? 1 : 0)|syn=\(highlight ? 1 : 0)|tab=\(AppearanceSettings.tabWidth())"
    }

    @discardableResult
    private func tryRestoreFromSessionCache() -> Bool {
        guard let changesSession,
              let key = cacheKey(token: activeRefreshToken, ignoreWhitespace: ignoreWhitespace, highlight: SyntaxSettings.isEnabled),
              let cached = changesSession.diffCache.payload(forKey: key) else {
            return false
        }
        generation += 1
        sideA = cached.sideA
        sideB = cached.sideB
        sidesResolved = true
        isLoading = false
        publish(cached.result, entries: cached.hunkEntries, keepPosition: true, firstPublish: false)
        if restoredScrollY != nil {
            scrollRestoreToken &+= 1
        }
        return true
    }

    /// Prefetches a working-copy diff into `changesSession.diffCache` off the critical interaction path.
    static func prefetch(
        repo: GitRepository,
        source: DiffSource,
        refreshToken: String,
        hunkEditing: Bool,
        changesSession: ChangesSessionState
    ) async {
        let highlight = SyntaxSettings.isEnabled
        let key = "\(refreshToken)|ws=0|syn=\(highlight ? 1 : 0)|tab=\(AppearanceSettings.tabWidth())"
        if changesSession.diffCache.payload(forKey: key) != nil { return }
        let (a, b) = await DiffLoader.sides(for: source, repo: repo)
        guard !Task.isCancelled else { return }
        let result = await DiffLoader.load(repo: repo, a: a, b: b, ignoreWhitespace: false, highlight: highlight)
        guard !Task.isCancelled else { return }
        let entries = await Self.hunkEntries(for: result, source: source, repo: repo, editing: hunkEditing, ignoreWhitespace: false)
        guard !Task.isCancelled else { return }
        switch result {
        case .document, .binary, .svg, .submodule:
            changesSession.diffCache.store(CachedDiffPayload(key: key, sideA: a, sideB: b, result: result, hunkEntries: entries))
        case .notFound, .failed:
            break
        }
    }

    func setSource(_ source: DiffSource, repo: GitRepository? = nil) {
        var changed = source != self.source
        if let repo, repo.url != self.repo.url {
            self.repo = repo
            previewCache?.removeAll()
            comparison = nil
            changed = true
        }
        guard changed else { return }
        self.source = source
        sidesResolved = false
        resetViewState()
        reload()
    }

    func setSides(a: DiffSide? = nil, b: DiffSide? = nil) {
        if let a { sideA = a }
        if let b { sideB = b }
        sidesResolved = true
        resetViewState()
        reload()
    }

    /// Shows commit `sha` in B and its parent in A.
    func compareWithPrevious(sha: String, path: String) {
        generation += 1
        let gen = generation
        let repo = repo
        Task {
            let (a, b) = await DiffLoader.previousSides(of: sha, path: path, repo: repo)
            guard gen == generation else { return }
            setSides(a: a, b: b)
        }
    }

    private func resetViewState() {
        currentChange = 0
        expandedSideBySide = []
        expandedUnified = []
        horizontalOffset = 0
        selectedLines = []
        lastSelectedLine = nil
    }

    var isStagedSource: Bool { if case .staged = source { true } else { false } }

    var canSelectLines: Bool {
        hunkEditing && !ignoreWhitespace && (!lineLookup.byOldLine.isEmpty || !lineLookup.byNewLine.isEmpty)
    }

    func selectedLineIndices(forHunk hunkIndex: Int) -> IndexSet {
        var set = IndexSet()
        for t in selectedLines where t.hunkIndex == hunkIndex {
            set.insert(t.lineIndex)
        }
        return set
    }

    func toggleLine(_ target: HunkLineTarget) {
        if selectedLines.contains(target) {
            selectedLines.remove(target)
        } else {
            selectedLines.insert(target)
        }
        lastSelectedLine = target
    }

    func setLine(_ target: HunkLineTarget, selected: Bool) {
        if selected { selectedLines.insert(target) }
        else { selectedLines.remove(target) }
        lastSelectedLine = target
    }

    func selectLineRange(to target: HunkLineTarget) {
        guard let anchor = lastSelectedLine, anchor.hunkIndex == target.hunkIndex,
              let hunk = hunkEntries.values.compactMap(\.hunk).first(where: { $0.index == target.hunkIndex }) else {
            toggleLine(target)
            return
        }
        let lo = min(anchor.lineIndex, target.lineIndex)
        let hi = max(anchor.lineIndex, target.lineIndex)
        for entry in hunk.numberedLines() where entry.index >= lo && entry.index <= hi && (entry.kind == "+" || entry.kind == "-") {
            selectedLines.insert(HunkLineTarget(hunkIndex: target.hunkIndex, lineIndex: entry.index))
        }
        lastSelectedLine = target
    }

    func clearSelectedLines() {
        guard !selectedLines.isEmpty else { return }
        selectedLines = []
        lastSelectedLine = nil
    }

    func performHunk(_ action: HunkAction, _ entry: HunkEntry) {
        if action == .clearSelection {
            if let hunk = entry.hunk {
                selectedLines = selectedLines.filter { $0.hunkIndex != hunk.index }
            } else {
                clearSelectedLines()
            }
            return
        }
        if let hunk = entry.hunk {
            let indices = selectedLineIndices(forHunk: hunk.index)
            if !indices.isEmpty, let lineHandler {
                lineHandler(action, hunk, indices, source.path)
                selectedLines = selectedLines.filter { $0.hunkIndex != hunk.index }
                return
            }
        }
        hunkHandler?(action, entry, source.path)
    }

    /// Applies a line action directly to a specific hunk + line indices (e.g. from context menu).
    func performLineAction(_ action: HunkAction, hunkIndex: Int, lineIndices: IndexSet) {
        guard !lineIndices.isEmpty,
              let hunk = hunkEntries.values.compactMap(\.hunk).first(where: { $0.index == hunkIndex }),
              let lineHandler else { return }
        lineHandler(action, hunk, lineIndices, source.path)
        selectedLines = selectedLines.filter { $0.hunkIndex != hunkIndex }
    }

    /// Reloads shortly after the last call, so the several triggers a single stage / unstage fires
    /// (status change, explicit refresh) result in one load instead of a cancelled one plus a real one.
    func reloadSoon(keepPosition: Bool = true) {
        reloadDebounce?.cancel()
        reloadDebounce = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(40))
            guard !Task.isCancelled else { return }
            self?.reload(keepPosition: keepPosition)
        }
    }

    /// Reloads the diff. `keepPosition` keeps the scroll offset and selected change (used after staging a hunk).
    func reload(keepPosition: Bool = false) {
        reloadDebounce?.cancel()
        loadTask?.cancel()
        generation += 1
        let gen = generation
        let repo = repo, source = source, ws = ignoreWhitespace, editing = hunkEditing
        let highlight = SyntaxSettings.isEnabled
        let needsResolve = !sidesResolved
        var a = sideA, b = sideB
        var previewKey: String?
        if let previewCache, needsResolve, case .commit(let sha, let path) = source, comparison?.sha == sha {
            previewKey = cacheKey(token: "\(sha):\(path)", ignoreWhitespace: ws, highlight: highlight)
            if let previewKey, let cached = previewCache.payload(forKey: previewKey) {
                sideA = cached.sideA
                sideB = cached.sideB
                sidesResolved = true
                isLoading = false
                loadTask = nil
                publish(cached.result, entries: [:], keepPosition: false, firstPublish: true)
                if showBlame { loadBlame() }
                return
            }
        }
        isLoading = true
        loadTask = Task {
            if needsResolve {
                if case .commit(let sha, let path) = source {
                    if let comparison, comparison.sha == sha {
                        (a, b) = comparison.sides(path: path)
                    } else {
                        comparison = nil
                        let loaded = await DiffLoader.CommitComparison.load(sha, repo: repo)
                        guard gen == generation else { return }
                        comparison = loaded
                        (a, b) = loaded.sides(path: path)
                    }
                } else {
                    (a, b) = await DiffLoader.sides(for: source, repo: repo)
                }
                guard gen == generation else { return }
                sideA = a; sideB = b; sidesResolved = true
            }
            var published = false
            var entries: [Int: HunkEntry] = [:]
            // The un-highlighted diff goes on screen right away; colours follow when the highlighter is done.
            let r = await DiffLoader.load(repo: repo, a: a, b: b, ignoreWhitespace: ws, highlight: highlight) { [weak self] early in
                guard let self, gen == self.generation, !Task.isCancelled else { return }
                entries = await Self.hunkEntries(for: early, source: source, repo: repo, editing: editing, ignoreWhitespace: ws)
                guard gen == self.generation, !Task.isCancelled else { return }
                self.publish(early, entries: entries, keepPosition: keepPosition, firstPublish: true)
                published = true
            }
            if !published {
                entries = await Self.hunkEntries(for: r, source: source, repo: repo, editing: editing, ignoreWhitespace: ws)
            }
            guard gen == generation, !Task.isCancelled else { return }
            publish(r, entries: entries, keepPosition: keepPosition, firstPublish: !published)
            if let previewKey, case .document(let doc, _, _) = r,
               doc.unified.rows.count <= DiffLoader.largeFileLineLimit {
                previewCache?.store(CachedDiffPayload(key: previewKey, sideA: a, sideB: b, result: r, hunkEntries: [:]))
            }
            if let changesSession = self.changesSession,
               let key = self.cacheKey(token: self.activeRefreshToken, ignoreWhitespace: ws, highlight: highlight) {
                switch r {
                case .document, .binary, .svg, .submodule:
                    changesSession.diffCache.store(CachedDiffPayload(key: key, sideA: a, sideB: b, result: r, hunkEntries: entries))
                case .notFound, .failed:
                    break
                }
            }
            if keepPosition, self.restoredScrollY != nil {
                self.scrollRestoreToken &+= 1
            }
            isLoading = false
            loadTask = nil
            if showBlame {
                loadBlame(force: !keepPosition || sideB.revision == .workingTree || sideB.revision == .index)
            }
        }
    }

    // MARK: Blame

    /// Install a read-only file in the existing code renderer without diffing it against its parent.
    func displayFile(_ document: DiffDocument, sha: String, path: String) {
        cancelBlame()
        blameDocument = nil
        blameError = nil
        blameVersion &+= 1
        source = .commit(sha: sha, path: path)
        sideA = DiffSide(revision: .empty, path: path)
        sideB = DiffSide(revision: .commit(sha), path: path)
        sidesResolved = true
        mode = .unified
        resetViewState()
        let info = DiffSideInfo(exists: true, lineCount: document.unified.rows.count)
        publish(.document(document, a: DiffSideInfo(exists: false, lineCount: 0), b: info),
                entries: [:], keepPosition: false, firstPublish: true)
        if showBlame { loadBlame() }
    }

    /// Syntax colours arrive after the file is usable. Keep search, scroll and blame intact.
    func applyFileSyntax(_ colored: DiffDocument, replacing id: UUID) {
        guard case .document(let current, let a, let b) = result, current.id == id, colored.id != id else { return }
        result = .document(colored, a: a, b: b)
        resultVersion += 1
    }

    private func cancelBlame() {
        blameTask?.cancel()
        blameTask = nil
        isLoadingBlame = false
    }

    /// Loads blame annotations for pane B (or pane A when B is deleted/absent).
    func loadBlame(force: Bool = false) {
        guard showBlame, !isShowingVisualOrBinary else { return }
        let targetSide: DiffPaneSide
        let side: DiffSide
        if infoB?.exists == false, infoA?.exists == true {
            targetSide = .a
            side = sideA
        } else {
            targetSide = .b
            side = sideB
        }

        guard side.revision != .empty else {
            blameDocument = nil
            blameDates = [:]
            blameError = "No committed revision to blame."
            blameVersion &+= 1
            return
        }

        let revisionArg: String?
        let cacheableRevKey: String?
        switch side.revision {
        case .commit(let sha):
            revisionArg = sha
            cacheableRevKey = sha
        case .workingTree:
            revisionArg = nil
            cacheableRevKey = nil
        case .index:
            revisionArg = "HEAD"
            cacheableRevKey = nil
        case .empty, .tree, .blob:
            return
        }

        if !force,
           let existing = blameDocument,
           blameTargetSide == targetSide,
           existing.path == side.path,
           existing.revision == revisionArg {
            return
        }

        blameTask?.cancel()
        blameGeneration &+= 1
        let gen = blameGeneration
        let repo = repo
        let path = side.path
        let ignoreWS = ignoreWhitespace
        blameTargetSide = targetSide
        isLoadingBlame = true
        blameError = nil

        blameTask = Task {
            let cacheKey = cacheableRevKey.map {
                BlameCache.Key(repoPath: repo.url.path, path: path, revisionKey: $0, ignoreWhitespace: ignoreWS)
            }
            if !force, let cacheKey, let cached = await BlameCache.shared.document(for: cacheKey) {
                guard gen == blameGeneration, !Task.isCancelled else { return }
                publishBlame(cached)
                return
            }
            do {
                let doc = try await repo.blame(path: path, revision: revisionArg, ignoreWhitespace: ignoreWS)
                if let cacheKey {
                    await BlameCache.shared.store(doc, for: cacheKey)
                }
                guard gen == blameGeneration, !Task.isCancelled else { return }
                publishBlame(doc)
            } catch {
                guard gen == blameGeneration, !Task.isCancelled else { return }
                blameDocument = nil
                blameDates = [:]
                blameError = "Blame unavailable for this file."
                blameVersion &+= 1
                isLoadingBlame = false
                blameTask = nil
            }
        }
    }

    private func publishBlame(_ doc: BlameDocument) {
        let now = Date()
        var dates: [String: String] = [:]
        dates.reserveCapacity(doc.commits.count)
        for (sha, commit) in doc.commits {
            dates[sha] = commit.isUncommitted ? "working" : commit.authorDate.compactRelativeDate(relativeTo: now)
        }
        blameDocument = doc
        blameDates = dates
        blameError = nil
        blameVersion &+= 1
        isLoadingBlame = false
        blameTask = nil
    }

    /// Switches the diff to compare a prior blamed commit with its parent, keeping blame enabled.
    func blamePriorCommit(sha: String, path: String) {
        showBlame = true
        let resolvedPath = path.isEmpty ? sideB.path : path
        compareWithPrevious(sha: sha, path: resolvedPath)
    }

    private func publish(_ r: DiffLoadResult, entries: [Int: HunkEntry], keepPosition: Bool, firstPublish: Bool) {
        result = r
        hunkEntries = entries
        let allHunks = entries.values.compactMap(\.hunk)
        lineLookup = HunkPatch.lineLookup(hunks: allHunks)
        if !selectedLines.isEmpty {
            let validHunks = Set(allHunks.map(\.index))
            selectedLines = selectedLines.filter { validHunks.contains($0.hunkIndex) }
        }
        resultVersion += 1
        if isFindPresented && !findQuery.isEmpty {
            recomputeFind(jumpToFirst: false)
        } else if !findResult.isEmpty {
            findResult = .empty
            currentMatchIndex = 0
        }
        if let d = document, !d.blocks.isEmpty {
            currentChange = min(currentChange, d.blocks.count - 1)
            if !keepPosition, firstPublish { scrollRequest += 1 }
        }
    }

    /// Pairs git's hunks with the document's blocks. Whitespace-insensitive blocks no longer line up with git's
    /// hunks, so no buttons are offered then.
    private static func hunkEntries(for r: DiffLoadResult, source: DiffSource, repo: GitRepository,
                                    editing: Bool, ignoreWhitespace: Bool) async -> [Int: HunkEntry] {
        guard editing, !ignoreWhitespace, !source.isObjectSnapshot else { return [:] }
        switch r {
        case .document(let d, _, _), .svg(let d, _, _, _):
            return await DiffLoader.hunkEntries(source: source, repo: repo, document: d)
        default:
            return [:]
        }
    }

    // MARK: Navigation

    var changeCount: Int { document?.blocks.count ?? 0 }

    func nextChange() { go(to: currentChange + 1) }
    func previousChange() { go(to: currentChange - 1) }

    func go(to index: Int) {
        guard changeCount > 0 else { return }
        currentChange = max(0, min(changeCount - 1, index))
        scrollRequest += 1
    }

    func expandAll() {
        guard let l = layout else { return }
        expanded = Set(l.collapsible.indices)
    }
    func collapseAll() { expanded = [] }

    // MARK: Find

    func openFind() {
        isFindPresented = true
        focusFindToken &+= 1
        if !findQuery.isEmpty {
            recomputeFind(jumpToFirst: false)
        }
    }

    func closeFind() {
        isFindPresented = false
        findResult = .empty
        currentMatchIndex = 0
    }

    func nextMatch() {
        guard !findResult.isEmpty else { return }
        currentMatchIndex = (currentMatchIndex + 1) % findResult.count
        revealCurrentMatch()
    }

    func previousMatch() {
        guard !findResult.isEmpty else { return }
        currentMatchIndex = (currentMatchIndex - 1 + findResult.count) % findResult.count
        revealCurrentMatch()
    }

    private func recomputeFind(jumpToFirst: Bool) {
        guard isFindPresented, !findQuery.isEmpty, let layout else {
            findResult = .empty
            currentMatchIndex = 0
            return
        }
        findResult = DiffSearch.search(
            query: findQuery,
            in: layout,
            sideBySide: mode == .sideBySide,
            caseSensitive: findCaseSensitive,
            wholeWord: findWholeWord
        )
        if findResult.isEmpty {
            currentMatchIndex = 0
        } else if jumpToFirst || currentMatchIndex >= findResult.count {
            currentMatchIndex = 0
            if jumpToFirst { revealCurrentMatch() }
        }
    }

    private func revealCurrentMatch() {
        guard let match = activeFindMatch, let layout else { return }
        if let foldIndex = layout.collapsible.firstIndex(where: { $0.contains(match.rowIndex) }),
           !expanded.contains(foldIndex) {
            var next = expanded
            next.insert(foldIndex)
            expanded = next
        }
        rowScrollToken &+= 1
        rowScrollTarget = RowScrollTarget(token: rowScrollToken, rowIndex: match.rowIndex, column: match.range.lowerBound)
    }
}
