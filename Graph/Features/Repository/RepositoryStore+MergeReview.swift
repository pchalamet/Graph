import Foundation

struct MergeReviewRequest: Identifiable {
    let id = UUID()
    let source: MergeReviewSource
}

extension RepositoryStore {
    func presentMergeReview(_ source: MergeReviewSource) {
        mergeReviewRequest = MergeReviewRequest(source: source)
    }
}
