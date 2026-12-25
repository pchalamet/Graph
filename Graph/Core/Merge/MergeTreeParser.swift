import Foundation

enum MergeTreeParser {
    static func parse(_ output: GitCommandResult) throws -> MergeTreeResult {
        try output.requireSuccess(command: ["merge-tree"], allowed: [0, 1])
        var records = try GitByteRecords(output.stdout, context: "merge preview")
        guard let tree = GitObjectID(try records.text("merge tree object")) else {
            throw GitInspectionError.invalidOutput("merge tree object")
        }
        var stages: [MergeStageEntry] = []
        while let record = records.peek, !record.isEmpty {
            let data = try records.next("merge stages")
            guard let tab = data.firstIndex(of: 9), tab < data.index(before: data.endIndex) else {
                throw GitInspectionError.invalidOutput("merge stage")
            }
            let fields = String(decoding: data[..<tab], as: UTF8.self).split(separator: " ")
            guard fields.count == 3, validMode(String(fields[0])),
                  let oid = GitObjectID(String(fields[1])),
                  let stage = Int(fields[2]), (1...3).contains(stage) else {
                throw GitInspectionError.invalidOutput("merge stage")
            }
            stages.append(MergeStageEntry(mode: String(fields[0]), object: oid, stage: stage,
                                          path: GitPath(bytes: Data(data[data.index(after: tab)...]))))
        }
        if !records.isAtEnd { _ = try records.next("merge section separator") }
        else if !stages.isEmpty { throw GitInspectionError.invalidOutput("merge section separator") }
        var diagnostics: [MergeDiagnostic] = []
        while !records.isAtEnd {
            let countText = try records.text("merge diagnostic")
            guard let count = Int(countText), count >= 0, count <= 10_000,
                  records.remaining >= count + 2 else {
                throw GitInspectionError.invalidOutput("merge diagnostic paths")
            }
            var paths: [GitPath] = []
            for _ in 0..<count { paths.append(GitPath(bytes: try records.next("merge diagnostic path"))) }
            let kind = try records.text("merge diagnostic type")
            guard !kind.isEmpty else { throw GitInspectionError.invalidOutput("merge diagnostic type") }
            let message = try records.text("merge diagnostic message")
            diagnostics.append(MergeDiagnostic(id: diagnostics.count, paths: paths, kind: kind, message: message))
        }
        return MergeTreeResult(tree: tree, hasConflicts: output.status == 1, stages: stages, diagnostics: diagnostics)
    }

    static func validMode(_ mode: String) -> Bool {
        mode.utf8.count == 6 && mode.utf8.allSatisfy { (48...55).contains($0) }
    }
}
