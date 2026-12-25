import Foundation

extension GitRepository {
    /// Merge strategy passed to `git submodule update`.
    enum SubmoduleUpdateStrategy: String, CaseIterable, Identifiable, Sendable {
        case checkout, rebase, merge
        var id: String { rawValue }

        var flag: String? {
            switch self {
            case .checkout: nil
            case .rebase: "--rebase"
            case .merge: "--merge"
            }
        }
    }

    /// Raw entry parsed from `git config --file .gitmodules --null --list`.
    struct SubmoduleConfigEntry: Equatable, Sendable {
        let name: String
        var path: String = ""
        var url: String = ""
        var branch: String? = nil
    }

    /// Raw entry parsed from `git submodule status [--recursive]`.
    struct SubmoduleStatusEntry: Equatable, Sendable {
        let state: SubmoduleState
        let sha: String
        let path: String
        let describe: String?
    }

    // MARK: - Discovery & Parsing

    /// Lists configured submodules (direct and, optionally, nested).
    /// Fast-paths to `[]` with zero subprocesses when the repository has no `.gitmodules` file.
    func submodules(recursive: Bool = true) async throws -> [GitSubmodule] {
        let rootGitmodules = url.appendingPathComponent(".gitmodules")
        guard FileManager.default.fileExists(atPath: rootGitmodules.path) else {
            return []
        }

        async let statusOut = raw(recursive ? ["submodule", "status", "--recursive"] : ["submodule", "status"],
                                  allowedExitCodes: [0, 1])
        async let configOut = raw(["config", "--file", ".gitmodules", "--null", "--list"],
                                  allowedExitCodes: [0, 1])

        let (rawStatus, rawConfig) = try await (statusOut, configOut)
        var configByPath: [String: SubmoduleConfigEntry] = [:]
        let rootConfigs = Self.parseGitmodulesConfig(rawConfig)
        for entry in rootConfigs where !entry.path.isEmpty {
            configByPath[entry.path] = entry
        }

        let statusEntries = Self.parseSubmoduleStatus(rawStatus, knownPaths: Set(configByPath.keys))

        // Enrich nested submodules by reading `.gitmodules` inside initialized parent submodules.
        if recursive {
            var inspectedParents: Set<String> = []
            for entry in statusEntries where entry.state != .uninitialized {
                let subGitmodules = url.appendingPathComponent(entry.path).appendingPathComponent(".gitmodules")
                guard FileManager.default.fileExists(atPath: subGitmodules.path),
                      inspectedParents.insert(entry.path).inserted else { continue }
                if let nestedRaw = try? await raw(["config", "--file", subGitmodules.path, "--null", "--list"],
                                                  allowedExitCodes: [0, 1]) {
                    for nested in Self.parseGitmodulesConfig(nestedRaw) where !nested.path.isEmpty {
                        let fullPath = entry.path + "/" + nested.path
                        configByPath[fullPath] = SubmoduleConfigEntry(
                            name: nested.name,
                            path: fullPath,
                            url: nested.url,
                            branch: nested.branch
                        )
                    }
                }
            }
        }

        // Build hierarchy (parentPath + depth) from the set of all submodule paths.
        let allPaths = Set(statusEntries.map(\.path))
        var result: [GitSubmodule] = []
        var seenPaths: Set<String> = []

        for entry in statusEntries {
            seenPaths.insert(entry.path)
            let config = configByPath[entry.path]
            let (parent, depth) = Self.hierarchy(for: entry.path, allPaths: allPaths)
            let absPath = Self.canonicalPath(url.appendingPathComponent(entry.path).path)
            result.append(GitSubmodule(
                name: config?.name ?? entry.path,
                path: entry.path,
                absolutePath: absPath,
                url: config?.url ?? "",
                branch: config?.branch,
                headSHA: entry.sha,
                describe: entry.describe,
                state: entry.state,
                isDirty: false,
                depth: depth,
                parentPath: parent
            ))
        }

        // Include entries present in `.gitmodules` that haven't appeared in `submodule status` yet
        // (e.g., manually edited `.gitmodules` before staging/init).
        for config in rootConfigs where !config.path.isEmpty && !seenPaths.contains(config.path) {
            let absPath = Self.canonicalPath(url.appendingPathComponent(config.path).path)
            result.append(GitSubmodule(
                name: config.name,
                path: config.path,
                absolutePath: absPath,
                url: config.url,
                branch: config.branch,
                headSHA: "",
                describe: nil,
                state: .uninitialized,
                isDirty: false,
                depth: 0,
                parentPath: nil
            ))
        }

        return Self.sortedHierarchically(result)
    }

