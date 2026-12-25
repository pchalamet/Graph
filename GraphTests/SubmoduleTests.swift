import XCTest
@testable import Graph

@MainActor
final class SubmoduleTests: XCTestCase {
    private let allowFileProtocolEnv = [
        "GIT_CONFIG_COUNT": "1",
        "GIT_CONFIG_KEY_0": "protocol.file.allow",
        "GIT_CONFIG_VALUE_0": "always",
    ]

    // MARK: - Pure Parser Unit Tests

    func testParsesGitmodulesConfigWithCustomNamesAndDots() {
        let records = [
            "submodule.vendor/lib.v2.path\nvendor/lib v2",
            "submodule.vendor/lib.v2.url\nhttps://github.com/org/lib-v2.git",
            "submodule.vendor/lib.v2.branch\nmain",
            "submodule.core.path\ncore",
            "submodule.core.url\ngit@github.com:org/core.git",
        ]
        let raw = records.joined(separator: "\0") + "\0"

        let parsed = GitRepository.parseGitmodulesConfig(raw)
        XCTAssertEqual(parsed.count, 2)
        XCTAssertEqual(parsed[0].name, "vendor/lib.v2")
        XCTAssertEqual(parsed[0].path, "vendor/lib v2")
        XCTAssertEqual(parsed[0].url, "https://github.com/org/lib-v2.git")
        XCTAssertEqual(parsed[0].branch, "main")

        XCTAssertEqual(parsed[1].name, "core")
        XCTAssertEqual(parsed[1].path, "core")
        XCTAssertEqual(parsed[1].url, "git@github.com:org/core.git")
        XCTAssertNil(parsed[1].branch)
    }

    func testParsesSubmoduleStatusLines() {
        let out = """
         1111111111111111111111111111111111111111 libs/alpha (v1.2.0)
        -2222222222222222222222222222222222222222 libs/uninit path
        +3333333333333333333333333333333333333333 vendor/beta (heads/main)
        U4444444444444444444444444444444444444444 vendor/conflict
        """

        let entries = GitRepository.parseSubmoduleStatus(out)
        XCTAssertEqual(entries.count, 4)

        XCTAssertEqual(entries[0].state, .clean)
        XCTAssertEqual(entries[0].path, "libs/alpha")
        XCTAssertEqual(entries[0].describe, "v1.2.0")

        XCTAssertEqual(entries[1].state, .uninitialized)
        XCTAssertEqual(entries[1].path, "libs/uninit path")
        XCTAssertNil(entries[1].describe)

        XCTAssertEqual(entries[2].state, .commitChanged)
        XCTAssertEqual(entries[2].path, "vendor/beta")
        XCTAssertEqual(entries[2].describe, "heads/main")

        XCTAssertEqual(entries[3].state, .conflicted)
        XCTAssertEqual(entries[3].path, "vendor/conflict")
        XCTAssertNil(entries[3].describe)
    }

    func testParsesPorcelainV2SubmoduleFlags() {
        let out = [
            "# branch.head main",
            "1 .M SC.. 160000 160000 160000 aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb libs/alpha",
            "1 .M S.MU 160000 160000 160000 cccccccccccccccccccccccccccccccccccccccc cccccccccccccccccccccccccccccccccccccccc libs/dirty",
            "1 M. N... 100644 100644 100644 dddddddddddddddddddddddddddddddddddddddd eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee README.md",
            "",
        ].joined(separator: "\0")

        let status = GitRepository.parseStatus(out)
        XCTAssertEqual(status.staged.count, 1)
        XCTAssertFalse(status.staged[0].isSubmodule)

        XCTAssertEqual(status.unstaged.count, 2)
        XCTAssertTrue(status.unstaged[0].isSubmodule)
        XCTAssertEqual(status.unstaged[0].submoduleState, SubmoduleChangeState(commitChanged: true, hasModifiedContent: false, hasUntrackedContent: false))

        XCTAssertTrue(status.unstaged[1].isSubmodule)
        XCTAssertEqual(status.unstaged[1].submoduleState, SubmoduleChangeState(commitChanged: false, hasModifiedContent: true, hasUntrackedContent: true))
        XCTAssertEqual(status.unstaged[1].submoduleState?.isDirty, true)
    }

    // MARK: - Integration Tests (Real Git CLI)

