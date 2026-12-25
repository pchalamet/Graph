import Foundation

extension GitRepository {
    func resolveCommit(_ ref: String) async throws -> GitObjectID {
        let args = ["rev-parse", "--verify", "--end-of-options", "\(ref)^{commit}"]
        let output = try await rawResult(args, maxOutputBytes: 65_536)
        try output.requireSuccess(command: args)
        guard let oid = GitObjectID(output.text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw GitInspectionError.invalidOutput("commit object")
        }
        return oid
    }

    func snapshotChanges(from base: GitObjectID, to target: GitObjectID) async throws -> [SnapshotChange] {
        let args = ["diff", "--raw", "--no-abbrev", "-z", "-M", "--no-ext-diff", "--no-textconv",
                    base.value, target.value, "--"]
        let result = try await rawResult(args)
        try result.requireSuccess(command: args)
        return try SnapshotChangeParser.parse(result.stdout)
    }

    func snapshotTree(_ tree: GitObjectID, path: GitPath? = nil, recursive: Bool = false) async throws -> [SnapshotTreeEntry] {
        var args = ["--literal-pathspecs", "ls-tree", "-z", "--full-tree"]
        if recursive || path?.string == nil && path != nil { args.append("-r") }
        args.append(tree.value)
        if let string = path?.string { args += ["--", string] }
        let result = try await rawResult(args)
        try result.requireSuccess(command: args)
        let entries = try SnapshotChangeParser.treeEntries(result.stdout)
        if let path { return entries.filter { $0.path == path } }
        return entries
    }

    func snapshotBlob(_ object: GitObjectID?, mode: String = "100644",
                      maxBytes: Int64 = BinaryDiffPayload.defaultMaxPreviewBytes) async throws -> BinarySideData {
        try await requireLocalInspection()
        guard let object else { return .missing }
        if mode == "160000" || mode == "040000" {
            return BinarySideData(exists: true, byteSize: 0, sha256: nil, isTooLargeForPreview: false, data: nil)
        }
        let sizeArgs = ["cat-file", "-s", object.value]
        let sizeResult = try await rawResult(sizeArgs, maxOutputBytes: 65_536)
        try sizeResult.requireSuccess(command: sizeArgs)
        guard let size = Int64(sizeResult.text.trimmingCharacters(in: .whitespacesAndNewlines)), size >= 0 else {
            throw GitInspectionError.invalidOutput("blob size")
        }
        if size > maxBytes {
            return BinarySideData(exists: true, byteSize: size, sha256: nil, isTooLargeForPreview: true, data: nil)
        }
        let args = ["cat-file", "blob", object.value]
        let result = try await rawResult(args, maxOutputBytes: Int(maxBytes) + 1)
        try result.requireSuccess(command: args)
        return BinarySideData(exists: true, byteSize: size, sha256: BinarySideData.sha256Hex(of: result.stdout),
                              isTooLargeForPreview: false, data: result.stdout)
    }

    func snapshotSide(label: String, path: GitPath, tree: GitObjectID?,
                      stage: MergeStageEntry? = nil) async throws -> SnapshotFileSide {
        let entry: SnapshotTreeEntry?
        if stage == nil, let tree { entry = try await snapshotTree(tree, path: path).first }
        else { entry = nil }
        let object = stage?.object ?? entry?.object
        let mode = stage?.mode ?? entry?.mode ?? "000000"
        return SnapshotFileSide(label: label, path: stage?.path ?? path, mode: mode, object: object,
                                payload: try await snapshotBlob(object, mode: mode))
    }
}