    /// Parses `git config --file .gitmodules --null --list` output.
    /// Entries are NUL-separated; each entry separates key and value by the first newline.
    static func parseGitmodulesConfig(_ out: String) -> [SubmoduleConfigEntry] {
        var order: [String] = []
        var map: [String: SubmoduleConfigEntry] = [:]

        for record in out.split(separator: "\0", omittingEmptySubsequences: true) {
            let text = String(record)
            let key: String
            let value: String
            if let nl = text.firstIndex(of: "\n") {
                key = String(text[..<nl])
                value = String(text[text.index(after: nl)...])
            } else {
                key = text
                value = ""
            }
            guard key.hasPrefix("submodule.") else { continue }
            let remainder = String(key.dropFirst("submodule.".count))
            guard let lastDot = remainder.lastIndex(of: ".") else { continue }
            let name = String(remainder[..<lastDot])
            let attr = String(remainder[remainder.index(after: lastDot)...]).lowercased()
            guard !name.isEmpty else { continue }

            if map[name] == nil {
                order.append(name)
                map[name] = SubmoduleConfigEntry(name: name)
            }
            switch attr {
            case "path":
                map[name]?.path = value
            case "url":
                map[name]?.url = value
            case "branch":
                map[name]?.branch = value.isEmpty ? nil : value
            default:
                break
            }
        }

        return order.compactMap { map[$0] }
    }

    /// Parses `git submodule status [--recursive]` output.
    /// Each line has format `<prefix><sha> <path>[ (<describe>)]`, where prefix is `' '`, `'-'`, `'+'`, or `'U'`.
    static func parseSubmoduleStatus(_ out: String, knownPaths: Set<String> = []) -> [SubmoduleStatusEntry] {
        var entries: [SubmoduleStatusEntry] = []
        for rawLine in out.split(whereSeparator: \.isNewline) {
            let line = String(rawLine)
            guard line.count > 2 else { continue }
            let prefix = line.first!
            let state: SubmoduleState
            switch prefix {
            case " ": state = .clean
            case "-": state = .uninitialized
            case "+": state = .commitChanged
            case "U": state = .conflicted
            default: continue
            }

            let afterPrefix = line.dropFirst()
            guard let firstSpace = afterPrefix.firstIndex(of: " ") else { continue }
            let sha = String(afterPrefix[..<firstSpace])
            guard sha.count >= 7, sha.allSatisfy(\.isHexDigit) else { continue }

            let rest = String(afterPrefix[afterPrefix.index(after: firstSpace)...])
            guard !rest.isEmpty else { continue }

            let path: String
            let describe: String?

            // Uninitialized submodules never include a `(describe)` suffix, and if the full string is a known path keep it intact.
            if state == .uninitialized || knownPaths.contains(rest) {
                path = rest
                describe = nil
            } else if rest.hasSuffix(")"), let openParen = rest.range(of: " (", options: .backwards) {
                let candidatePath = String(rest[..<openParen.lowerBound])
                let descStart = openParen.upperBound
                let descEnd = rest.index(before: rest.endIndex)
                if !candidatePath.isEmpty && descStart <= descEnd {
                    path = candidatePath
                    let desc = String(rest[descStart..<descEnd])
                    describe = desc.isEmpty ? nil : desc
                } else {
                    path = rest
                    describe = nil
                }
            } else {
                path = rest
                describe = nil
            }

            entries.append(SubmoduleStatusEntry(state: state, sha: sha, path: path, describe: describe))
        }
        return entries
    }

    private static func hierarchy(for path: String, allPaths: Set<String>) -> (parent: String?, depth: Int) {
        var depth = 0
        var immediateParent: String?
        var cursor = path
        while let slash = cursor.lastIndex(of: "/") {
            let prefix = String(cursor[..<slash])
            if allPaths.contains(prefix) {
                if immediateParent == nil { immediateParent = prefix }
                depth += 1
            }
            cursor = prefix
        }
        return (immediateParent, depth)
    }

    private static func sortedHierarchically(_ items: [GitSubmodule]) -> [GitSubmodule] {
        var byParent: [String?: [GitSubmodule]] = [:]
        for item in items {
            byParent[item.parentPath, default: []].append(item)
        }
        for key in byParent.keys {
            byParent[key]?.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        }
        var ordered: [GitSubmodule] = []
        ordered.reserveCapacity(items.count)
        func emit(parent: String?) {
            for child in byParent[parent] ?? [] {
                ordered.append(child)
                emit(parent: child.path)
            }
        }
        emit(parent: nil)
        return ordered
    }

