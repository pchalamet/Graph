import XCTest
@testable import Graph

final class HistorySearchTests: XCTestCase {
    private func temporaryRepo() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("history-search-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func git(
        _ args: [String],
        in dir: URL,
        authorName: String = "Alice",
        authorEmail: String = "alice@example.com",
        date: String? = nil
    ) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-c", "user.name=\(authorName)", "-c", "user.email=\(authorEmail)", "-c", "commit.gpgsign=false"] + args
        p.currentDirectoryURL = dir
        var env = ProcessInfo.processInfo.environment
        if let date {
            env["GIT_AUTHOR_DATE"] = date
            env["GIT_COMMITTER_DATE"] = date
        }
        p.environment = env
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        XCTAssertEqual(p.terminationStatus, 0, "git \(args.joined(separator: " ")) failed")
    }

    func testQueryArgumentBuilderCoversAllModesAndFilters() {
        var msg = HistorySearchQuery(text: "fix [crash]", mode: .message)
        let msgArgs = msg.gitLogArguments(ref: nil, includeRemotes: true)
        XCTAssertTrue(msgArgs.contains("--regexp-ignore-case"))
        XCTAssertTrue(msgArgs.contains("--fixed-strings"))
        XCTAssertTrue(msgArgs.contains("--grep=fix [crash]"))
        XCTAssertTrue(msgArgs.contains("--remotes"))

        msg.caseSensitive = true
        let csArgs = msg.gitLogArguments(ref: "main", includeRemotes: false)
        XCTAssertFalse(csArgs.contains("--regexp-ignore-case"))
        XCTAssertTrue(csArgs.contains("main"))
        XCTAssertFalse(csArgs.contains("--remotes"))

        let pickaxe = HistorySearchQuery(text: "retryCount", mode: .content, authorFilter: "Bob", pathFilter: "Sources/Net.swift")
        let sArgs = pickaxe.gitLogArguments(ref: nil, includeRemotes: false)
        XCTAssertTrue(sArgs.contains("-S"))
        XCTAssertTrue(sArgs.contains("retryCount"))
        XCTAssertTrue(sArgs.contains("--author=Bob"))
        XCTAssertEqual(Array(sArgs.suffix(2)), ["--", "Sources/Net.swift"])
        XCTAssertFalse(sArgs.contains("--follow"))

        let regex = HistorySearchQuery(text: "func\\s+parse", mode: .regex)
        let gArgs = regex.gitLogArguments(ref: nil, includeRemotes: true)
        XCTAssertTrue(gArgs.contains("-G"))
        XCTAssertTrue(gArgs.contains("func\\s+parse"))
        XCTAssertFalse(gArgs.contains("--fixed-strings"))

        let singlePath = HistorySearchQuery(text: "README.md", mode: .path)
        let pArgs = singlePath.gitLogArguments(ref: nil, includeRemotes: true)
        XCTAssertTrue(pArgs.contains("--follow"))
        XCTAssertEqual(Array(pArgs.suffix(2)), ["--", "README.md"])

        let folderPath = HistorySearchQuery(text: "Graph/Core/", mode: .path)
        let fArgs = folderPath.gitLogArguments(ref: nil, includeRemotes: true)
        XCTAssertFalse(fArgs.contains("--follow"))
        XCTAssertEqual(Array(fArgs.suffix(2)), ["--", "Graph/Core/"])

        let dated = HistorySearchQuery(
            text: "",
            mode: .quick,
            sinceDate: Date(timeIntervalSince1970: 1_700_000_000),
            untilDate: Date(timeIntervalSince1970: 1_700_086_400)
        )
        XCTAssertTrue(dated.requiresServerSearch)
        let dArgs = dated.gitLogArguments(ref: "main", includeRemotes: false)
        XCTAssertTrue(dArgs.contains { $0.hasPrefix("--since=2023-11-14T") })
        XCTAssertTrue(dArgs.contains { $0.hasPrefix("--until=2023-11-15T") })
    }

    func testServerSearchModesEndToEnd() async throws {
        let dir = try temporaryRepo()
        try git(["init", "-q", "-b", "main"], in: dir)

        let coreDir = dir.appendingPathComponent("Core")
        let uiDir = dir.appendingPathComponent("UI")
        try FileManager.default.createDirectory(at: coreDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: uiDir, withIntermediateDirectories: true)

        // Commit 1 (Alice, Jan 2025): adds secretToken in Core/Auth.swift
        try "let secretToken = \"abc\"\n".write(to: coreDir.appendingPathComponent("Auth.swift"), atomically: true, encoding: .utf8)
        try git(["add", "."], in: dir)
        try git(["commit", "-q", "-m", "feat: bootstrap authentication"], in: dir,
                authorName: "Alice", authorEmail: "alice@example.com", date: "2025-01-10T10:00:00Z")

        // Commit 2 (Bob, Feb 2025): adds regex-matchable retry_42 in UI/Screen.swift
        try "func render() { let retry_42 = 42 }\n".write(to: uiDir.appendingPathComponent("Screen.swift"), atomically: true, encoding: .utf8)
        try git(["add", "."], in: dir)
        try git(["commit", "-q", "-m", "ui: add dashboard screen"], in: dir,
                authorName: "Bob", authorEmail: "bob@example.com", date: "2025-02-15T12:00:00Z")

        // Commit 3 (Alice, Mar 2025): removes secretToken and updates Auth.swift
        try "let refreshedToken = \"xyz\"\n".write(to: coreDir.appendingPathComponent("Auth.swift"), atomically: true, encoding: .utf8)
        try git(["add", "."], in: dir)
        try git(["commit", "-q", "-m", "fix: rotate auth token"], in: dir,
                authorName: "Alice", authorEmail: "alice@example.com", date: "2025-03-20T15:00:00Z")

        let repo = GitRepository(url: dir)

        // 1. --grep (message)
        let grepResults = try await repo.searchLog(HistorySearchQuery(text: "dashboard", mode: .message))
        XCTAssertEqual(grepResults.map(\.subject), ["ui: add dashboard screen"])

        // 2. -S (pickaxe content: added in commit 1, removed in commit 3)
        let pickaxeResults = try await repo.searchLog(HistorySearchQuery(text: "secretToken", mode: .content))
        XCTAssertEqual(pickaxeResults.map(\.subject), ["fix: rotate auth token", "feat: bootstrap authentication"])

        // 3. -G (regex diff search)
        let regexResults = try await repo.searchLog(HistorySearchQuery(text: "retry_[0-9]+", mode: .regex))
        XCTAssertEqual(regexResults.map(\.subject), ["ui: add dashboard screen"])

        // 4. --author
        let authorResults = try await repo.searchLog(HistorySearchQuery(text: "bob", mode: .author))
        XCTAssertEqual(authorResults.map(\.subject), ["ui: add dashboard screen"])

        // 5. -- <path>
        let pathResults = try await repo.searchLog(HistorySearchQuery(text: "Core/Auth.swift", mode: .path))
        XCTAssertEqual(pathResults.map(\.subject), ["fix: rotate auth token", "feat: bootstrap authentication"])

        // 6. Date range (--since / --until)
        let iso = ISO8601DateFormatter()
        let dateQuery = HistorySearchQuery(
            text: "",
            mode: .quick,
            sinceDate: iso.date(from: "2025-02-01T00:00:00Z"),
            untilDate: iso.date(from: "2025-02-28T23:59:59Z")
        )
        let dateResults = try await repo.searchLog(dateQuery)
        XCTAssertEqual(dateResults.map(\.subject), ["ui: add dashboard screen"])

        // 7. Quick full-history mode finds by SHA prefix
        let head = try await repo.headSHA()!
        let shaPrefix = String(head.prefix(7))
        let quickSHAResults = try await repo.searchLog(HistorySearchQuery(text: shaPrefix, mode: .quick, fullHistoryInQuickMode: true))
        XCTAssertEqual(quickSHAResults.first?.id, head)

        // 8. Regex mode with literal metacharacters in authorFilter & 64-char SHA-256 detection
        try "func render() { let retry_99 = 99 }\n".write(to: uiDir.appendingPathComponent("Screen.swift"), atomically: true, encoding: .utf8)
        try git(["add", "."], in: dir)
        try git(["commit", "-q", "-m", "ui: update retry"], in: dir,
                authorName: "Bob (Frontend)", authorEmail: "bob@example.com")
        let regexAuthor = try await repo.searchLog(HistorySearchQuery(text: "retry_[0-9]+", mode: .regex, authorFilter: "Bob (Frontend)"))
        XCTAssertEqual(regexAuthor.map(\.subject), ["ui: update retry"])
        XCTAssertTrue(HistorySearchQuery(text: String(repeating: "a", count: 64)).looksLikeCommitSHA)

        // 9. Orphan (unborn HEAD) branch still searches existing branches without failing
        try git(["checkout", "--orphan", "unborn-branch"], in: dir)
        let orphanSearch = try await repo.searchLog(HistorySearchQuery(text: "dashboard", mode: .message))
        XCTAssertEqual(orphanSearch.map(\.subject), ["ui: add dashboard screen"])
    }
}
