import Foundation

struct GitObjectID: Hashable, Sendable, Codable, CustomStringConvertible {
    let value: String

    init?(_ value: String) {
        let bytes = Array(value.utf8)
        guard bytes.count == 40 || bytes.count == 64,
              bytes.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        self.value = value
    }

    var description: String { value }
    var short: String { String(value.prefix(8)) }
}

/// Raw Git paths remain distinct even when their display strings contain replacement characters.
struct GitPath: Hashable, Sendable, Codable {
    let bytes: Data
    init(bytes: Data) { self.bytes = bytes }
    init(_ string: String) { bytes = Data(string.utf8) }
    var string: String? { String(data: bytes, encoding: .utf8) }
    var display: String {
        String(decoding: bytes, as: UTF8.self)
            .replacingOccurrences(of: "\n", with: "↵")
            .replacingOccurrences(of: "\r", with: "␍")
            .replacingOccurrences(of: "\t", with: "⇥")
    }
}
