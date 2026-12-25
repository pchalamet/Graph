import Foundation
import Observation

@MainActor @Observable
final class MergeReviewViewModel {
    let repo: GitRepository
    let source: MergeReviewSource
    private(set) var review: MergeReviewDocument?
    private(set) var document: InspectionDocument?
    private(set) var isLoading = false
    private(set) var error: String?
    private(set) var selectedPath: GitPath?
    var raw = false
    var wrap = false
    var query = ""
    private(set) var scrollRow: Int?
    private(set) var scrollToken = 0
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var renderTask: Task<Void, Never>?
    private var generation = 0
    private var renderGeneration = 0

    init(repo: GitRepository, source: MergeReviewSource) { self.repo = repo; self.source = source }

    var files: [SnapshotFileListItem] {
        review?.sections.map { SnapshotFileListItem(path: GitPath($0.title), status: .modified, conflicted: false) } ?? []
    }

    func reload() {
        let previous = task
        cancel()
        let version = generation, repo = repo, source = source
        review = nil; document = nil; error = nil; isLoading = true
        task = Task { [weak self] in
            await previous?.value
            guard !Task.isCancelled else { return }
            do {
                let value = try await repo.mergeResolutionDiff(source)
                guard let self, self.generation == version, !Task.isCancelled else { return }
                self.review = value; self.isLoading = false
                if value.fallbackReason != nil { self.raw = true }
                self.select(value.sections.first.map { GitPath($0.title) })
            } catch is CancellationError { }
            catch {
                guard let self, self.generation == version, !Task.isCancelled else { return }
                self.error = error.localizedDescription; self.isLoading = false
            }
        }
    }

    func select(_ path: GitPath?) {
        selectedPath = path
        render()
    }

    func render() {
        renderTask?.cancel(); renderGeneration &+= 1
        document = nil; scrollRow = nil
        guard let review else { return }
        if !raw, review.fallbackReason == nil {
            document = review.sections.first { GitPath($0.title) == selectedPath }?.document
            scrollRow = document?.changeRows.first
            scrollToken &+= 1
            return
        }
        let version = renderGeneration, text = review.text
        renderTask = Task { [weak self] in
            let worker = Task.detached(priority: .userInitiated) { InspectionDocument.patch(text, title: "RAW GIT OUTPUT") }
            let value = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard let self, version == self.renderGeneration, !Task.isCancelled else { return }
            self.document = value
        }
    }

    func nextChange(_ delta: Int) {
        guard let changes = document?.changeRows, !changes.isEmpty else { return }
        let index = changes.firstIndex(of: scrollRow ?? -1) ?? (delta > 0 ? -1 : 0)
        scrollRow = changes[(index + delta + changes.count) % changes.count]; scrollToken &+= 1
    }

    func nextMatch() {
        guard let document, !query.isEmpty else { return }
        let matches = document.rows.indices.filter { document.rows[$0].cells.contains { $0.text.localizedCaseInsensitiveContains(query) } }
        guard !matches.isEmpty else { return }
        scrollRow = matches.first { $0 > (scrollRow ?? -1) } ?? matches[0]; scrollToken &+= 1
    }

    func cancel() {
        generation &+= 1; renderGeneration &+= 1
        task?.cancel(); renderTask?.cancel(); isLoading = false
    }
}
