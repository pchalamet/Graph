import Foundation
import Observation

@MainActor @Observable
final class MergePreviewViewModel {
    let repo: GitRepository
    var sourceRef: String
    var intent: MergeIntent = .repositoryDefault
    private(set) var snapshot: MergePreviewSnapshot?
    private(set) var selectedPath: GitPath?
    private(set) var file: MergePreviewFile?
    private(set) var document: InspectionDocument?
    private(set) var isLoading = false
    private(set) var isLoadingFile = false
    private(set) var errorMessage: String?
    private(set) var fileError: String?
    private(set) var isStale = false
    var fileFilter = ""
    var conflictsOnly = false
    var showBase = false
    var wrap = true
    var query = "" { didSet { matchPosition = -1 } }
    private(set) var scrollRow: Int?
    private(set) var scrollToken = 0
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var fileTask: Task<Void, Never>?
    @ObservationIgnored private var buildTask: Task<Void, Never>?
    private var generation = 0
    private var fileGeneration = 0
    private var buildGeneration = 0
    private var matchPosition = -1

    init(repo: GitRepository, sourceRef: String) { self.repo = repo; self.sourceRef = sourceRef }

    var inputMatches: Bool {
        snapshot?.identity.sourceRef == sourceRef.trimmingCharacters(in: .whitespacesAndNewlines)
            && snapshot?.identity.intent == intent && !isStale && !isLoading
    }

    var visibleFiles: [SnapshotFileListItem] {
        guard let snapshot else { return [] }
        let conflicts = snapshot.conflictPaths
        let filter = fileFilter.trimmingCharacters(in: .whitespacesAndNewlines)
        return snapshot.files.compactMap {
            guard (!conflictsOnly || conflicts.contains($0.path)),
                  filter.isEmpty || $0.path.display.localizedCaseInsensitiveContains(filter) else { return nil }
            return SnapshotFileListItem(path: $0.path, status: $0.status, conflicted: conflicts.contains($0.path))
        }
    }

    var diagnostics: String {
        snapshot?.result.diagnostics.map { "\($0.kind)\n\($0.paths.map(\.display).joined(separator: " · "))\n\($0.message)" }
            .joined(separator: "\n\n") ?? ""
    }

    func reload() {
        let previousLoad = loadTask, previousFile = fileTask
        cancel()
        generation &+= 1
        let version = generation, repo = repo, source = sourceRef.trimmingCharacters(in: .whitespacesAndNewlines), mode = intent
        snapshot = nil; file = nil; document = nil; errorMessage = nil; fileError = nil; isStale = false
        guard !source.isEmpty else { return }
        isLoading = true
        loadTask = Task { [weak self] in
            // Keep the presentation's process slot until cancellation has actually drained its pipes.
            await previousLoad?.value
            await previousFile?.value
            guard !Task.isCancelled else { return }
            do {
                let value = try await repo.mergePreview(source: source, intent: mode)
                guard let self, version == self.generation, !Task.isCancelled else { return }
                self.snapshot = value
                self.isLoading = false
                self.select(value.files.first(where: { $0.path == self.selectedPath })?.path ?? value.files.first?.path)
            } catch is CancellationError { }
            catch {
                guard let self, version == self.generation, !Task.isCancelled else { return }
                self.errorMessage = error.localizedDescription
                self.isLoading = false
            }
        }
    }

    func select(_ path: GitPath?) {
        let previousFile = fileTask
        fileTask?.cancel(); buildTask?.cancel()
        fileGeneration &+= 1
        selectedPath = path; file = nil; document = nil; fileError = nil
        guard let snapshot, let path, let change = snapshot.files.first(where: { $0.path == path }) else {
            isLoadingFile = false; return
        }
        let version = fileGeneration, repo = repo
        isLoadingFile = true
        fileTask = Task { [weak self] in
            await previousFile?.value
            guard !Task.isCancelled else { return }
            do {
                let value = try await repo.mergePreviewFile(snapshot, file: change)
                guard let self, version == self.fileGeneration, !Task.isCancelled else { return }
                self.file = value
                if value.base == nil { self.showBase = false }
                self.rebuildDocument()
            } catch is CancellationError { }
            catch {
                guard let self, version == self.fileGeneration, !Task.isCancelled else { return }
                self.fileError = error.localizedDescription
                self.isLoadingFile = false
            }
        }
    }

    func rebuildDocument() {
        buildTask?.cancel()
        buildGeneration &+= 1
        document = nil
        guard let file else { isLoadingFile = false; return }
        let sides = [showBase ? file.base : file.ours, file.result, file.theirs].compactMap { $0 }
        guard sides.contains(where: { $0.payload.exists }),
              sides.allSatisfy({ !$0.payload.exists || $0.text != nil }) else { isLoadingFile = false; return }
        let version = buildGeneration, base = showBase
        isLoadingFile = true
        buildTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { InspectionDocument.merge(file, showBase: base) }
            let value = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard let self, version == self.buildGeneration, !Task.isCancelled else { return }
            self.document = value
            self.isLoadingFile = false
            self.scrollRow = value.changeRows.first ?? 0
            self.scrollToken &+= 1
        }
    }

    func nextChange(_ delta: Int) {
        guard let changes = document?.changeRows, !changes.isEmpty else { return }
        let current = changes.firstIndex(of: scrollRow ?? -1) ?? (delta > 0 ? -1 : 0)
        scrollRow = changes[(current + delta + changes.count) % changes.count]
        scrollToken &+= 1
    }

    func nextMatch() {
        guard let document, !query.isEmpty else { return }
        let matches = document.rows.indices.filter { document.rows[$0].cells.contains { $0.text.localizedCaseInsensitiveContains(query) } }
        guard !matches.isEmpty else { return }
        matchPosition = (matchPosition + 1) % matches.count
        scrollRow = matches[matchPosition]; scrollToken &+= 1
    }

    func markStale(_ message: String?) { isStale = true; errorMessage = message ?? "Refresh the preview before merging." }

    func cancel() {
        generation &+= 1; fileGeneration &+= 1; buildGeneration &+= 1
        loadTask?.cancel(); fileTask?.cancel(); buildTask?.cancel()
        isLoading = false; isLoadingFile = false
    }
}
