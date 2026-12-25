import XCTest
@testable import Graph

final class GitParsingTests: XCTestCase {
    func testRenamePath() {
        XCTAssertEqual(GitRepository.resolveRenamePath("src/{a => b}/f.swift"), "src/b/f.swift")
        XCTAssertEqual(GitRepository.resolveRenamePath("old.txt => new.txt"), "new.txt")
        XCTAssertEqual(GitRepository.resolveRenamePath("{src => }/f.swift"), "f.swift")
        XCTAssertEqual(GitRepository.resolveRenamePath("app/{locale}/{old.ts => new.ts}"), "app/{locale}/new.ts")
        XCTAssertEqual(GitRepository.resolveRenamePath("src/routes/{slug}/+page.svelte"), "src/routes/{slug}/+page.svelte")
        XCTAssertEqual(GitRepository.resolveRenamePath("weird}before{brace.txt"), "weird}before{brace.txt")
        XCTAssertEqual(GitRepository.resolveRenamePath("a}b => c{d"), "c{d")
    }

    func testParseStatus() {
        let out = [
            "# branch.head main",
            "# branch.upstream origin/main",
            "# branch.ab +2 -1",
            "1 .M N... 100644 100644 100644 abc abc a.txt",
            "2 R. N... 100644 100644 100644 abc def R100 moved.txt",
            "orig.txt",
            "u UU N... 100644 100644 100644 100644 a b c conflict.txt",
            "? new.txt",
            ""
        ].joined(separator: "\0")
        let st = GitRepository.parseStatus(out)
        XCTAssertEqual(st.branch, "main")
        XCTAssertEqual(st.upstream, "origin/main")
        XCTAssertEqual(st.ahead, 2)
        XCTAssertEqual(st.behind, 1)
        XCTAssertEqual(st.unstaged.map(\.path), ["a.txt", "new.txt"])
        XCTAssertEqual(st.staged.count, 1)
        XCTAssertEqual(st.staged.first?.path, "moved.txt")
        XCTAssertEqual(st.staged.first?.oldPath, "orig.txt")
        XCTAssertEqual(st.staged.first?.status, .renamed)
        XCTAssertEqual(st.conflicted.map(\.path), ["conflict.txt"])
    }

    func testNulDelimitedNumstatAndRawParsersPreserveBracesAndQuotes() {
        let numZ = "4\t1\tsrc/routes/{slug}/+page.svelte\07\t2\t\0src/{id}/old.ts\0root.ts\0"
        let stats = GitRepository.parseNumstatZ(numZ)
        XCTAssertEqual(stats["src/routes/{slug}/+page.svelte"]?.0, 4)
        XCTAssertEqual(stats["src/routes/{slug}/+page.svelte"]?.1, 1)
        XCTAssertEqual(stats["root.ts"]?.0, 7)
        XCTAssertEqual(stats["root.ts"]?.1, 2)

        let nsZ = "M\0src/routes/{slug}/+page.svelte\0R085\0src/{id}/old.ts\0root.ts\0"
        let changed = GitRepository.parseChangedFilesZ(nameStatus: nsZ, numstat: numZ)
        XCTAssertEqual(changed.count, 2)
        XCTAssertEqual(changed[0].path, "src/routes/{slug}/+page.svelte")
        XCTAssertEqual(changed[0].additions, 4)
        XCTAssertEqual(changed[1].path, "root.ts")
        XCTAssertEqual(changed[1].oldPath, "src/{id}/old.ts")
        XCTAssertEqual(changed[1].status, .renamed)
        XCTAssertEqual(changed[1].additions, 7)

        let rawZ = ":100644 100644 111 222 R090\0a/{x}/1.txt\02.txt\0:100644 100644 333 444 M\0\"quoted\".txt\03\t1\t\0a/{x}/1.txt\02.txt\05\t0\t\"quoted\".txt\0"
        let rawParsed = GitRepository.parseRawNumstatZ(rawZ)
        XCTAssertEqual(rawParsed.count, 2)
        XCTAssertEqual(rawParsed[0].path, "2.txt")
        XCTAssertEqual(rawParsed[0].oldPath, "a/{x}/1.txt")
        XCTAssertEqual(rawParsed[0].additions, 3)
        XCTAssertEqual(rawParsed[1].path, "\"quoted\".txt")
        XCTAssertEqual(rawParsed[1].additions, 5)
    }

    func testHexOIDAndSlashRemoteSplitting() {
        XCTAssertTrue(GitRepository.isHexOID(String(repeating: "a", count: 40)))
        XCTAssertTrue(GitRepository.isHexOID(String(repeating: "F", count: 64)))
        XCTAssertFalse(GitRepository.isHexOID(String(repeating: "a", count: 39)))
        XCTAssertFalse(GitRepository.isHexOID(String(repeating: "g", count: 40)))

        let remotes = ["origin", "upstream", "upstream/team"]
        let split = GitRepository.splitRemoteBranch("upstream/team/feature/login", knownRemotes: remotes)
        XCTAssertEqual(split?.remote, "upstream/team")
        XCTAssertEqual(split?.branch, "feature/login")

        let grouped = GitRepository.groupByRemote(["upstream/team/main", "upstream/dev", "origin/a/b"], knownRemotes: remotes)
        XCTAssertEqual(grouped.count, 3)
        XCTAssertEqual(grouped.first { $0.remote == "upstream/team" }?.branches, ["main"])
        XCTAssertEqual(grouped.first { $0.remote == "upstream" }?.branches, ["dev"])
    }

    func testUndoStackAndActionDescriptions() {
        var stack = UndoStack(limit: 2)
        let a1 = UndoableAction.reset(previousSHA: "1111111aaaa", targetSHA: "2222222bbbb", branch: "main")
        let a2 = UndoableAction.rebase(previousSHA: "3333333cccc", branch: "feat", summary: "3 commits")
        let a3 = UndoableAction.deleteBranch(name: "topic", sha: "4444444dddd")

        stack.push(a1)
        stack.push(a2)
        stack.push(a3)
        XCTAssertEqual(stack.items.count, 2)
        XCTAssertEqual(stack.latest?.id, a3.id)
        XCTAssertTrue(a1.menuTitle.contains("2222222"))
        XCTAssertTrue(a2.summary.contains("feat"))
        XCTAssertEqual(a3.targetSHA, "4444444dddd")
        XCTAssertTrue(a3.restoredToastMessage.contains("topic"))

        stack.remove(id: a2.id)
        XCTAssertEqual(stack.items.count, 1)
        XCTAssertEqual(stack.pop()?.id, a3.id)
        XCTAssertTrue(stack.isEmpty)
        stack.push(a1)
        stack.clear()
        XCTAssertTrue(stack.isEmpty)
    }
}
