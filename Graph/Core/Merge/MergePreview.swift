import Foundation

enum MergeIntent: String, CaseIterable, Identifiable, Sendable {
    case repositoryDefault, noFastForward, fastForwardOnly
    var id: Self { self }
    var title: String {
        switch self {
        case .repositoryDefault: "Repository Default"
        case .noFastForward: "Create Merge Commit"
        case .fastForwardOnly: "Fast-forward Only"
        }
    }
    var arguments: [String] {
        switch self {
        case .repositoryDefault: []
        case .noFastForward: ["--no-ff"]
        case .fastForwardOnly: ["--ff-only"]
        }
    }
}

enum MergeTopology: Sendable, Equatable {
    case upToDate, fastForward, mergeCommit, fastForwardBlocked
    var title: String {
        switch self {
        case .upToDate: "Already up to date"
        case .fastForward: "Fast-forward"
        case .mergeCommit: "Merge commit"
        case .fastForwardBlocked: "Fast-forward unavailable"
        }
    }
}

struct MergeStageEntry: Sendable, Equatable {
    let mode: String
    let object: GitObjectID
    let stage: Int
    let path: GitPath
}

struct MergeDiagnostic: Sendable, Identifiable, Equatable {
    let id: Int
    let paths: [GitPath]
    let kind: String
    let message: String
    var isConflict: Bool { kind.hasPrefix("CONFLICT") }
}

struct MergeTreeResult: Sendable {
    let tree: GitObjectID
    let hasConflicts: Bool
    let stages: [MergeStageEntry]
    let diagnostics: [MergeDiagnostic]
}

struct SnapshotChange: Identifiable, Sendable {
    var id: GitPath { path }
    let path: GitPath
    let oldPath: GitPath?
    let status: FileStatusCode
    let oldObject: GitObjectID?
    let newObject: GitObjectID?
    let oldMode: String
    let newMode: String
    var isGitlink: Bool { oldMode == "160000" || newMode == "160000" }
}

struct MergePreviewIdentity: Sendable, Equatable {
    let sourceRef: String
    let source: GitObjectID
    let target: GitObjectID
    let targetBranch: String?
    let intent: MergeIntent
    let contextDigest: String
}

struct MergePreviewSnapshot: Sendable {
    let identity: MergePreviewIdentity
    let topology: MergeTopology
    let result: MergeTreeResult
    let files: [SnapshotChange]
    let mergeBases: [GitObjectID]

    var conflictPaths: Set<GitPath> {
        Set(result.stages.map(\.path)).union(result.diagnostics.filter(\.isConflict).flatMap(\.paths))
    }
    var canMerge: Bool { topology != .upToDate && topology != .fastForwardBlocked && identity.targetBranch != nil }
}

struct SnapshotTreeEntry: Sendable {
    let mode: String
    let kind: String
    let object: GitObjectID
    let path: GitPath
}

struct SnapshotFileSide: Sendable {
    let label: String
    let path: GitPath
    let mode: String
    let object: GitObjectID?
    let payload: BinarySideData

    var text: String? {
        guard let data = payload.data, !BinaryAssetKind.isBinaryData(data) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}

struct MergePreviewFile: Sendable {
    let path: GitPath
    let ours: SnapshotFileSide
    let result: SnapshotFileSide
    let theirs: SnapshotFileSide
    let base: SnapshotFileSide?
    let diagnostics: [MergeDiagnostic]
}
