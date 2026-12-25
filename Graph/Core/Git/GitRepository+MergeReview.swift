import Foundation

enum MergeReviewSource: Hashable, Sendable {
    case commit(String)
    case resolutionChanges

    var title: String {
        switch self {
        case .commit: "Review Merge Resolution"
        case .resolutionChanges: "Changes Made While Resolving"
        }
    }
}

extension GitRepository {
    func mergeResolutionDiff(_ source: MergeReviewSource) async throws -> MergeReviewDocument {
        try await requireLocalInspection()
        let args: [String]
        var autoTree: GitObjectID?
        switch source {
        case .commit(let ref):
            guard try await capabilities().supportsRemergeDiff else {
                throw GitInspectionError.unsupported("Review Merge Resolution requires Git 2.35 or later.")
            }
            let oid = try await resolveCommit(ref)
            let parents = try await rawResult(["rev-list", "--parents", "-n", "1", oid.value], maxOutputBytes: 65_536)
            try parents.requireSuccess(command: ["rev-list"])
            guard parents.text.split(whereSeparator: \.isWhitespace).count == 3 else {
                throw GitInspectionError.unsupported("Resolution review supports commits with exactly two parents.")
            }
            args = ["-c", "diff.mnemonicPrefix=false", "show", "--remerge-diff", "--format=", "--no-color", "--no-ext-diff",
                    "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/", oid.value, "--"]
        case .resolutionChanges:
            let tree = try await autoMergeTree()
            autoTree = tree
            args = ["-c", "diff.mnemonicPrefix=false", "diff", "--no-color", "--no-ext-diff", "--no-textconv",
                    "--src-prefix=a/", "--dst-prefix=b/", tree.value, "--"]
        }
        let result = try await rawResult(args)
        try result.requireSuccess(command: args)
        if case .resolutionChanges = source {
            // A completed/aborted operation invalidates the worktree-local AUTO_MERGE source.
            guard try await autoMergeTree() == autoTree else {
                throw GitInspectionError.unsupported("The operation ended. AUTO_MERGE is no longer available.")
            }
        }
        return RemergeDiffParser.parse(result.stdout)
    }

    func autoMergeTree() async throws -> GitObjectID {
        guard try await currentOperation() != nil else {
            throw GitInspectionError.unsupported("There is no operation with an AUTO_MERGE snapshot in this worktree.")
        }
        let args = ["rev-parse", "--verify", "AUTO_MERGE^{tree}"]
        let result = try await rawResult(args, maxOutputBytes: 65_536)
        guard result.status == 0, let tree = GitObjectID(result.text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw GitInspectionError.unsupported("This worktree has no AUTO_MERGE snapshot. It is created by the ort strategy when a merge conflicts.")
        }
        return tree
    }
}
