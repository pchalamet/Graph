import Foundation

extension GitRepository {
    func mergePreview(source sourceRef: String, intent: MergeIntent = .repositoryDefault) async throws -> MergePreviewSnapshot {
        try await requireLocalInspection()
        guard try await capabilities().supportsMergePreview else {
            throw GitInspectionError.unsupported("Merge Preview needs Git 2.39 or later with structured merge-tree output. The existing Merge action is still available.")
        }
        async let sourceTask = resolveCommit(sourceRef)
        async let targetTask = resolveCommit("HEAD")
        let branch = try await currentBranch()
        let (source, target) = try await (sourceTask, targetTask)
        let context = try await mergeContextDigest()
        let effective = try await effectiveMergeIntent(intent, branch: branch)
        async let sourceInTarget = inspectAncestor(source, of: target)
        async let targetInSource = inspectAncestor(target, of: source)
        let (contained, contains) = try await (sourceInTarget, targetInSource)
        let topology: MergeTopology
        if contained { topology = .upToDate }
        else if contains && effective != .noFastForward { topology = .fastForward }
        else if effective == .fastForwardOnly { topology = .fastForwardBlocked }
        else { topology = .mergeCommit }

        let output = try await rawResult(["merge-tree", "--write-tree", "-z", "--messages", target.value, source.value])
        let result = try MergeTreeParser.parse(output)
        var files = try await snapshotChanges(from: target, to: result.tree)
        let known = Set(files.map(\.path))
        let conflictPaths = Set(result.stages.map(\.path)).union(result.diagnostics.filter(\.isConflict).flatMap(\.paths))
        for path in conflictPaths where !known.contains(path) {
            let stages = result.stages.filter { $0.path == path }
            let ours = stages.first { $0.stage == 2 }
            files.append(SnapshotChange(path: path, oldPath: nil, status: .unmerged,
                                        oldObject: ours?.object, newObject: nil,
                                        oldMode: ours?.mode ?? "000000", newMode: "000000"))
        }
        files.sort { $0.path.display.localizedStandardCompare($1.path.display) == .orderedAscending }
        let baseResult = try await rawResult(["merge-base", "--all", target.value, source.value], maxOutputBytes: 65_536)
        try baseResult.requireSuccess(command: ["merge-base"], allowed: [0, 1])
        let bases = baseResult.text.split(whereSeparator: \.isWhitespace).compactMap { GitObjectID(String($0)) }
        async let finalSource = resolveCommit(sourceRef)
        async let finalTarget = resolveCommit("HEAD")
        let finalBranch = try await currentBranch()
        let finalContext = try await mergeContextDigest()
        guard try await finalSource == source, try await finalTarget == target,
              finalBranch == branch, finalContext == context else { throw GitInspectionError.stalePreview }
        return MergePreviewSnapshot(identity: MergePreviewIdentity(sourceRef: sourceRef, source: source, target: target,
                                                                   targetBranch: branch, intent: intent, contextDigest: context),
                                    topology: topology, result: result, files: files, mergeBases: bases)
    }

    func inspectAncestor(_ ancestor: GitObjectID, of descendant: GitObjectID) async throws -> Bool {
        let args = ["merge-base", "--is-ancestor", ancestor.value, descendant.value]
        let result = try await rawResult(args, maxOutputBytes: 65_536)
        try result.requireSuccess(command: args, allowed: [0, 1])
        return result.status == 0
    }

    /// Always re-compute before applying; metadata fingerprints alone cannot detect every external driver change.
    func mergeValidatedPreview(_ snapshot: MergePreviewSnapshot) async throws {
        guard snapshot.canMerge else {
            throw GitInspectionError.unsupported("This preview cannot be merged in the current checkout.")
        }
        guard try await currentOperation() == nil, try await !hasUncommittedChanges() else {
            throw GitInspectionError.unsupported("Commit or stash your changes and finish the current operation before merging.")
        }
        let fresh = try await mergePreview(source: snapshot.identity.sourceRef, intent: snapshot.identity.intent)
        guard fresh.identity == snapshot.identity, fresh.topology == snapshot.topology,
              fresh.result.tree == snapshot.result.tree, fresh.result.hasConflicts == snapshot.result.hasConflicts,
              fresh.result.stages == snapshot.result.stages else { throw GitInspectionError.stalePreview }
        guard try await currentBranch() == snapshot.identity.targetBranch,
              try await resolveCommit("HEAD") == snapshot.identity.target,
              try await resolveCommit(snapshot.identity.sourceRef) == snapshot.identity.source,
              try await currentOperation() == nil, try await !hasUncommittedChanges() else {
            throw GitInspectionError.stalePreview
        }
        let args = ["merge", "--no-edit"] + snapshot.identity.intent.arguments + [snapshot.identity.source.value]
        let result = try await rawResult(args, timeout: nil, environment: [:])
        try result.requireSuccess(command: args)
    }

    func mergePreviewFile(_ snapshot: MergePreviewSnapshot, file: SnapshotChange) async throws -> MergePreviewFile {
        let stages = snapshot.result.stages.filter { $0.path == file.path }
        let conflicted = !stages.isEmpty
        let identity = snapshot.identity
        async let oursTask = snapshotSide(label: identity.targetBranch ?? "HEAD", path: file.oldPath ?? file.path,
                                           tree: conflicted ? nil : identity.target, stage: stages.first { $0.stage == 2 })
        async let resultTask = snapshotSide(label: "Merge Result", path: file.path, tree: snapshot.result.tree)
        let (ours, result) = try await (oursTask, resultTask)
        async let theirsTask = snapshotSide(label: identity.sourceRef, path: file.path,
                                             tree: conflicted ? nil : identity.source, stage: stages.first { $0.stage == 3 })
        let base: SnapshotFileSide?
        if let stage = stages.first(where: { $0.stage == 1 }) {
            base = try await snapshotSide(label: "Base", path: file.path, tree: nil, stage: stage)
        } else if !conflicted, snapshot.mergeBases.count == 1 {
            base = try await snapshotSide(label: "Base", path: file.oldPath ?? file.path, tree: snapshot.mergeBases.first)
        } else { base = nil }
        return MergePreviewFile(path: file.path, ours: ours, result: result, theirs: try await theirsTask, base: base,
                                diagnostics: snapshot.result.diagnostics.filter { $0.paths.contains(file.path) })
    }
}
