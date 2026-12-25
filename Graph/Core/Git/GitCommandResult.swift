import Foundation

/// Raw process output. Expected Git outcomes such as a conflicted merge retain their exit status.
struct GitCommandResult: Sendable {
    let status: Int32
    let stdout: Data
    let stderr: Data

    var text: String { String(decoding: stdout, as: UTF8.self) }

    func requireSuccess(command: [String], allowed: Set<Int32> = [0]) throws {
        guard !allowed.contains(status) else { return }
        throw GitError(command: command.joined(separator: " "), status: status,
                       stderr: String(decoding: stderr.isEmpty ? stdout : stderr, as: UTF8.self))
    }
}

enum GitInspectionError: LocalizedError {
    case outputTooLarge(Int)
    case invalidOutput(String)
    case unsupported(String)
    case stalePreview

    var errorDescription: String? {
        switch self {
        case .outputTooLarge(let limit):
            let size = ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .file)
            return "Git returned more than \(size). Narrow the selection and try again."
        case .invalidOutput(let context):
            return "Git returned an unsupported or incomplete \(context)."
        case .unsupported(let reason): return reason
        case .stalePreview: return "The repository changed. Refresh the preview before merging."
        }
    }
}

/// Keeps inspection output bounded without changing the byte-preserving legacy execution contract.
final class GitOutputBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = Data()
    private var overflow = false
    private let limit: Int?

    init(limit: Int?) { self.limit = limit }
    var data: Data { lock.lock(); defer { lock.unlock() }; return storage }
    var exceededLimit: Bool { lock.lock(); defer { lock.unlock() }; return overflow }

    /// False once the limit has been exceeded; callers stop the owned child process.
    func append(_ data: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !overflow else { return false }
        if let limit, data.count > max(0, limit - storage.count) {
            overflow = true
            return false
        }
        storage.append(data)
        return true
    }
}
