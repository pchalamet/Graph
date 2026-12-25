import CoreServices
import Foundation

/// Watches a repository's working tree and git metadata directories via macOS FSEvents,
/// coalescing bursts into debounced `.workingTree` or `.full` reload signals.
final class RepositoryWatcher: @unchecked Sendable {
    enum ChangeScope: Int, Equatable, Sendable {
        /// Working-tree files or `.git/index` changed; `git status` and the open diff need a refresh.
        case workingTree = 0
        /// Refs, HEAD, stashes, worktrees, or merge/rebase state changed; a full reload is needed.
        case full = 1

        func merged(with other: ChangeScope) -> ChangeScope {
            rawValue >= other.rawValue ? self : other
        }
    }

    private final class CallbackBox {
        weak var owner: RepositoryWatcher?
        init(_ owner: RepositoryWatcher) { self.owner = owner }
    }

    /// Owns the FSEventStream and debounce state so `start()` / `stop()` run asynchronously on `queue`
    /// without blocking the main thread or strongly capturing `RepositoryWatcher`.
    private final class StreamState: @unchecked Sendable {
        private let lock = NSLock()
        private var stopped = false
        private var active = false

        var stream: FSEventStreamRef?
        var pendingScope: ChangeScope?
        var pendingWorkItem: DispatchWorkItem?

        var isStopped: Bool {
            lock.lock()
            defer { lock.unlock() }
            return stopped
        }

        var isActive: Bool {
            lock.lock()
            defer { lock.unlock() }
            return active && !stopped
        }

        func markStopped() {
            lock.lock()
            stopped = true
            active = false
            lock.unlock()
        }

        func setActive(_ value: Bool) {
            lock.lock()
            active = value && !stopped
            lock.unlock()
        }

        func teardownOnQueue() {
            pendingWorkItem?.cancel()
            pendingWorkItem = nil
            pendingScope = nil
            if let stream {
                FSEventStreamStop(stream)
                FSEventStreamInvalidate(stream)
                FSEventStreamRelease(stream)
                self.stream = nil
            }
            setActive(false)
        }
    }

    private let workingTreePath: String
    private let gitDirPath: String
    private let commonDirPath: String
    private let debounce: TimeInterval
    private let queue: DispatchQueue
    private let onChange: @Sendable (ChangeScope) -> Void
    private let state = StreamState()

    var isActive: Bool { state.isActive }

    init(
        workingTree: URL,
        gitDir: URL,
        commonDir: URL,
        debounce: TimeInterval = 0.3,
        onChange: @escaping @Sendable (ChangeScope) -> Void
    ) {
        self.workingTreePath = Self.realDirectoryPath(workingTree.path)
        self.gitDirPath = Self.realDirectoryPath(gitDir.path)
        self.commonDirPath = Self.realDirectoryPath(commonDir.path)
        self.debounce = debounce
        self.queue = DispatchQueue(label: "com.trongduong.graph.watcher.\(UUID().uuidString)", qos: .utility)
        self.onChange = onChange
    }

    deinit {
        stop()
    }

