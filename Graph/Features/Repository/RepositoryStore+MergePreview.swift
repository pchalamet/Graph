import Foundation

struct MergePreviewRequest: Identifiable {
    let id = UUID()
    let sourceRef: String
}

extension RepositoryStore {
    func presentMergePreview(source: String = "") {
        guard headSHA != nil else { info("Create a commit before previewing a merge."); return }
        mergePreviewRequest = MergePreviewRequest(sourceRef: source)
    }

    func canApplyMergePreview(_ snapshot: MergePreviewSnapshot) -> Bool {
        !isBusy && !hasPendingIndexUpdate && status.operation == nil && status.isClean
            && status.branch == snapshot.identity.targetBranch && snapshot.canMerge
    }

    @discardableResult
    func applyMergePreview(_ snapshot: MergePreviewSnapshot) async -> Bool {
        guard !isBusy, status.branch == snapshot.identity.targetBranch, status.operation == nil else {
            info("Finish the current operation and refresh the preview before merging.")
            return false
        }
        isApplyingMergePreview = true
        defer { isApplyingMergePreview = false }
        let success = await performIndexUpdate("Merging preview…", success: "Merged \(snapshot.identity.sourceRef)") {
            try await $0.mergeValidatedPreview(snapshot)
        }
        if success || status.operation == .merge {
            mergePreviewRequest = nil
            if status.operation == .merge { sidebarSelection = .conflicts }
        }
        return success
    }
}
