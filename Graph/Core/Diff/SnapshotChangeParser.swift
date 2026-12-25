import Foundation

enum SnapshotChangeParser {
    static func parse(_ data: Data) throws -> [SnapshotChange] {
        var records = try GitByteRecords(data, context: "snapshot changes")
        var result: [SnapshotChange] = []
        while !records.isAtEnd {
            let header = try records.text("snapshot change")
            let fields = header.split(separator: " ")
            guard fields.count == 5, fields[0].first == ":",
                  MergeTreeParser.validMode(String(fields[0].dropFirst())),
                  MergeTreeParser.validMode(String(fields[1])),
                  GitObjectID(String(fields[2])) != nil, GitObjectID(String(fields[3])) != nil,
                  let code = fields[4].first, let status = FileStatusCode(rawValue: code) else {
                throw GitInspectionError.invalidOutput("snapshot change")
            }
            let firstPath = GitPath(bytes: try records.next("snapshot path"))
            let renamed = code == "R" || code == "C"
            let path = renamed ? GitPath(bytes: try records.next("rename destination")) : firstPath
            guard !firstPath.bytes.isEmpty, !path.bytes.isEmpty else {
                throw GitInspectionError.invalidOutput("snapshot path")
            }
            func object(_ field: Substring) -> GitObjectID? {
                field.allSatisfy { $0 == "0" } ? nil : GitObjectID(String(field))
            }
            result.append(SnapshotChange(path: path, oldPath: renamed ? firstPath : nil, status: status,
                                         oldObject: object(fields[2]), newObject: object(fields[3]),
                                         oldMode: String(fields[0].dropFirst()), newMode: String(fields[1])))
        }
        return result
    }

    static func treeEntries(_ data: Data) throws -> [SnapshotTreeEntry] {
        var records = try GitByteRecords(data, context: "tree entries")
        var result: [SnapshotTreeEntry] = []
        while !records.isAtEnd {
            let record = try records.next("tree entry")
            guard let tab = record.firstIndex(of: 9) else { throw GitInspectionError.invalidOutput("tree entry") }
            let fields = String(decoding: record[..<tab], as: UTF8.self).split(separator: " ")
            guard fields.count == 3, MergeTreeParser.validMode(String(fields[0])),
                  ["blob", "tree", "commit"].contains(String(fields[1])),
                  let oid = GitObjectID(String(fields[2])) else { throw GitInspectionError.invalidOutput("tree entry") }
            result.append(SnapshotTreeEntry(mode: String(fields[0]), kind: String(fields[1]), object: oid,
                                            path: GitPath(bytes: Data(record[record.index(after: tab)...]))))
        }
        return result
    }
}