    /// Starts streaming file-system events off the caller's thread. Safe to call once; subsequent calls are no-ops.
    func start() {
        let state = self.state
        let workingTreePath = self.workingTreePath
        let gitDirPath = self.gitDirPath
        let commonDirPath = self.commonDirPath
        let debounce = self.debounce
        let queue = self.queue

        queue.async { [weak self] in
            guard let self, !state.isStopped, state.stream == nil else { return }
            let paths = Self.watchedRoots(workingTree: workingTreePath, gitDir: gitDirPath, commonDir: commonDirPath)
            guard !paths.isEmpty else { return }

            let box = CallbackBox(self)
            var context = FSEventStreamContext(
                version: 0,
                info: Unmanaged.passUnretained(box).toOpaque(),
                retain: { info in
                    guard let info else { return nil }
                    let retained = Unmanaged<CallbackBox>.fromOpaque(info).retain()
                    return UnsafeRawPointer(retained.toOpaque())
                },
                release: { info in
                    guard let info else { return }
                    Unmanaged<CallbackBox>.fromOpaque(info).release()
                },
                copyDescription: nil
            )

            let flags = FSEventStreamCreateFlags(
                kFSEventStreamCreateFlagUseCFTypes
                    | kFSEventStreamCreateFlagFileEvents
                    | kFSEventStreamCreateFlagNoDefer
            )

            let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, _, _ in
                guard let info, numEvents > 0 else { return }
                let box = Unmanaged<CallbackBox>.fromOpaque(info).takeUnretainedValue()
                guard let watcher = box.owner else { return }
                let cfArray = Unmanaged<CFArray>.fromOpaque(eventPaths).takeUnretainedValue()
                guard let paths = (cfArray as NSArray) as? [String] else { return }
                watcher.handleRawPaths(paths)
            }

            let created: FSEventStreamRef? = withExtendedLifetime(box) {
                FSEventStreamCreate(
                    kCFAllocatorDefault,
                    callback,
                    &context,
                    paths as CFArray,
                    FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
                    min(0.15, debounce),
                    flags
                )
            }
            guard let created else { return }

            if state.isStopped {
                FSEventStreamRelease(created)
                return
            }

            FSEventStreamSetDispatchQueue(created, queue)
            if FSEventStreamStart(created) {
                state.stream = created
                state.setActive(true)
            } else {
                FSEventStreamInvalidate(created)
                FSEventStreamRelease(created)
            }
        }
    }

    /// Stops streaming immediately for callbacks and releases the FSEventStream asynchronously off the main thread.
    func stop() {
        let state = self.state
        state.markStopped()
        queue.async {
            state.teardownOnQueue()
        }
    }

    private func handleRawPaths(_ rawPaths: [String]) {
        guard !state.isStopped else { return }
        guard let scope = Self.classify(
            paths: rawPaths,
            workingTree: workingTreePath,
            gitDir: gitDirPath,
            commonDir: commonDirPath
        ) else { return }

        state.pendingScope = state.pendingScope.map { $0.merged(with: scope) } ?? scope
        state.pendingWorkItem?.cancel()

        let state = self.state
        let onChange = self.onChange
        let work = DispatchWorkItem {
            guard !state.isStopped, let scope = state.pendingScope else { return }
            state.pendingScope = nil
            state.pendingWorkItem = nil
            onChange(scope)
        }
        state.pendingWorkItem = work
        queue.asyncAfter(deadline: .now() + debounce, execute: work)
    }

    // MARK: - Pure path logic (unit-testable)

    /// Resolves symlinks using POSIX `realpath` so `/var/...` and `/tmp/...` match kernel FSEvents `/private/...` paths
    /// (`URL.resolvingSymlinksInPath()` strips `/private` on macOS).
    static func realDirectoryPath(_ path: String) -> String {
        if let resolved = realpath(path, nil) {
            defer { free(resolved) }
            return normalizeDirectory(String(cString: resolved))
        }
        return normalizeDirectory(path)
    }

    static func normalizeDirectory(_ path: String) -> String {
        var trimmed = path
        while trimmed.count > 1 && trimmed.hasSuffix("/") {
            trimmed.removeLast()
        }
        return trimmed
    }

    /// Minimal set of directory roots to watch (avoids watching a child whose parent is already watched).
    static func watchedRoots(workingTree: String, gitDir: String, commonDir: String) -> [String] {
        let candidates = [workingTree, gitDir, commonDir]
            .map(normalizeDirectory)
            .filter { !$0.isEmpty }
        var unique: [String] = []
        for path in candidates where !unique.contains(path) {
            unique.append(path)
        }
        // Keep only roots that are not nested inside another watched root.
        return unique.filter { candidate in
            !unique.contains { other in
                other != candidate && isPath(candidate, inside: other)
            }
        }
    }

    /// Classifies a batch of changed paths into the minimum reload scope needed, or `nil` if ignorable.
    static func classify(
        paths: [String],
        workingTree: String,
        gitDir: String,
        commonDir: String
    ) -> ChangeScope? {
        let wt = normalizeDirectory(workingTree)
        let gd = normalizeDirectory(gitDir)
        let cd = normalizeDirectory(commonDir)

        var result: ChangeScope?
        for rawPath in paths {
            let path = normalizeDirectory(rawPath)
            guard let scope = classifySingle(path: path, workingTree: wt, gitDir: gd, commonDir: cd) else { continue }
            result = result.map { $0.merged(with: scope) } ?? scope
            if result == .full { return .full }
        }
        return result
    }

    /// Ephemeral build/dependency/cache directories ignored by working-tree FSEvents classification so builds
    /// and package installs do not spam `git status` reloads.
    static let ignoredWorkingTreeDirectories: Set<String> = [
        ".build",
        "DerivedData",
        "node_modules",
        ".next",
        ".turbo",
        ".nuxt",
        ".svelte-kit",
        "__pycache__",
        ".pytest_cache",
        ".mypy_cache",
        ".ruff_cache",
        ".venv",
        ".tox",
        ".gradle",
    ]

    private static func classifySingle(
        path: String,
        workingTree: String,
        gitDir: String,
        commonDir: String
    ) -> ChangeScope? {
        let lastComponent = (path as NSString).lastPathComponent
        if lastComponent == ".DS_Store" || lastComponent.hasSuffix(".lock") {
            return nil
        }

        // Check git metadata directories first (gitDir may be inside workingTree).
        if let rel = relativePath(of: path, inside: gitDir) {
            return classifyGitMetadata(relativePath: rel)
        }
        if commonDir != gitDir, let rel = relativePath(of: path, inside: commonDir) {
            return classifyGitMetadata(relativePath: rel)
        }

        // Regular working tree file change.
        if let rel = relativePath(of: path, inside: workingTree), !rel.isEmpty {
            if rel == ".git" || rel.hasPrefix(".git/") { return nil }
            let components = rel.split(separator: "/")
            if components.dropLast().contains(where: { ignoredWorkingTreeDirectories.contains(String($0)) }) {
                return nil
            }
            if rel == ".gitmodules" { return .full }
            return .workingTree
        }
        return nil
    }

    private static func classifyGitMetadata(relativePath rel: String) -> ChangeScope? {
        guard !rel.isEmpty else { return nil }
        let last = (rel as NSString).lastPathComponent
        if last.hasSuffix(".lock") || last == "gc.pid" || last == "COMMIT_EDITMSG" {
            return nil
        }
        if rel == "index" {
            return .workingTree
        }
        if rel.hasPrefix("modules/") {
            if rel.contains("/objects/") || rel.hasSuffix("/objects") || rel.contains("/logs/") {
                return nil
            }
            if last == "index" {
                return .workingTree
            }
            return .full
        }
        if rel == "HEAD"
            || rel == "packed-refs"
            || rel == "FETCH_HEAD"
            || rel == "ORIG_HEAD"
            || rel == "MERGE_HEAD"
            || rel == "MERGE_MSG"
            || rel == "CHERRY_PICK_HEAD"
            || rel == "REVERT_HEAD"
            || rel == "config"
            || rel == "shallow"
            || rel == "info/grafts"
            || rel == "config.worktree"
            || rel.hasPrefix("reftable/")
            || rel == "info/exclude"
            || rel.hasPrefix("refs/")
            || rel == "refs"
            || rel.hasPrefix("rebase-merge")
            || rel.hasPrefix("rebase-apply")
            || rel.hasPrefix("worktrees")
            || rel == "modules"
            || rel == "logs/refs/stash" {
            return .full
        }
        return nil
    }

    private static func isPath(_ path: String, inside directory: String) -> Bool {
        if directory == "/" { return path.hasPrefix("/") && path != "/" }
        return path.hasPrefix(directory + "/")
    }

    private static func relativePath(of path: String, inside directory: String) -> String? {
        if path == directory { return "" }
        if directory == "/" {
            return path.hasPrefix("/") ? String(path.dropFirst()) : nil
        }
        let prefix = directory + "/"
        guard path.hasPrefix(prefix) else { return nil }
        return String(path.dropFirst(prefix.count))
    }
}
