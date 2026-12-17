import Foundation

/// How commit details are displayed in the commit graph.
enum CommitInspectorStyle: String, CaseIterable, Identifiable, Sendable {
    case rightPanel
    // Preserve the saved choice from the former inline layout.
    case bottomPanel = "inline"

    static let storageKey = "graph.commitInspectorStyle"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .rightPanel: "Right Panel"
        case .bottomPanel: "Bottom Panel"
        }
    }

    var symbol: String {
        switch self {
        case .rightPanel: "sidebar.right"
        case .bottomPanel: "rectangle.bottomthird.inset.filled"
        }
    }
}

/// Changed files share the same presentation in both placements.
enum CommitFilesViewMode: String, CaseIterable, Identifiable, Sendable {
    case tree
    case list

    static let storageKey = "graph.commitFilesViewMode"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tree: "Tree View"
        case .list: "List View"
        }
    }

    var symbol: String { self == .tree ? "list.bullet.indent" : "list.bullet" }
    var toggleTitle: String { self == .tree ? "List Changed Files" : "Group Changed Files by Folder" }
}

/// Flattened display rows for a commit's file tree with single-child folders compressed.
enum CommitFileDisplayRow: Equatable, Sendable {
    case folder(name: String, fullPath: String, depth: Int)
    case file(CommitFile, name: String, directory: String, depth: Int)

    static func build(from files: [CommitFile]) -> [CommitFileDisplayRow] {
        guard !files.isEmpty else { return [] }
        let root = FolderNode(name: "", fullPath: "")
        for file in files {
            let parts = file.path.split(separator: "/").map(String.init)
            guard let fileName = parts.last else { continue }
            var node = root
            var prefix = ""
            for dir in parts.dropLast() {
                prefix = prefix.isEmpty ? dir : "\(prefix)/\(dir)"
                if let existing = node.folders[dir] {
                    node = existing
                } else {
                    let created = FolderNode(name: dir, fullPath: prefix)
                    node.folders[dir] = created
                    node = created
                }
            }
            node.files.append((name: fileName, file: file))
        }
        var result: [CommitFileDisplayRow] = []
        result.reserveCapacity(files.count * 2)
        flatten(root, depth: 0, into: &result)
        return result
    }

    private final class FolderNode {
        let name: String
        let fullPath: String
        var folders: [String: FolderNode] = [:]
        var files: [(name: String, file: CommitFile)] = []

        init(name: String, fullPath: String) {
            self.name = name
            self.fullPath = fullPath
        }
    }

    private static func flatten(_ node: FolderNode, depth: Int, into result: inout [CommitFileDisplayRow]) {
        let sortedFolders = node.folders.values.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        for folder in sortedFolders {
            var current = folder
            var displayName = folder.name
            while current.files.isEmpty && current.folders.count == 1,
                  let onlyChild = current.folders.values.first {
                displayName += " / \(onlyChild.name)"
                current = onlyChild
            }
            result.append(.folder(name: displayName, fullPath: current.fullPath, depth: depth))
            flatten(current, depth: depth + 1, into: &result)
        }

        let sortedFiles = node.files.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        for entry in sortedFiles {
            let dir = (entry.file.path as NSString).deletingLastPathComponent
            result.append(.file(entry.file, name: entry.name, directory: dir, depth: depth))
        }
    }
}

extension CommitFileDisplayRow {
    enum RowID: Hashable {
        case folder(String), file(String)
    }

    // A commit can replace a file with a folder of the same name.
    var rowID: RowID {
        switch self {
        case .folder(_, let path, _): .folder(path)
        case .file(let file, _, _, _): .file(file.path)
        }
    }

    // Sort and compress large file trees off the UI thread.
    @concurrent static func treeRows(for files: [CommitFile]) async -> [Self] {
        guard !Task.isCancelled else { return [] }
        return build(from: files)
    }

    static func visibleRows(_ rows: [Self], collapsing paths: Set<String>) -> [Self] {
        var hiddenBelow: Int?
        return rows.filter { row in
            let depth: Int
            switch row {
            case .folder(_, _, let d), .file(_, _, _, let d): depth = d
            }
            if let hiddenBelow, depth > hiddenBelow { return false }
            hiddenBelow = nil
            if case .folder(_, let path, _) = row, paths.contains(path) { hiddenBelow = depth }
            return true
        }
    }
}
