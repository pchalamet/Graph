import CGitKit
import Foundation

/// Local, read-only fast paths. A nil result asks the caller to use Git, including
/// for unsupported formats, missing objects in partial clones and revision syntax.
struct LocalGitReader: Sendable {
    let directory: URL

    // One initialization for the process. Handles never escape an operation or cross threads.
    private static let available: Bool = {
        let env = ProcessInfo.processInfo.environment
        let overrides = ["GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE",
                         "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_REPLACE_REF_BASE"]
        return !overrides.contains { env[$0] != nil } && git_libgit2_init() > 0
    }()

    private func read<T>(_ body: (OpaquePointer) -> T?) -> T? {
        var repo: OpaquePointer?
        guard Self.available, git_repository_open(&repo, directory.path) == 0, let repo else { return nil }
        defer { git_repository_free(repo) }
        return body(repo)
    }

    private func hex(_ id: UnsafePointer<git_oid>) -> String {
        var buffer = [CChar](repeating: 0, count: 41)
        git_oid_tostr(&buffer, 41, id)
        return String(cString: buffer)
    }

    func headSHA() -> String? {
        read { repo in
            var id = git_oid()
            guard git_reference_name_to_id(&id, repo, "HEAD") == 0 else { return nil }
            return hex(&id)
        }
    }

    // Git can replace any object in the path, including an intermediate tree.
    private func hasReplacements(_ repo: OpaquePointer) -> Bool {
        git_reference_foreach_glob(repo, "refs/replace/*", { _, _ in 1 }, nil) != 0
    }

    private func withCommit<T>(_ repo: OpaquePointer, _ revision: String, _ body: (OpaquePointer) -> T?) -> T? {
        var id = git_oid()
        if revision == "HEAD" {
            guard git_reference_name_to_id(&id, repo, "HEAD") == 0 else { return nil }
        } else {
            guard revision.utf8.count == 40, git_oid_fromstr(&id, revision) == 0 else { return nil }
        }
        guard !hasReplacements(repo) else { return nil }
        var commit: OpaquePointer?
        guard git_commit_lookup(&commit, repo, &id) == 0, let commit else { return nil }
        defer { git_commit_free(commit) }
        return body(commit)
    }

    func commit(_ revision: String) -> Commit? {
        read { repo in
            guard git_repository_is_shallow(repo) == 0,
                  let common = git_repository_commondir(repo),
                  !FileManager.default.fileExists(atPath: String(cString: common) + "info/grafts") else { return nil }
            return withCommit(repo, revision) { commit in
                guard git_commit_message_encoding(commit) == nil,
                      let author = git_commit_author(commit)?.pointee,
                      let name = String(validatingUTF8: author.name),
                      let email = String(validatingUTF8: author.email),
                      let summary = git_commit_summary(commit),
                      let subject = String(validatingUTF8: summary) else { return nil }
                var body = ""
                if let raw = git_commit_body(commit) {
                    guard let text = String(validatingUTF8: raw) else { return nil }
                    body = text.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                let parents = (0..<git_commit_parentcount(commit)).map { hex(git_commit_parent_id(commit, $0)) }
                return Commit(id: hex(git_commit_id(commit)), parents: parents, authorName: name,
                              authorEmail: email, date: Date(timeIntervalSince1970: Double(author.when.time)),
                              subject: subject, body: body)
            }
        }
    }

    private func blobID(_ repo: OpaquePointer, path: String, revision: String) -> git_oid? {
        if let stage = [":": Int32(0), ":1:": 1, ":2:": 2, ":3:": 3][revision] {
            guard !hasReplacements(repo) else { return nil }
            var index: OpaquePointer?
            guard git_repository_index(&index, repo) == 0, let index else { return nil }
            defer { git_index_free(index) }
            guard let entry = git_index_get_bypath(index, path, stage),
                  String(cString: entry.pointee.path).utf8.elementsEqual(path.utf8) else { return nil }
            return entry.pointee.id
        }
        return withCommit(repo, revision) { commit in
            var tree: OpaquePointer?
            guard git_commit_tree(&tree, commit) == 0, let tree else { return nil }
            defer { git_tree_free(tree) }
            var entry: OpaquePointer?
            guard git_tree_entry_bypath(&entry, tree, path) == 0, let entry else { return nil }
            defer { git_tree_entry_free(entry) }
            guard git_tree_entry_type(entry) == GIT_OBJECT_BLOB else { return nil }
            return git_tree_entry_id(entry).pointee
        }
    }

    enum Blob: Equatable, Sendable {
        case bytes(Data)
        case tooLarge(Int64)
    }

    func blob(path: String, revision: String, maxBytes: Int64) -> Blob? {
        read { repo in
            guard !path.utf8.contains(0), var id = blobID(repo, path: path, revision: revision) else { return nil }
            var odb: OpaquePointer?
            guard git_repository_odb(&odb, repo) == 0, let odb else { return nil }
            defer { git_odb_free(odb) }
            // Check the header before asking libgit2 to decompress the blob.
            var size = 0
            var type = GIT_OBJECT_INVALID
            guard git_odb_read_header(&size, &type, odb, &id) == 0, type == GIT_OBJECT_BLOB, size >= 0 else { return nil }
            guard size <= maxBytes else {
                return .tooLarge(Int64(size))
            }
            var object: OpaquePointer?
            guard git_odb_read(&object, odb, &id) == 0, let object else { return nil }
            defer { git_odb_object_free(object) }
            guard git_odb_object_size(object) == size, let bytes = git_odb_object_data(object) else { return nil }
            return .bytes(Data(bytes: bytes, count: size))
        }
    }
}
