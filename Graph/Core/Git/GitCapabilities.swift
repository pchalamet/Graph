import Foundation

struct GitVersion: Comparable, Sendable, Equatable {
    let major: Int
    let minor: Int
    let patch: Int

    init(_ major: Int, _ minor: Int, _ patch: Int = 0) {
        self.major = major; self.minor = minor; self.patch = patch
    }

    init?(_ output: String) {
        guard let regex = try? NSRegularExpression(pattern: #"\b(\d+)\.(\d+)(?:\.(\d+))?"#),
              let match = regex.firstMatch(in: output, range: NSRange(output.startIndex..., in: output)) else { return nil }
        func number(_ group: Int) -> Int {
            guard let range = Range(match.range(at: group), in: output) else { return 0 }
            return Int(output[range]) ?? 0
        }
        self.init(number(1), number(2), number(3))
    }

    static func < (a: Self, b: Self) -> Bool {
        [a.major, a.minor, a.patch].lexicographicallyPrecedes([b.major, b.minor, b.patch])
    }
}

struct GitCapabilities: Sendable {
    let versionDescription: String
    let version: GitVersion?
    let supportsMergePreview: Bool
    let supportsRemergeDiff: Bool
    let supportsRangeDiff: Bool
}

actor GitCapabilitiesCache {
    static let shared = GitCapabilitiesCache()

    private struct Key: Hashable {
        let path: String
        let modified: Date?
        let size: UInt64
    }

    private var values: [Key: GitCapabilities] = [:]
    private var pending: [Key: Task<GitCapabilities, Error>] = [:]

    func read(executable: String, directory: URL) async throws -> GitCapabilities {
        let path = URL(fileURLWithPath: executable).resolvingSymlinksInPath().path
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        let key = Key(path: path, modified: attributes[.modificationDate] as? Date,
                      size: (attributes[.size] as? NSNumber)?.uint64Value ?? 0)
        if let value = values[key] { return value }
        if let task = pending[key] { return try await task.value }
        let task = Task<GitCapabilities, Error> {
            let git = GitRunner(workingDirectory: directory, executable: path)
            let output = try await git.runResult(["--version"], timeout: 5, maxOutputBytes: 65_536)
            try output.requireSuccess(command: ["--version"])
            let label = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let version = GitVersion(label)
            async let merge = git.runResult(["merge-tree", "-h"], timeout: 5, maxOutputBytes: 65_536)
            async let range = git.runResult(["range-diff", "-h"], timeout: 5, maxOutputBytes: 65_536)
            let (mergeHelp, rangeHelp) = try await (merge, range)
            let help = mergeHelp.text + String(decoding: mergeHelp.stderr, as: UTF8.self)
            let rangeText = rangeHelp.text + String(decoding: rangeHelp.stderr, as: UTF8.self)
            return GitCapabilities(versionDescription: label, version: version,
                                   supportsMergePreview: version.map { $0 >= GitVersion(2, 39) } == true
                                       && help.contains("--write-tree") && help.contains("messages"),
                                   supportsRemergeDiff: version.map { $0 >= GitVersion(2, 35) } == true,
                                   supportsRangeDiff: rangeText.contains("range-diff")
                                       && version.map { $0 >= GitVersion(2, 19) } == true)
        }
        pending[key] = task
        do {
            let value = try await task.value
            values = values.filter { $0.key.path != path }
            values[key] = value
            pending[key] = nil
            try Task.checkCancellation()
            return value
        } catch {
            pending[key] = nil
            throw error
        }
    }
}

extension GitRepository {
    func capabilities() async throws -> GitCapabilities {
        try await GitCapabilitiesCache.shared.read(executable: gitExecutable, directory: url)
    }

    /// Earlier Git releases may ignore the no-lazy-fetch environment variable.
    func requireLocalInspection() async throws {
        if try await capabilities().version.map({ $0 >= GitVersion(2, 46) }) == true { return }
        let args = ["config", "--get-regexp", #"^(extensions\.partialclone|remote\..*\.promisor)$"#]
        let config = try await rawResult(args, maxOutputBytes: 65_536)
        try config.requireSuccess(command: args, allowed: [0, 1])
        guard config.stdout.isEmpty else {
            throw GitInspectionError.unsupported("Local inspection of a partial clone requires Git 2.46 or later. Fetch the required objects explicitly or upgrade Git.")
        }
    }
}
