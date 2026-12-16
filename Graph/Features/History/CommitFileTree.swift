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

    static var current: CommitInspectorStyle {
        guard let raw = UserDefaults.standard.string(forKey: storageKey),
              let style = CommitInspectorStyle(rawValue: raw) else {
            return .rightPanel
        }
        return style
    }
}

/// How changed files are displayed in the bottom panel.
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

    var symbol: String {
        switch self {
        case .tree: "list.bullet.indent"
        case .list: "list.bullet"
        }
    }

    var toggled: CommitFilesViewMode {
        self == .tree ? .list : .tree
    }

    static var current: CommitFilesViewMode {
        guard let raw = UserDefaults.standard.string(forKey: storageKey),
              let mode = CommitFilesViewMode(rawValue: raw) else {
            return .tree
        }
        return mode
    }
}

/// Flattened display rows for a commit's changed files, supporting both compressed folder trees and flat lists.
enum CommitFileDisplayRow: Equatable, Sendable {
    case folder(name: String, fullPath: String, depth: Int)
    case file(CommitFile, name: String, directory: String, depth: Int)

    /// Builds a deterministic, sorted display list for `files` in either `.tree` or `.list` mode.
    /// In `.tree` mode, chains of single-child folders are compressed (e.g. `Graph / Features / History`).
    static func build(from files: [CommitFile], mode: CommitFilesViewMode) -> [CommitFileDisplayRow] {
        guard !files.isEmpty else { return [] }
        switch mode {
        case .list:
            return files
                .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
                .map { file in
                    let ns = file.path as NSString
                    return .file(file, name: ns.lastPathComponent, directory: ns.deletingLastPathComponent, depth: 0)
                }
        case .tree:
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
    // Large repositories can have tens of thousands of paths. Sort and compress off the UI thread.
    @concurrent static func snapshotRows(for snapshot: CommitSnapshot) async -> [Self] {
        guard !Task.isCancelled else { return [] }
        return build(from: snapshot.files, mode: .tree)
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