    // MARK: - Submodule Operations

    /// Adds a new submodule at `path` (relative to the repository root). Supports cancellation and clone progress.
    func addSubmodule(url remoteURL: String, path: String, branch: String? = nil, name: String? = nil,
                      force: Bool = false, environment: [String: String] = [:],
                      progress: (@Sendable (CloneProgress) -> Void)? = nil) async throws {
        let trimmedURL = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedPath = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else {
            throw GitError(command: "submodule add", status: 1, stderr: "Submodule URL cannot be empty.")
        }
        guard !trimmedPath.isEmpty else {
            throw GitError(command: "submodule add", status: 1, stderr: "Submodule path cannot be empty.")
        }
        var args = ["submodule", "add", "--progress"]
        if let branch = branch?.trimmingCharacters(in: .whitespacesAndNewlines), !branch.isEmpty {
            args += ["-b", branch]
        }
        if let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            args += ["--name", name]
        }
        if force { args.append("--force") }
        args += ["--", trimmedURL, trimmedPath]
        do {
            _ = try await rawCancellable(args, environment: environment, onErrorOutput: { chunk in
                if let update = CloneProgress.latest(in: chunk) { progress?(update) }
            })
        } catch let error as GitError {
            throw GitError(command: error.command, status: error.status, stderr: CloneProgress.removing(from: error.stderr))
        }
    }

    /// Initializes and/or updates one or more submodules (pass empty `paths` for all submodules).
    func updateSubmodules(paths: [String] = [], initSubmodules: Bool = true, recursive: Bool = true,
                          remote: Bool = false, strategy: SubmoduleUpdateStrategy = .checkout) async throws {
        var args = ["submodule", "update"]
        if initSubmodules { args.append("--init") }
        if recursive { args.append("--recursive") }
        if remote { args.append("--remote") }
        if let flag = strategy.flag { args.append(flag) }
        if !paths.isEmpty { args += ["--"] + paths }
        _ = try await rawCancellable(args)
    }

    /// Synchronizes submodule remote URL configuration from `.gitmodules` into `.git/config`.
    func syncSubmodules(paths: [String] = [], recursive: Bool = true) async throws {
        var args = ["submodule", "sync"]
        if recursive { args.append("--recursive") }
        if !paths.isEmpty { args += ["--"] + paths }
        _ = try await raw(args)
    }

    /// Updates a submodule's URL in `.gitmodules` and optionally syncs it into `.git/config`.
    func setSubmoduleURL(path: String, url remoteURL: String, sync: Bool = true) async throws {
        let trimmedURL = remoteURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else {
            throw GitError(command: "submodule set-url", status: 1, stderr: "Submodule URL cannot be empty.")
        }
        _ = try await raw(["submodule", "set-url", "--", path, trimmedURL])
        if sync {
            try await syncSubmodules(paths: [path], recursive: false)
        }
    }

    /// Sets or clears a submodule's tracking branch in `.gitmodules`.
    func setSubmoduleBranch(path: String, branch: String?) async throws {
        let trimmed = branch?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            _ = try await raw(["submodule", "set-branch", "--default", "--", path])
        } else {
            _ = try await raw(["submodule", "set-branch", "--branch", trimmed, "--", path])
        }
    }

    /// Unregisters a submodule and clears its working directory while keeping `.gitmodules` and the gitlink.
    func deinitSubmodule(path: String, force: Bool = false) async throws {
        var args = ["submodule", "deinit"]
        if force { args.append("--force") }
        args += ["--", path]
        _ = try await raw(args)
    }

    /// Permanently removes a direct submodule: deinit → `git rm` → delete cached `.git/modules/<name>`.
    func removeSubmodule(_ submodule: GitSubmodule, force: Bool = false) async throws {
        // 1. Deinit (if it was initialized; ignore failure if never registered in `.git/config`).
        if submodule.isInitialized {
            try await deinitSubmodule(path: submodule.path, force: force)
        } else {
            var deinitArgs = ["submodule", "deinit"]
            if force { deinitArgs.append("--force") }
            deinitArgs += ["--", submodule.path]
            _ = try? await raw(deinitArgs)
        }

        // 2. Remove from index, `.gitmodules`, and working tree.
        var rmArgs = ["rm"]
        if force { rmArgs.append("-f") }
        rmArgs += ["--", submodule.path]
        _ = try await raw(rmArgs)

        // 3. Remove cached git metadata under `<gitDir>/modules/<name>`, guarding against path traversal
        // from untrusted `.gitmodules` section names.
        if let dirs = try? await gitDirectories(),
           let moduleGitDir = Self.safeSubmoduleMetadataDirectory(gitDir: dirs.gitDir, submoduleName: submodule.name),
           FileManager.default.fileExists(atPath: moduleGitDir.path) {
            try? FileManager.default.removeItem(at: moduleGitDir)
        }
    }

    /// Resolves `<gitDir>/modules/<submoduleName>` only when `submoduleName` stays strictly inside `<gitDir>/modules`.
    /// Preserves the exact name supplied by Git (including leading/trailing spaces) so distinct submodules such as
    /// `"lib"` and `" lib "` never collide on disk.
    static func safeSubmoduleMetadataDirectory(gitDir: URL, submoduleName: String) -> URL? {
        guard !submoduleName.isEmpty,
              !submoduleName.hasPrefix("/"),
              !submoduleName.contains("\0"),
              !submoduleName.contains("\n"),
              !submoduleName.contains("\r") else { return nil }
        let components = submoduleName.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !components.isEmpty,
              components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else {
            return nil
        }
        let modulesRoot = URL(fileURLWithPath: Self.canonicalPath(gitDir.appendingPathComponent("modules").path), isDirectory: true)
            .standardizedFileURL
        var candidate = modulesRoot
        for part in components {
            candidate.appendPathComponent(part, isDirectory: true)
        }
        let standardized = candidate.standardizedFileURL
        let rootPrefix = modulesRoot.path.hasSuffix("/") ? modulesRoot.path : modulesRoot.path + "/"
        guard standardized.path.hasPrefix(rootPrefix) else { return nil }
        let parentCanonical = Self.canonicalPath(standardized.deletingLastPathComponent().path)
        let normalizedRoot = modulesRoot.path.hasSuffix("/") ? String(modulesRoot.path.dropLast()) : modulesRoot.path
        guard parentCanonical == normalizedRoot || parentCanonical.hasPrefix(rootPrefix) else { return nil }
        return standardized
    }

    // MARK: - Gitlink Inspection (for DiffLoader)

    /// Returns the gitlink commit SHA for `path` at `revision` if `path` is a submodule (mode `160000`),
    /// or `nil` if `path` is not a gitlink at that revision.
    /// `revision`: `nil` = working tree, `":"` = index, `<sha>` = commit.
    func gitlinkSHA(path: String, revision: String?) async throws -> String? {
        guard let revision else {
            // Working tree: check whether `path` is a gitlink in index (or configured in `.gitmodules`),
            // then read the checked-out HEAD of the submodule folder.
            let subURL = url.appendingPathComponent(path)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: subURL.path, isDirectory: &isDir), isDir.boolValue else {
                return nil
            }
            let dotGit = subURL.appendingPathComponent(".git")
            guard FileManager.default.fileExists(atPath: dotGit.path) else {
                // Uninitialized submodule directory exists (empty), no checked-out HEAD yet.
                return nil
            }
            let sha = try await GitRepository(url: subURL).raw(["rev-parse", "HEAD"], allowedExitCodes: [0, 128])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return sha.count >= 7 && sha.allSatisfy(\.isHexDigit) ? sha : nil
        }

        if revision == ":" {
            let out = try await raw(["ls-files", "--stage", "--", path], allowedExitCodes: [0, 1])
            for line in out.split(whereSeparator: \.isNewline) {
                // Format: `160000 <sha> <stage>\t<path>`
                guard let tab = line.firstIndex(of: "\t") else { continue }
                let meta = line[..<tab].split(separator: " ")
                let entryPath = String(line[line.index(after: tab)...])
                if entryPath == path, meta.count >= 2, meta[0] == "160000" {
                    return String(meta[1])
                }
            }
            return nil
        }

        // Commit tree lookup: `160000 commit <sha>\t<path>`
        let out = try await raw(["ls-tree", revision, "--", path], allowedExitCodes: [0, 128])
        for line in out.split(whereSeparator: \.isNewline) {
            guard let tab = line.firstIndex(of: "\t") else { continue }
            let meta = line[..<tab].split(separator: " ")
            let entryPath = String(line[line.index(after: tab)...])
            if entryPath == path, meta.count >= 3, meta[0] == "160000", meta[1] == "commit" {
                return String(meta[2])
            }
        }
        return nil
    }
}
