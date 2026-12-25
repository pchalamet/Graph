import Foundation

extension GitRepository {
    /// Large snapshot diffs use Git over owned temporary bytes, never an accidental working-tree path.
    func snapshotDiffText(a: DiffSide, b: DiffSide, context: Int, ignoreWhitespace: Bool) async throws -> String {
        async let old = DiffLoader.blob(a, repo: self)
        async let new = DiffLoader.blob(b, repo: self)
        let (oldBlob, newBlob) = try await (old, new)
        guard !oldBlob.isTooLargeForPreview, !newBlob.isTooLargeForPreview else {
            throw GitInspectionError.unsupported("This snapshot is too large for a text diff.")
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("graph-snapshot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let oldURL = folder.appendingPathComponent("before"), newURL = folder.appendingPathComponent("after")
        try (oldBlob.data ?? Data()).write(to: oldURL)
        try (newBlob.data ?? Data()).write(to: newURL)
        var args = ["diff", "--no-index", "--no-ext-diff", "--no-textconv", "--no-color", "-U\(context)"]
        if ignoreWhitespace { args.append("-w") }
        args += ["--", oldURL.path, newURL.path]
        let result = try await rawResult(args)
        try result.requireSuccess(command: args, allowed: [0, 1])
        return result.text
    }
}
