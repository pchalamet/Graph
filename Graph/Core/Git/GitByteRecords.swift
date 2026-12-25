import Foundation

/// NUL-delimited Git records. Splitting happens before any lossy text decoding.
struct GitByteRecords {
    private let values: [Data]
    private(set) var index = 0
    var isAtEnd: Bool { index >= values.count }
    var peek: Data? { isAtEnd ? nil : values[index] }
    var remaining: Int { values.count - index }

    init(_ data: Data, context: String) throws {
        guard data.isEmpty || data.last == 0 else { throw GitInspectionError.invalidOutput(context) }
        // Split the bytes as an Array: `Data.split` is ambiguous between Sequence and Collection on Xcode 26.4.
        values = data.isEmpty ? [] : [UInt8](data).split(separator: 0, omittingEmptySubsequences: false).dropLast().map { Data($0) }
    }

    mutating func next(_ context: String) throws -> Data {
        guard !isAtEnd else { throw GitInspectionError.invalidOutput(context) }
        defer { index += 1 }
        return values[index]
    }

    mutating func text(_ context: String) throws -> String {
        let data = try next(context)
        guard let text = String(data: data, encoding: .utf8) else {
            throw GitInspectionError.invalidOutput(context)
        }
        return text
    }
}
