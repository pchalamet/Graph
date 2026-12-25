import Foundation

extension GitRepository {
    func inspectionConfig(_ key: String) async throws -> String? {
        let args = ["config", "--get", key]
        let output = try await rawResult(args, maxOutputBytes: 1_048_576)
        try output.requireSuccess(command: args, allowed: [0, 1])
        return output.status == 1 ? nil : output.text.trimmingCharacters(in: .newlines)
    }

    /// Digest only; credential-bearing configuration never escapes into presentation or persistence.
    func mergeContextDigest() async throws -> String {
        let args = ["config", "--null", "--list", "--show-origin"]
        let config = try await rawResult(args, maxOutputBytes: 1_048_576)
        try config.requireSuccess(command: args)
        var fingerprint = config.stdout
        let paths = try await rawResult(["ls-files", "-z", "--cached", "--others", "--exclude-standard", "--",
                                         ".gitattributes", ":(glob)**/.gitattributes"], maxOutputBytes: 1_048_576)
        try paths.requireSuccess(command: ["ls-files"])
        let records = paths.stdout.split(separator: 0)
        guard records.count <= 512 else {
            throw GitInspectionError.unsupported("Merge preview currently supports up to 512 attributes files.")
        }
        var urls: Set<URL> = [url.appendingPathComponent(".gitattributes")]
        for record in records {
            guard let path = String(data: Data(record), encoding: .utf8) else {
                throw GitInspectionError.unsupported("An attributes filename cannot be displayed safely.")
            }
            urls.insert(url.appendingPathComponent(path))
        }
        if let info = await gitPath("info/attributes") { urls.insert(info) }
        if let configured = try await inspectionConfig("core.attributesFile"), !configured.isEmpty {
            urls.insert(URL(fileURLWithPath: (configured as NSString).expandingTildeInPath, relativeTo: url).standardizedFileURL)
        } else {
            let env = ProcessInfo.processInfo.environment
            let configRoot = env["XDG_CONFIG_HOME"].map { URL(fileURLWithPath: $0) }
                ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config")
            urls.insert(configRoot.appendingPathComponent("git/attributes"))
        }
        for file in urls.sorted(by: { $0.path < $1.path }) {
            try Task.checkCancellation()
            fingerprint.append(Data(file.path.utf8)); fingerprint.append(0)
            if let attributes = try? FileManager.default.attributesOfItem(atPath: file.path) {
                let size = (attributes[.size] as? NSNumber)?.intValue ?? 0
                guard size <= 1_048_576 else {
                    throw GitInspectionError.unsupported("An attributes file is too large to preview safely.")
                }
                let handle = try FileHandle(forReadingFrom: file)
                defer { try? handle.close() }
                let data = try handle.read(upToCount: 1_048_577) ?? Data()
                guard data.count <= 1_048_576 else {
                    throw GitInspectionError.unsupported("An attributes file is too large to preview safely.")
                }
                fingerprint.append(data)
            }
            fingerprint.append(0)
        }
        return BinarySideData.sha256Hex(of: fingerprint)
    }

    func effectiveMergeIntent(_ intent: MergeIntent, branch: String?) async throws -> MergeIntent {
        if let strategy = try await inspectionConfig("pull.twohead"), strategy != "ort" {
            throw GitInspectionError.unsupported("This repository configures a custom merge strategy. Use the existing Merge action for this configuration.")
        }
        var effective: MergeIntent = .repositoryDefault
        if let setting = try await inspectionConfig("merge.ff")?.lowercased() {
            switch setting {
            case "only": effective = .fastForwardOnly
            case "false", "no", "off", "0": effective = .noFastForward
            case "true", "yes", "on", "1", "": break
            default: throw GitInspectionError.unsupported("The repository has an unsupported merge.ff setting.")
            }
        }
        if let branch, let options = try await inspectionConfig("branch.\(branch).mergeOptions") {
            for option in options.split(whereSeparator: \.isWhitespace) {
                switch option {
                case "--ff": effective = .repositoryDefault
                case "--no-ff": effective = .noFastForward
                case "--ff-only": effective = .fastForwardOnly
                default:
                    throw GitInspectionError.unsupported("This branch uses custom merge options. Use the existing Merge action for this configuration.")
                }
            }
        }
        return intent == .repositoryDefault ? effective : intent
    }
}
