import Foundation

struct CommitSnapshot: Sendable {
    let files: [CommitFile]
    let submodules: [String: String]
    let links: Set<String>
}

extension GitRepository {
    /// List paths in one read so the tree can compress single-child directories.
    /// No blobs or working-copy contents are read until the user opens a file.
    func snapshot(_ sha: String) async throws -> CommitSnapshot {
        let data = try await rawData(["ls-tree", "-rz", "--end-of-options", sha])
        var files: [CommitFile] = []
        var submodules: [String: String] = [:]
        var links = Set<String>()
        for record in data.split(separator: 0) {
            try Task.checkCancellation()
            guard let tab = record.firstIndex(of: 9),
                  let path = String(data: record[record.index(after: tab)...], encoding: .utf8)
            else { throw CocoaError(.fileReadInapplicableStringEncoding) }
            let metadata = record[..<tab]
            if metadata.starts(with: "160000 ".utf8) {
                submodules[path] = String(decoding: metadata.split(separator: 32).last ?? Data(), as: UTF8.self)
            } else if metadata.starts(with: "120000 ".utf8) {
                links.insert(path)
            }
            files.append(CommitFile(path: path, oldPath: nil, status: .unmodified, additions: 0, deletions: 0))
        }
        return CommitSnapshot(files: files, submodules: submodules, links: links)
    }
}