    func testAddStatusDiffEditDeinitAndRemoveSubmodule() async throws {
        // Create a child repository and publish it to a bare remote.
        let child = try await TempRepo(initialFiles: ["lib.swift": "let version = 1\n"])
        _ = try await child.addRemote(push: true)
        let childRemotePath = child.root.appendingPathComponent("remote.git").path

        // Create parent repository and allow local file protocol for this test repo.
        let parent = try await TempRepo(initialFiles: ["README.md": "# Parent\n"])
        try await parent.g("config", "protocol.file.allow", "always")

        // Fast-path: no `.gitmodules` yet.
        let initial = try await parent.repo.submodules()
        XCTAssertTrue(initial.isEmpty)

        // 1. Add submodule.
        try await parent.repo.addSubmodule(
            url: childRemotePath,
            path: "vendor/lib",
            branch: "main",
            environment: allowFileProtocolEnv
        )
        try await parent.commitAll("Add vendor/lib submodule")

        var subs = try await parent.repo.submodules()
        XCTAssertEqual(subs.count, 1)
        XCTAssertEqual(subs[0].path, "vendor/lib")
        XCTAssertEqual(subs[0].url, childRemotePath)
        XCTAssertEqual(subs[0].branch, "main")
        XCTAssertEqual(subs[0].state, .clean)
        XCTAssertTrue(subs[0].isDirect)

        // 2. Make a new commit inside the submodule working copy and verify status + DiffLoader.
        let subDir = parent.dir.appendingPathComponent("vendor/lib")
        let subGit = GitRunner(workingDirectory: subDir)
        try await subGit.run(["config", "user.name", "Tester"])
        try await subGit.run(["config", "user.email", "tester@example.com"])
        try await subGit.run(["config", "commit.gpgsign", "false"])
        try "let version = 2\n".write(to: subDir.appendingPathComponent("lib.swift"), atomically: true, encoding: .utf8)
        try await subGit.run(["add", "-A"])
        try await subGit.run(["commit", "-q", "-m", "Bump version to 2"])

        let st = try await parent.repo.status()
        let change = try XCTUnwrap(st.unstaged.first { $0.path == "vendor/lib" })
        XCTAssertTrue(change.isSubmodule)
        XCTAssertEqual(change.submoduleState?.commitChanged, true)

        subs = try await parent.repo.submodules()
        XCTAssertEqual(subs[0].state, .commitChanged)

        // Verify DiffLoader produces `.submodule(SubmoduleDiffPayload)` instead of `.notFound`.
        let (sideA, sideB) = await DiffLoader.sides(for: .workingTree(path: "vendor/lib"), repo: parent.repo)
        let loaded = await DiffLoader.load(repo: parent.repo, a: sideA, b: sideB, ignoreWhitespace: false)
        guard case .submodule(let payload) = loaded else {
            XCTFail("Expected .submodule diff result, got \(loaded)")
            return
        }
        XCTAssertEqual(payload.path, "vendor/lib")
        XCTAssertEqual(payload.direction, .fastForward)
        XCTAssertEqual(payload.commits.count, 1)
        XCTAssertEqual(payload.commits[0].subject, "Bump version to 2")
        XCTAssertNotNil(payload.oldSHA)
        XCTAssertNotNil(payload.newSHA)
        XCTAssertNotEqual(payload.oldSHA, payload.newSHA)

        // Discard submodule pointer change reverts submodule HEAD cleanly.
        try await parent.repo.discard([change])
        let afterDiscard = try await parent.repo.submodules()
        XCTAssertEqual(afterDiscard[0].state, .clean)

        // 3. Edit branch & URL + sync.
        try await parent.repo.setSubmoduleBranch(path: "vendor/lib", branch: nil)
        subs = try await parent.repo.submodules()
        XCTAssertNil(subs[0].branch)

        let updatedURL = childRemotePath + "/"
        try await parent.repo.setSubmoduleURL(path: "vendor/lib", url: updatedURL, sync: true)
        subs = try await parent.repo.submodules()
        XCTAssertEqual(subs[0].url, updatedURL)
        try await parent.commitAll("Update submodule URL and branch")

        // 4. Deinit leaves `.gitmodules` entry as uninitialized.
        try await parent.repo.deinitSubmodule(path: "vendor/lib", force: false)
        subs = try await parent.repo.submodules()
        XCTAssertEqual(subs.count, 1)
        XCTAssertEqual(subs[0].state, .uninitialized)

        // Re-initialize via updateSubmodules.
        try await parent.repo.updateSubmodules(paths: ["vendor/lib"], initSubmodules: true, recursive: true)
        subs = try await parent.repo.submodules()
        XCTAssertEqual(subs[0].state, .clean)

        // 5. Remove permanently cleans `.gitmodules`, working tree, and `.git/modules/<name>`.
        try await parent.repo.removeSubmodule(subs[0], force: false)
        subs = try await parent.repo.submodules()
        XCTAssertTrue(subs.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: subDir.path))
        let moduleGitDir = parent.dir.appendingPathComponent(".git/modules/vendor/lib")
        XCTAssertFalse(FileManager.default.fileExists(atPath: moduleGitDir.path))
    }

    func testCloneWithRecurseSubmodulesInitializesSubmodule() async throws {
        let child = try await TempRepo(initialFiles: ["c.txt": "child\n"])
        _ = try await child.addRemote(push: true)
        let childRemotePath = child.root.appendingPathComponent("remote.git").path

        let parent = try await TempRepo(initialFiles: ["p.txt": "parent\n"])
        try await parent.g("config", "protocol.file.allow", "always")
        try await parent.repo.addSubmodule(url: childRemotePath, path: "deps/child", environment: allowFileProtocolEnv)
        try await parent.commitAll("Add child")
        _ = try await parent.addRemote(push: true)
        let parentRemotePath = parent.root.appendingPathComponent("remote.git").path

        let dest = parent.root.appendingPathComponent("cloned-recursive")
        let cloned = try await GitRepository.clone(
            remoteURL: parentRemotePath,
            to: dest,
            recurseSubmodules: true,
            environment: allowFileProtocolEnv
        )
        let subs = try await cloned.submodules()
        XCTAssertEqual(subs.count, 1)
        XCTAssertEqual(subs[0].path, "deps/child")
        XCTAssertEqual(subs[0].state, .clean)
    }

    func testStoreOpensSubmoduleTabAndClosesItOnRemoval() async throws {
        let child = try await TempRepo(initialFiles: ["c.txt": "child\n"])
        _ = try await child.addRemote(push: true)
        let childRemotePath = child.root.appendingPathComponent("remote.git").path

        let parent = try await TempRepo(initialFiles: ["p.txt": "parent\n"])
        try await parent.g("config", "protocol.file.allow", "always")
        try await parent.repo.addSubmodule(url: childRemotePath, path: "deps/child", environment: allowFileProtocolEnv)
        try await parent.commitAll("Add child")

        let suite = "graph-submodule-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let workspace = WorkspaceStore(defaults: defaults)
        let store = RepositoryStore(repo: parent.repo)
        let tab = RepositoryTab(content: .repository(url: parent.dir, store: store, error: nil))
        workspace.adoptTabsForTesting([tab], active: tab.id)
        await store.reload()

        let sub = try XCTUnwrap(store.submodules.first)
        store.openSubmodule(at: sub.absolutePath)
        XCTAssertEqual(workspace.tabs.count, 2)
        XCTAssertEqual(workspace.activeTab?.url?.lastPathComponent, "child")

        // Opening again focuses the existing tab instead of opening a duplicate.
        store.openSubmodule(at: sub.absolutePath)
        XCTAssertEqual(workspace.tabs.count, 2)

        await store.removeSubmodule(sub, force: false)
        XCTAssertEqual(workspace.tabs.map(\.id), [tab.id])
        XCTAssertTrue(store.submodules.isEmpty)
    }

    func testSafeSubmoduleMetadataDirectoryRejectsPathTraversal() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("sub-sec-\(UUID().uuidString)")
        let gitDir = root.appendingPathComponent("repo/.git", isDirectory: true)
        let victim = root.appendingPathComponent("victim", isDirectory: true)
        try FileManager.default.createDirectory(at: gitDir.appendingPathComponent("modules"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: victim, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        XCTAssertNil(GitRepository.safeSubmoduleMetadataDirectory(gitDir: gitDir, submoduleName: ""))
        XCTAssertNil(GitRepository.safeSubmoduleMetadataDirectory(gitDir: gitDir, submoduleName: "."))
        XCTAssertNil(GitRepository.safeSubmoduleMetadataDirectory(gitDir: gitDir, submoduleName: ".."))
        XCTAssertNil(GitRepository.safeSubmoduleMetadataDirectory(gitDir: gitDir, submoduleName: "../../victim"))
        XCTAssertNil(GitRepository.safeSubmoduleMetadataDirectory(gitDir: gitDir, submoduleName: "vendor/../../../victim"))
        XCTAssertNil(GitRepository.safeSubmoduleMetadataDirectory(gitDir: gitDir, submoduleName: "/tmp/outside"))

        let valid = GitRepository.safeSubmoduleMetadataDirectory(gitDir: gitDir, submoduleName: "vendor/lib")
        XCTAssertNotNil(valid)
        XCTAssertTrue(valid?.path.hasSuffix("/modules/vendor/lib") == true)

        // Leading/trailing whitespace is significant in Git submodule names and must never collapse onto `"lib"`.
        let spaced = GitRepository.safeSubmoduleMetadataDirectory(gitDir: gitDir, submoduleName: " lib ")
        let plain = GitRepository.safeSubmoduleMetadataDirectory(gitDir: gitDir, submoduleName: "lib")
        XCTAssertNotNil(spaced)
        XCTAssertNotNil(plain)
        XCTAssertNotEqual(spaced?.path, plain?.path)
        XCTAssertTrue(spaced?.path.hasSuffix("/modules/ lib ") == true)
    }

    func testRemovingSpacedSubmodulePreservesUnspacedSubmoduleMetadata() async throws {
        let child = try await TempRepo(initialFiles: ["a.txt": "hello\n"])
        _ = try await child.addRemote(push: true)
        let childRemotePath = child.root.appendingPathComponent("remote.git").path

        let parent = try await TempRepo(initialFiles: ["root.txt": "ok\n"])
        try await parent.g("config", "protocol.file.allow", "always")
        _ = try await parent.git.run(["-c", "protocol.file.allow=always", "submodule", "add", "--name", "lib", childRemotePath, "sub1"])
        _ = try await parent.git.run(["-c", "protocol.file.allow=always", "submodule", "add", "--name", " lib ", childRemotePath, "sub2"])
        try await parent.commitAll("Add both submodules")

        // Create a local-only ref inside `"lib"`'s metadata directory to verify it stays intact.
        let sub1Git = GitRunner(workingDirectory: parent.dir.appendingPathComponent("sub1"))
        _ = try await sub1Git.run(["branch", "local-only-ref"])

        let subs = try await parent.repo.submodules()
        let spacedSub = try XCTUnwrap(subs.first { $0.name == " lib " })
        try await parent.repo.removeSubmodule(spacedSub, force: true)

        let dirs = try await parent.repo.gitDirectories()
        let libMetadata = dirs.gitDir.appendingPathComponent("modules/lib")
        let spacedMetadata = dirs.gitDir.appendingPathComponent("modules/ lib ")
        XCTAssertTrue(FileManager.default.fileExists(atPath: libMetadata.path), "First submodule's .git/modules/lib must remain intact")
        XCTAssertFalse(FileManager.default.fileExists(atPath: spacedMetadata.path), "Removed submodule's .git/modules/ lib  should be cleaned up")

        let remainingBranches = try await sub1Git.run(["branch", "--list", "local-only-ref"])
        XCTAssertTrue(remainingBranches.contains("local-only-ref"), "Local-only ref in first submodule must survive")
    }

    func testSubmoduleConflictDetectionAndDiffPayloadLabels() async throws {
        let child = try await TempRepo(initialFiles: ["lib.txt": "v1\n"])
        let rawC1 = try await child.repo.headSHA()
        let c1 = try XCTUnwrap(rawC1)
        try child.write("lib.txt", "v2\n"); try await child.commitAll("v2")
        let rawC2 = try await child.repo.headSHA()
        let c2 = try XCTUnwrap(rawC2)
        // Diverge from c1 on a second branch so c2 and c3 have no fast-forward relationship.
        try await child.repo.createBranch("alt", from: c1, checkout: true)
        try child.write("lib.txt", "v3\n"); try await child.commitAll("v3")
        let rawC3 = try await child.repo.headSHA()
        let c3 = try XCTUnwrap(rawC3)
        let bareURL = try await child.addRemote(push: false)
        _ = try await child.g("push", "origin", "--all")
        _ = bareURL
        let childRemotePath = child.root.appendingPathComponent("remote.git").path

        let parent = try await TempRepo(initialFiles: ["root.txt": "ok\n"])
        try await parent.g("config", "protocol.file.allow", "always")
        try await parent.repo.addSubmodule(url: childRemotePath, path: "deps/lib", environment: allowFileProtocolEnv)
        let subGit = GitRunner(workingDirectory: parent.dir.appendingPathComponent("deps/lib"))
        _ = try await subGit.run(["fetch", "--all"])
        _ = try await subGit.run(["checkout", c1])
        try await parent.commitAll("Pin c1")

        try await parent.repo.createBranch("feat", checkout: true)
        _ = try await subGit.run(["checkout", c3])
        try await parent.commitAll("Pin c3 on feat")

        try await parent.repo.checkout("main")
        _ = try await subGit.run(["checkout", c2])
        try await parent.commitAll("Pin c2 on main")

        do {
            try await parent.repo.merge("feat")
            XCTFail("Expected submodule gitlink conflict")
        } catch {}

        var session = try await MergeLoader.load(repo: parent.repo, path: "deps/lib")
        XCTAssertEqual(session.fileLevel?.isSubmodule, true)
        XCTAssertEqual(session.fileLevel?.submoduleOursSHA, c2)
        XCTAssertEqual(session.fileLevel?.submoduleTheirsSHA, c3)
        XCTAssertFalse(session.readyToResolve)

        session.resolutions[0] = .theirs
        XCTAssertTrue(session.readyToResolve)
        try await MergeLoader.finish(session, repo: parent.repo)
        let statusAfter = try await parent.repo.status()
        XCTAssertTrue(statusAfter.conflicted.isEmpty)

        // Cover all SubmoduleDiffPayload labels and deltas.
        let sample = SubmoduleCommitSummary(sha: c1, subject: "s", authorName: "A", date: .now)
        XCTAssertEqual(SubmoduleDiffPayload(path: "a/b", url: nil, oldSHA: nil, newSHA: c1, oldCommit: nil, newCommit: sample, commits: [], direction: .added, isDirty: false, hasUntracked: false, isUninitialized: false).statusLabel, "Added")
        XCTAssertEqual(SubmoduleDiffPayload(path: "a/b", url: nil, oldSHA: c1, newSHA: nil, oldCommit: sample, newCommit: nil, commits: [], direction: .removed, isDirty: false, hasUntracked: false, isUninitialized: false).statusLabel, "Removed")
        let rew = SubmoduleDiffPayload(path: "a/b", url: nil, oldSHA: c2, newSHA: c1, oldCommit: sample, newCommit: sample, commits: [sample], direction: .rewound, isDirty: false, hasUntracked: false, isUninitialized: false)
        XCTAssertEqual(rew.statusLabel, "Rewound")
        XCTAssertEqual(rew.deltaLabel, "−1 commit")
        let div = SubmoduleDiffPayload(path: "a/b", url: nil, oldSHA: c2, newSHA: c3, oldCommit: sample, newCommit: sample, commits: [sample, sample], direction: .diverged, isDirty: false, hasUntracked: false, isUninitialized: false)
        XCTAssertEqual(div.statusLabel, "Diverged")
        XCTAssertEqual(div.deltaLabel, "2 commits")
        let dirty = SubmoduleDiffPayload(path: "a/b", url: nil, oldSHA: c1, newSHA: c1, oldCommit: sample, newCommit: sample, commits: [], direction: .dirtyOnly, isDirty: true, hasUntracked: true, isUninitialized: false)
        XCTAssertEqual(dirty.statusLabel, "Dirty Working Tree")
        XCTAssertEqual(dirty.deltaLabel, "Modified & untracked")
        let uninit = SubmoduleDiffPayload(path: "a/b", url: nil, oldSHA: c1, newSHA: c1, oldCommit: nil, newCommit: nil, commits: [], direction: .unchanged, isDirty: false, hasUntracked: false, isUninitialized: true)
        XCTAssertEqual(uninit.statusLabel, "Uninitialized")
        XCTAssertNil(uninit.deltaLabel)
    }
}
