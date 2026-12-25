import AppKit
import SwiftUI
import XCTest
@testable import Graph

final class GlobalShortcutTests: XCTestCase {
    func testDefaultQuickCommitShortcutDisplayAndValidity() {
        let def = GlobalShortcut.defaultQuickCommit
        XCTAssertTrue(def.isValidGlobalShortcut)
        XCTAssertEqual(def.displayString, "⌃⌥⌘K")
    }

    func testRequiresPrimaryModifier() {
        let shiftOnly = GlobalShortcut(keyCode: 8, carbonModifiers: GlobalShortcut.CarbonModifier.shift)
        XCTAssertFalse(shiftOnly.isValidGlobalShortcut)

        let optShiftC = GlobalShortcut(
            keyCode: 8,
            carbonModifiers: GlobalShortcut.CarbonModifier.option | GlobalShortcut.CarbonModifier.shift
        )
        XCTAssertTrue(optShiftC.isValidGlobalShortcut)
        XCTAssertEqual(optShiftC.displayString, "⌥⇧C")
    }

    func testSettingsPersistenceRoundTrip() {
        let suite = "com.trongduong.graph.tests.quickcommit.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }

        XCTAssertEqual(QuickCommitSettings.shortcut(defaults), .defaultQuickCommit)
        XCTAssertFalse(QuickCommitSettings.autoGeneratesAI(defaults))
        let custom = GlobalShortcut(
            keyCode: 8,
            carbonModifiers: GlobalShortcut.CarbonModifier.option | GlobalShortcut.CarbonModifier.shift
        )
        QuickCommitSettings.saveShortcut(custom, defaults: defaults)
        defaults.set(true, forKey: QuickCommitSettings.autoGenerateAIKey)
        XCTAssertEqual(QuickCommitSettings.shortcut(defaults), custom)
        XCTAssertTrue(QuickCommitSettings.autoGeneratesAI(defaults))

        QuickCommitSettings.resetDefaults(defaults)
        XCTAssertEqual(QuickCommitSettings.shortcut(defaults), .defaultQuickCommit)
        XCTAssertFalse(QuickCommitSettings.autoGeneratesAI(defaults))
    }
}

final class QuickCommitURLTests: XCTestCase {
    func testParsesQuickCommitWithoutPath() {
        let url = URL(string: "graph://quick-commit")!
        XCTAssertEqual(GraphDeepLink.parse(url), .quickCommit(path: nil))
    }

    func testParsesQuickCommitWithEncodedPath() {
        let url = URL(string: "graph://quick-commit?path=/Users/test/My%20Repo")!
        XCTAssertEqual(GraphDeepLink.parse(url), .quickCommit(path: URL(fileURLWithPath: "/Users/test/My Repo")))
    }

    func testParsesRepoAliasAndTildeExpansion() {
        let url = URL(string: "graph://quick-commit?repo=~/Developer/Graph")!
        let expected = URL(fileURLWithPath: ("~/Developer/Graph" as NSString).expandingTildeInPath).standardizedFileURL
        XCTAssertEqual(GraphDeepLink.parse(url), .quickCommit(path: expected))
    }

    func testParsesOpenRepoAndRejectsInvalidURLs() {
        let openURL = URL(string: "graph://open?path=/tmp/demo")!
        XCTAssertEqual(GraphDeepLink.parse(openURL), .openRepo(path: URL(fileURLWithPath: "/tmp/demo")))

        XCTAssertNil(GraphDeepLink.parse(URL(string: "https://quick-commit")!))
        XCTAssertNil(GraphDeepLink.parse(URL(string: "graph://unknown")!))
        XCTAssertNil(GraphDeepLink.parse(URL(string: "graph://open")!))
        XCTAssertNil(GraphDeepLink.parse(URL(string: "graph://license")!))
        XCTAssertNil(GraphDeepLink.parse(URL(string: "graph://activate?key=GRAPH-1234-ABCD")!))
    }

    func testBuildsAndRoundTripsURL() {
        let repoURL = URL(fileURLWithPath: "/tmp/Sample Repo")
        let built = GraphDeepLink.quickCommitURL(for: repoURL)
        XCTAssertEqual(GraphDeepLink.parse(built), .quickCommit(path: repoURL.standardizedFileURL))
    }
}

final class DirtyRepoScannerTests: XCTestCase {
    func testRanksMostRecentlyModifiedDirtyRepoFirst() async throws {
        let clean = try await TempRepo(initialFiles: ["a.txt": "clean\n"])
        let olderDirty = try await TempRepo(initialFiles: ["old.txt": "v1\n"])
        let newerDirty = try await TempRepo(initialFiles: ["new.txt": "v1\n"])

        try olderDirty.write("old.txt", "v2\n")
        let olderTime = Date().addingTimeInterval(-120)
        try FileManager.default.setAttributes(
            [.modificationDate: olderTime],
            ofItemAtPath: olderDirty.dir.appendingPathComponent("old.txt").path
        )

        try newerDirty.write("new.txt", "v2\n")
        try newerDirty.write("brand_new.txt", "hello\n")

        let bogus = FileManager.default.temporaryDirectory.appendingPathComponent("does-not-exist-\(UUID().uuidString)")
        let results = await DirtyRepoScanner.scan(candidates: [
            clean.dir,
            bogus,
            olderDirty.dir,
            newerDirty.dir,
            newerDirty.dir // duplicate should be deduplicated
        ])

        XCTAssertEqual(results.count, 3)
        XCTAssertEqual(results[0].canonicalPath, GitRepository.canonicalPath(newerDirty.dir.path))
        XCTAssertEqual(results[0].changedFileCount, 2)
        XCTAssertTrue(results[0].isDirty)

        XCTAssertEqual(results[1].canonicalPath, GitRepository.canonicalPath(olderDirty.dir.path))
        XCTAssertEqual(results[1].changedFileCount, 1)
        XCTAssertTrue(results[1].isDirty)

        XCTAssertEqual(results[2].canonicalPath, GitRepository.canonicalPath(clean.dir.path))
        XCTAssertFalse(results[2].isDirty)
    }
}

final class CommitContextSelectivePathsTests: XCTestCase {
    func testGatherOnlyPathsFiltersTrackedAndUntrackedFiles() async throws {
        let temp = try await TempRepo(initialFiles: ["a.txt": "one\n", "b.txt": "two\n"])
        try temp.write("a.txt", "one-edited\n")
        try temp.write("b.txt", "two-edited\n")
        try temp.write("u1.txt", "new one\n")
        try temp.write("u2.txt", "new two\n")

        let context = try await CommitContext.gather(repo: temp.repo, onlyPaths: ["a.txt", "u1.txt"])
        XCTAssertEqual(context.source, .unstaged)
        XCTAssertEqual(context.selectedFileCount, 2)
        XCTAssertEqual(context.sourceNote, "Generated from 2 selected files")
        XCTAssertTrue(context.diff.contains("a.txt"))
        XCTAssertFalse(context.diff.contains("b.txt"))
        XCTAssertEqual(context.untracked, ["u1.txt"])
    }

    func testGatherOnlyPathsEmptyThrowsNothingToDescribe() async throws {
        let temp = try await TempRepo(initialFiles: ["a.txt": "one\n"])
        try temp.write("a.txt", "two\n")
        do {
            _ = try await CommitContext.gather(repo: temp.repo, onlyPaths: [])
            XCTFail("Expected nothingToDescribe error")
        } catch CommitMessageError.nothingToDescribe {
            // Expected
        }
    }
}

@MainActor
final class QuickCommitModelTests: XCTestCase {
    func testBatchModeStagesOnlySelectedFilesAndLeavesUncheckedUntouched() async throws {
        let temp = try await TempRepo(initialFiles: ["a.txt": "one\n", "b.txt": "two\n"])
        try temp.write("a.txt", "one-edited\n")
        try temp.write("b.txt", "two-edited\n")

        let model = QuickCommitModel()
        model.autoGenerateEnabled = { true }
        model.closeAfterCommit = { false }
        var generatedPaths: Set<String>?
        model.generateMessageHandler = { _, paths in
            generatedPaths = paths
            return GeneratedCommitMessage(
                text: "feat: update files\n\nBody details.",
                source: .unstaged,
                truncated: false,
                note: "Generated from 2 selected files"
            )
        }
        var mutatedURL: URL?
        model.onDidMutateRepo = { mutatedURL = $0 }

        await model.reloadStatus(for: temp.repo, preserveSelection: false, allowAutoGenerate: false)
        // Load via explicit repo so activeRepo is bound and auto-generation runs.
        model.load(explicitRepoURL: temp.dir, candidateURLs: [temp.dir])
        try await waitUntil { model.activeRepo != nil && !model.isGenerating && !model.summary.isEmpty }

        XCTAssertEqual(model.stagingMode, .batch)
        XCTAssertEqual(model.selectedBatchPaths, ["a.txt", "b.txt"])
        XCTAssertEqual(generatedPaths, ["a.txt", "b.txt"])
        XCTAssertEqual(model.summary, "feat: update files")
        XCTAssertEqual(model.details, "Body details.")
        XCTAssertFalse(model.isMessageStale)

        // Uncheck b.txt -> marks generated message stale without touching git index.
        let bFile = try XCTUnwrap(model.status.unstaged.first { $0.path == "b.txt" })
        model.toggleSelection(bFile)
        XCTAssertTrue(model.isMessageStale)
        XCTAssertEqual(model.selectedBatchPaths, ["a.txt"])

        // Verify git index is still clean before committing.
        let statusBeforeCommit = try await temp.repo.status()
        XCTAssertTrue(statusBeforeCommit.staged.isEmpty)

        // Commit -> only a.txt is committed; b.txt remains unstaged.
        let ok = await model.commit(push: false)
        XCTAssertTrue(ok)
        XCTAssertNotNil(mutatedURL)

        let statusAfterCommit = try await temp.repo.status()
        XCTAssertTrue(statusAfterCommit.staged.isEmpty)
        XCTAssertEqual(statusAfterCommit.unstaged.map(\.path), ["b.txt"])

        let lastSubject = try await temp.g("log", "-1", "--format=%s").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(lastSubject, "feat: update files")
    }

    func testMissingIdentityPreservesBatchDraftAndSelectionUntilConfigured() async throws {
        let temp = try await TempRepo()
        try await temp.g("config", "user.useConfigOnly", "true")
        try await temp.g("config", "user.name", "")
        try temp.write("a.txt", "modified")
        let model = QuickCommitModel()
        model.autoGenerateEnabled = { false }
        model.closeAfterCommit = { false }
        model.load(explicitRepoURL: temp.dir, candidateURLs: [temp.dir])
        try await waitUntil { model.selectedBatchPaths.contains("a.txt") }
        model.summary = "Keep draft"
        let first = await model.commit()
        XCTAssertFalse(first)
        XCTAssertEqual(model.summary, "Keep draft")
        XCTAssertEqual(model.selectedBatchPaths, ["a.txt"])
        let status = try await temp.repo.status()
        XCTAssertTrue(status.staged.isEmpty)

        try await CommitIdentitySettings(repository: temp.dir).set(.name, to: "Configured")
        let retry = await model.commit()
        XCTAssertTrue(retry)
        let author = try await temp.g("show", "-s", "--format=format:%an", "HEAD")
        XCTAssertEqual(author, "Configured")
    }

    func testIndexModeRespectsExistingStagedFiles() async throws {
        let temp = try await TempRepo(initialFiles: ["a.txt": "one\n", "b.txt": "two\n"])
        try temp.write("a.txt", "one-staged\n")
        try temp.write("b.txt", "two-unstaged\n")
        try await temp.g("add", "a.txt")

        let model = QuickCommitModel()
        model.autoGenerateEnabled = { false }
        model.closeAfterCommit = { false }
        model.onDidMutateRepo = nil

        model.load(explicitRepoURL: temp.dir, candidateURLs: [temp.dir])
        try await waitUntil { model.activeRepo != nil && !model.isLoadingStatus && !model.status.staged.isEmpty }

        XCTAssertEqual(model.stagingMode, .index)
        XCTAssertEqual(model.selectedCommitFileCount, 1)

        model.summary = "fix: staged only"
        let ok = await model.commit(push: false)
        XCTAssertTrue(ok)

        let after = try await temp.repo.status()
        XCTAssertTrue(after.staged.isEmpty)
        XCTAssertEqual(after.unstaged.map(\.path), ["b.txt"])
    }

    func testPanelSwitchesDiffSourceForPartiallyStagedFile() async throws {
        let path = "nested/App.swift"
        let temp = try await TempRepo(initialFiles: ["App.swift": "original\n", path: "func run() {\n}\n"])
        try temp.write("App.swift", "unrelated change\n")
        try temp.write(path, "func run() {\n    fix()\n}\n")
        try await temp.repo.stage([path])
        let workingContents = "func run() {\n    fix()\n    print(\"DEBUG\")\n}\n"
        try temp.write(path, workingContents)
        let indexBefore = try await temp.g("ls-files", "--stage")

        let model = QuickCommitModel()
        model.autoGenerateEnabled = { false }
        model.onDidMutateRepo = nil
        model.load(explicitRepoURL: temp.dir, candidateURLs: [temp.dir])
        try await waitUntil { model.activeRepo != nil && !model.isLoadingStatus && model.status.staged.count == 1 }

        let host = NSHostingView(rootView: QuickCommitView(controller: .shared, model: model))
        let panel = QuickCommitPanel(contentRect: NSRect(x: 0, y: 0, width: 720, height: 440))
        panel.contentView = host
        panel.orderFrontRegardless()
        panel.makeKey()
        defer { panel.orderOut(nil) }

        func addedLines(in view: NSView) -> [String]? {
            if let table = view as? DiffNSTableView, let coordinator = table.dataSource as? DiffTableView.Coordinator {
                return coordinator.snapshot.document.sideBySide.rows.filter { $0.kind == .added }.compactMap { $0.right?.text }
            }
            return view.subviews.lazy.compactMap { addedLines(in: $0) }.first
        }

        func sendKey(_ keyCode: UInt16, _ text: String, modifiers: NSEvent.ModifierFlags = [], repeatKey: Bool = false) throws {
            let event = try XCTUnwrap(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: modifiers,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
                context: nil, characters: text, charactersIgnoringModifiers: text, isARepeat: repeatKey, keyCode: keyCode
            ))
            NSApp.sendEvent(event)
        }

        try await waitUntil { addedLines(in: host) == ["    fix()"] }
        XCTAssertEqual(model.focusedFileID, "S:\(path)")
        try sendKey(49, " ", modifiers: .shift)
        try await waitUntil { addedLines(in: host) == ["    print(\"DEBUG\")"] }
        XCTAssertEqual(model.focusedFileID, "W:\(path)")
        try sendKey(49, " ", modifiers: .shift, repeatKey: true)
        XCTAssertEqual(model.focusedFileID, "W:\(path)")

        try sendKey(37, "l", modifiers: .command)
        try await waitUntil { panel.firstResponder is NSTextView }
        try sendKey(49, " ", modifiers: .shift)
        try await waitUntil { model.summary == " " }
        XCTAssertEqual(model.focusedFileID, "W:\(path)")

        XCTAssertTrue(panel.makeFirstResponder(nil))
        try sendKey(49, " ", modifiers: .shift)
        try await waitUntil { addedLines(in: host) == ["    fix()"] }
        XCTAssertEqual(model.focusedFileID, "S:\(path)")
        let indexAfter = try await temp.g("ls-files", "--stage")
        XCTAssertEqual(indexAfter, indexBefore)
        XCTAssertEqual(try temp.read(path), workingContents)

        // A commit outside the panel can change HEAD while the same staged row stays selected.
        try await temp.g("commit", "-qm", "Apply the first fix")
        try temp.write(path, "func run() {\n    fix()\n    followUp()\n}\n")
        try await temp.repo.stage([path])
        model.refresh()
        try await waitUntil { addedLines(in: host) == ["    followUp()"] }
        XCTAssertEqual(model.focusedFileID, "S:\(path)")

        // Plain Space still unstages. The alternate row disappears and the same file stays in focus.
        try sendKey(49, " ")
        try await waitUntil { model.stagingMode == .batch && !model.isLoadingStatus }
        XCTAssertEqual(model.focusedFileID, "W:\(path)")
        XCTAssertFalse(model.switchFocusedDiff())
    }

    func testPanelPresentationTracksObservableKeyWindowFocus() async throws {
        let temp = try await TempRepo(initialFiles: ["a.txt": "one\n"])
        try temp.write("a.txt", "two\n")

        let controller = QuickCommitController.shared
        let previousAutoGenerate = controller.model.autoGenerateEnabled
        defer {
            controller.dismiss(restoreFocus: false)
            controller.model.autoGenerateEnabled = previousAutoGenerate
        }
        controller.model.autoGenerateEnabled = { false }
        controller.present(repoURL: temp.dir)
        try await waitUntil { controller.model.activeRepo != nil && !controller.model.isLoadingStatus }
        try await Task.sleep(for: .milliseconds(200))
        let panel = try XCTUnwrap(NSApp.windows.compactMap { $0 as? QuickCommitPanel }.first)
        panel.becomeKey()
        XCTAssertTrue(controller.isPanelKey)

        var observedResign = false
        withObservationTracking {
            _ = controller.isPanelKey
        } onChange: {
            observedResign = true
        }
        panel.resignKey()
        XCTAssertFalse(controller.isPanelKey)
        XCTAssertTrue(observedResign, "Command menus must invalidate when Quick Commit loses focus")

        var observedBecomeKey = false
        withObservationTracking {
            _ = controller.isPanelKey
        } onChange: {
            observedBecomeKey = true
        }
        panel.becomeKey()
        XCTAssertTrue(controller.isPanelKey)
        XCTAssertTrue(observedBecomeKey, "Command menus must invalidate when Quick Commit gains focus")
        controller.dismiss(restoreFocus: false)
        XCTAssertFalse(controller.isPanelKey)
    }

    func testMenuBarPopoverLayoutFromSyncAppKitContextDoesNotCrash() {
        let anchorWindow = NSWindow(
            contentRect: NSRect(x: 100, y: 100, width: 120, height: 40),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let anchorView = NSView(frame: NSRect(x: 0, y: 0, width: 40, height: 24))
        anchorWindow.contentView = anchorView
        anchorWindow.orderFront(nil)
        defer { anchorWindow.orderOut(nil) }

        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = false
        popover.contentViewController = NSHostingController(
            rootView: MenuBarCompanionView(onDismiss: {}, onOpenSettings: {})
        )
        popover.show(relativeTo: anchorView.bounds, of: anchorView, preferredEdge: .minY)
        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
        popover.performClose(nil)
    }

    func testAmendPrefillsHeadMessageAndAmendsCommit() async throws {
        let temp = try await TempRepo(initialFiles: ["a.txt": "one\n"])
        try temp.write("a.txt", "two\n")
        try await temp.commitAll("feat: original subject\n\nOriginal body.")

        let countBefore = try await temp.g("rev-list", "--count", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)

        let model = QuickCommitModel()
        model.autoGenerateEnabled = { false }
        model.closeAfterCommit = { false }
        model.onDidMutateRepo = nil

        model.load(explicitRepoURL: temp.dir, candidateURLs: [temp.dir])
        try await waitUntil { model.activeRepo != nil && model.headSHA != nil && !model.isLoadingStatus }

        model.setAmend(true)
        try await waitUntil { model.summary == "feat: original subject" }
        XCTAssertEqual(model.details, "Original body.")
        XCTAssertTrue(model.canCommit)

        model.summary = "feat: amended subject"
        let ok = await model.commit(push: false)
        XCTAssertTrue(ok)
        XCTAssertFalse(model.amend)

        let countAfter = try await temp.g("rev-list", "--count", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(countBefore, countAfter)
        let lastSubject = try await temp.g("log", "-1", "--format=%s").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(lastSubject, "feat: amended subject")
    }

    func testUndoLastCommitRestoresMessageAndChanges() async throws {
        let temp = try await TempRepo(initialFiles: ["a.txt": "one\n"])
        try temp.write("a.txt", "two\n")
        try await temp.commitAll("fix: second commit\n\nExtra context.")

        let model = QuickCommitModel()
        model.autoGenerateEnabled = { false }
        model.closeAfterCommit = { false }
        model.onDidMutateRepo = nil

        model.load(explicitRepoURL: temp.dir, candidateURLs: [temp.dir])
        try await waitUntil { model.activeRepo != nil && model.headSHA != nil && !model.isLoadingStatus }

        let undone = await model.undoLastCommit()
        XCTAssertTrue(undone)
        XCTAssertEqual(model.summary, "fix: second commit")
        XCTAssertEqual(model.details, "Extra context.")
        XCTAssertEqual(model.statusBanner, "Last commit undone")
        XCTAssertFalse(model.status.staged.isEmpty)

        let headSubject = try await temp.g("log", "-1", "--format=%s").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(headSubject, "initial")
    }

    func testOverlappingUndoDoesNotUndoPublishedParent() async throws {
        let temp = try await TempRepo(initialFiles: ["a.txt": "one\n"])
        try temp.write("a.txt", "two\n")
        try await temp.commitAll("published parent")
        _ = try await temp.addRemote(push: true)
        let publishedHead = try await temp.repo.headSHA()
        try temp.write("a.txt", "three\n")
        try await temp.commitAll("local commit")

        let model = QuickCommitModel()
        model.autoGenerateEnabled = { false }
        model.closeAfterCommit = { false }
        model.onDidMutateRepo = nil
        model.load(explicitRepoURL: temp.dir, candidateURLs: [temp.dir])
        try await waitUntil { model.headSHA != nil && !model.isLoadingStatus }

        let first = Task { await model.undoLastCommit() }
        let second = Task { await model.undoLastCommit() }
        let results = await [first.value, second.value]

        XCTAssertEqual(results.filter { $0 }.count, 1)
        let head = try await temp.repo.headSHA()
        XCTAssertEqual(head, publishedHead)
        XCTAssertNil(model.errorMessage)
        XCTAssertFalse(model.isCommitting)
        XCTAssertTrue(model.canUndoLastCommit)

        let blockedUndo = await model.undoLastCommit()
        XCTAssertFalse(blockedUndo)
        XCTAssertTrue(model.confirmUndoPublishedCommit)
        let unchangedHead = try await temp.repo.headSHA()
        XCTAssertEqual(unchangedHead, publishedHead)
        XCTAssertFalse(model.isCommitting)
        XCTAssertTrue(model.canUndoLastCommit)
    }

    func testAmendPushPreflightBlocksOverlappingUndo() async throws {
        let temp = try await TempRepo(initialFiles: ["a.txt": "one\n"])
        _ = try await temp.addRemote(push: true)
        try temp.write("a.txt", "two\n")
        try await temp.commitAll("local commit")
        let originalHead = try await temp.repo.headSHA()

        let model = QuickCommitModel()
        model.autoGenerateEnabled = { false }
        model.closeAfterCommit = { false }
        model.onDidMutateRepo = nil
        model.load(explicitRepoURL: temp.dir, candidateURLs: [temp.dir])
        try await waitUntil { model.headSHA != nil && !model.isLoadingStatus }
        model.setAmend(true)
        try await waitUntil { model.summary == "local commit" }

        let commit = Task { await model.commit(push: true) }
        let undo = Task { await model.undoLastCommit() }
        let results = await (commit.value, undo.value)

        XCTAssertFalse(results.0, "Amend & Push must wait for confirmation")
        XCTAssertFalse(results.1, "Undo must be blocked throughout the commit preflight")
        let head = try await temp.repo.headSHA()
        XCTAssertEqual(head, originalHead)
        XCTAssertTrue(model.confirmForcePushAmend)
        XCTAssertFalse(model.isCommitting)
        XCTAssertEqual(model.committingLabel, "")
        XCTAssertTrue(model.canCommit)
        XCTAssertTrue(model.canUndoLastCommit)
    }

    func testUndoPublishedCommitAndAmendForcePushRequireExplicitConfirmation() async throws {
        let temp = try await TempRepo(initialFiles: ["a.txt": "one\n"])
        _ = try await temp.addRemote(push: true)
        try temp.write("a.txt", "two\n")
        try await temp.commitAll("feat: published commit")
        _ = try await temp.repo.push()

        let model = QuickCommitModel()
        model.autoGenerateEnabled = { false }
        model.closeAfterCommit = { false }
        model.onDidMutateRepo = nil

        model.load(explicitRepoURL: temp.dir, candidateURLs: [temp.dir])
        try await waitUntil { model.activeRepo != nil && model.headSHA != nil && !model.isLoadingStatus }

        // Undoing an already-published commit requires explicit confirmation first.
        let blockedUndo = await model.undoLastCommit()
        XCTAssertFalse(blockedUndo)
        XCTAssertTrue(model.confirmUndoPublishedCommit)
        let subjectStillPublished = try await temp.g("log", "-1", "--format=%s").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(subjectStillPublished, "feat: published commit")

        let confirmedUndo = await model.undoLastCommit(confirmedPublished: true)
        XCTAssertTrue(confirmedUndo)
        XCTAssertFalse(model.confirmUndoPublishedCommit)
        XCTAssertEqual(model.summary, "feat: published commit")

        // Re-commit & push so HEAD is published again, then verify Amend & Push requires confirmation.
        let recommitted = await model.commit(push: true)
        XCTAssertTrue(recommitted)

        model.setAmend(true)
        try await waitUntil { model.summary == "feat: published commit" }
        model.summary = "feat: amended and force pushed"

        let blockedForcePush = await model.commit(push: true)
        XCTAssertFalse(blockedForcePush)
        XCTAssertTrue(model.confirmForcePushAmend)

        let confirmedForcePush = await model.commit(push: true, confirmedForcePush: true)
        XCTAssertTrue(confirmedForcePush)
        XCTAssertFalse(model.confirmForcePushAmend)

        let remoteSubject = try await temp.g("log", "-1", "--format=%s", "origin/main").trimmingCharacters(in: .whitespacesAndNewlines)
        XCTAssertEqual(remoteSubject, "feat: amended and force pushed")
    }

    func testHunkStagingTransitionsBatchModeToIndexMode() async throws {
        let initial = (1...20).map { "line \($0)" }.joined(separator: "\n") + "\n"
        var editedLines = (1...20).map { "line \($0)" }
        editedLines[1] = "line 2 edited"
        editedLines[18] = "line 19 edited"
        let edited = editedLines.joined(separator: "\n") + "\n"

        let temp = try await TempRepo(initialFiles: ["file.txt": initial])
        try temp.write("file.txt", edited)

        let model = QuickCommitModel()
        model.autoGenerateEnabled = { false }
        model.closeAfterCommit = { false }
        model.onDidMutateRepo = nil

        model.load(explicitRepoURL: temp.dir, candidateURLs: [temp.dir])
        try await waitUntil { model.activeRepo != nil && !model.status.unstaged.isEmpty }
        XCTAssertEqual(model.stagingMode, .batch)

        let rawDiff = try await temp.repo.diff(.workingTree(path: "file.txt"))
        let hunks = HunkPatch.split(rawDiff).hunks
        XCTAssertEqual(hunks.count, 2)

        let entry = HunkEntry(block: 0, hunk: hunks[0])
        await model.applyHunk(.stage, entry: entry, path: "file.txt")

        XCTAssertEqual(model.stagingMode, .index)
        XCTAssertEqual(model.status.staged.map(\.path), ["file.txt"])
        XCTAssertEqual(model.status.unstaged.map(\.path), ["file.txt"])
    }

    func testAISummaryAndSequentialSplitCommitFlow() async throws {
        let temp = try await TempRepo(initialFiles: [
            "feat.swift": "v1\n",
            "feat_test.swift": "t1\n",
            "README.md": "doc1\n"
        ])
        try temp.write("feat.swift", "v2\n")
        try temp.write("feat_test.swift", "t2\n")
        try temp.write("README.md", "doc2\n")

        var closed = false
        let model = QuickCommitModel()
        model.autoGenerateEnabled = { true }
        model.showAISummaryEnabled = { true }
        model.closeAfterCommit = { true }
        model.onDidMutateRepo = nil
        model.onRequestClose = { closed = true }

        let group1 = AICommitGroup(
            id: "g1",
            title: "Core feature",
            paths: ["feat.swift", "feat_test.swift"],
            commitMessage: "feat: update core feature"
        )
        let group2 = AICommitGroup(
            id: "g2",
            title: "Update docs",
            paths: ["README.md"],
            commitMessage: "docs: refresh readme"
        )
        model.analyzeReviewHandler = { _, _, _, _ in
            QuickCommitAIReview(
                summary: "Updates the core feature implementation with tests and refreshes the README.",
                commitMessage: "feat: update feature and docs",
                groups: [group1, group2],
                source: .unstaged,
                truncated: false,
                note: "Generated from 3 selected files"
            )
        }

        model.load(explicitRepoURL: temp.dir, candidateURLs: [temp.dir])
        try await waitUntil { model.activeRepo != nil && !model.isGenerating && model.changeSummary != nil }

        XCTAssertTrue(model.showsSummaryBanner)
        XCTAssertEqual(model.splitGroups.count, 2)
        XCTAssertEqual(model.summary, "feat: update feature and docs")

        // Select Group 1 -> selects only its 2 files and loads its message.
        model.selectSplitGroup(group1)
        XCTAssertEqual(model.activeSplitGroupID, "g1")
        XCTAssertEqual(model.selectedBatchPaths, ["feat.swift", "feat_test.swift"])
        XCTAssertEqual(model.summary, "feat: update core feature")

        // Commit Group 1 -> panel stays open and advances automatically to Group 2.
        let ok1 = await model.commit(push: false)
        XCTAssertTrue(ok1)
        XCTAssertFalse(closed, "Panel should stay open while remaining split groups exist")
        XCTAssertEqual(model.activeSplitGroupID, "g2")
        XCTAssertEqual(model.selectedBatchPaths, ["README.md"])
        XCTAssertEqual(model.summary, "docs: refresh readme")

        // Commit final Group 2 -> panel closes and working tree is clean.
        let ok2 = await model.commit(push: false)
        XCTAssertTrue(ok2)
        XCTAssertTrue(closed, "Panel should close after the final split group is committed")

        let afterStatus = try await temp.repo.status()
        XCTAssertTrue(afterStatus.isClean)

        let subjects = try await temp.g("log", "-2", "--format=%s")
            .split(separator: "\n")
            .map(String.init)
        XCTAssertEqual(subjects, ["docs: refresh readme", "feat: update core feature"])
    }

    func testQuickSelectByFolderSelectsMatchingFiles() async throws {
        let temp = try await TempRepo(initialFiles: [
            "App/A.swift": "1\n",
            "App/B.swift": "2\n",
            "Tests/T.swift": "3\n"
        ])
        try temp.write("App/A.swift", "1b\n")
        try temp.write("App/B.swift", "2b\n")
        try temp.write("Tests/T.swift", "3b\n")

        let model = QuickCommitModel()
        model.autoGenerateEnabled = { false }
        model.onDidMutateRepo = nil

        model.load(explicitRepoURL: temp.dir, candidateURLs: [temp.dir])
        try await waitUntil { model.activeRepo != nil && model.status.unstaged.count == 3 }

        XCTAssertEqual(model.folderGroups.count, 2)
        let appGroup = try XCTUnwrap(model.folderGroups.first { $0.label == "App" })
        model.selectQuickGroup(paths: appGroup.paths)
        XCTAssertEqual(model.selectedBatchPaths, ["App/A.swift", "App/B.swift"])
    }

    func testDiscardRevertsTrackedAndDeletesUntrackedFile() async throws {
        let temp = try await TempRepo(initialFiles: ["tracked.txt": "original\n"])
        try temp.write("tracked.txt", "modified\n")
        try temp.write("scratch.txt", "temporary\n")

        var mutatedURL: URL?
        let model = QuickCommitModel()
        model.autoGenerateEnabled = { false }
        model.onDidMutateRepo = { mutatedURL = $0 }

        model.load(explicitRepoURL: temp.dir, candidateURLs: [temp.dir])
        try await waitUntil { model.activeRepo != nil && model.status.unstaged.count == 2 }

        let tracked = try XCTUnwrap(model.status.unstaged.first { $0.path == "tracked.txt" })
        let ok1 = await model.discard([tracked])
        XCTAssertTrue(ok1)
        XCTAssertEqual(try temp.read("tracked.txt"), "original\n")
        XCTAssertEqual(model.status.unstaged.map(\.path), ["scratch.txt"])
        XCTAssertNotNil(mutatedURL)

        let untracked = try XCTUnwrap(model.status.unstaged.first { $0.path == "scratch.txt" })
        let ok2 = await model.discard([untracked])
        XCTAssertTrue(ok2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: temp.dir.appendingPathComponent("scratch.txt").path))
        XCTAssertTrue(model.status.isClean)
    }

    func testToggleGenerationUpdatesObservableIsGeneratingAndSupportsRestart() async throws {
        let temp = try await TempRepo(initialFiles: ["a.txt": "one\n"])
        try temp.write("a.txt", "two\n")

        let model = QuickCommitModel()
        model.autoGenerateEnabled = { false }
        var callCount = 0
        model.generateMessageHandler = { _, _ in
            callCount += 1
            let current = callCount
            try await Task.sleep(for: .milliseconds(current == 1 ? 500 : 30))
            return GeneratedCommitMessage(
                text: "feat: commit \(current)",
                source: .unstaged,
                truncated: false,
                note: "Generated \(current)"
            )
        }

        model.load(explicitRepoURL: temp.dir, candidateURLs: [temp.dir])
        try await waitUntil { model.activeRepo != nil && model.canGenerateMessage }

        var observedStart = false
        withObservationTracking {
            _ = model.isGenerating
        } onChange: {
            observedStart = true
        }

        model.toggleGeneration()
        XCTAssertTrue(model.isGenerating)
        XCTAssertTrue(observedStart, "isGenerating must be observable so SwiftUI updates the button")

        // Second click cancels the in-flight generation.
        model.toggleGeneration()
        XCTAssertFalse(model.isGenerating)

        // Starting a new generation immediately must not be cleared by the cancelled task's defer.
        model.toggleGeneration()
        XCTAssertTrue(model.isGenerating)
        try await waitUntil { !model.isGenerating && model.summary == "feat: commit 2" }
        XCTAssertEqual(model.generationNote, "Generated 2")
    }

    private func waitUntil(timeout: TimeInterval = 3.0, condition: @escaping @MainActor () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        XCTFail("Timed out waiting for condition")
    }
}

final class GraphCLIParserTests: XCTestCase {
    private let fakeFS: (String) -> (exists: Bool, isDir: Bool) = { path in
        switch path {
        case "/work/repo", "/work/other", "/tmp/demo":
            return (true, true)
        case "/work/repo/file.txt":
            return (true, false)
        default:
            return (false, false)
        }
    }

    func testParsesQuickCommitAndAliases() {
        XCTAssertEqual(
            GraphCLIParser.parse(arguments: ["quick"], currentDirectory: "/work/repo", fileExists: fakeFS),
            .success(.quickCommit(path: URL(fileURLWithPath: "/work/repo")))
        )
        XCTAssertEqual(
            GraphCLIParser.parse(arguments: ["commit", "../other"], currentDirectory: "/work/repo", fileExists: fakeFS),
            .success(.quickCommit(path: URL(fileURLWithPath: "/work/other")))
        )
        XCTAssertEqual(
            GraphCLIParser.parse(arguments: ["qc", "/tmp/demo"], currentDirectory: "/work/repo", fileExists: fakeFS),
            .success(.quickCommit(path: URL(fileURLWithPath: "/tmp/demo")))
        )
    }

    func testParsesOpenHelpVersionAndErrors() {
        XCTAssertEqual(
            GraphCLIParser.parse(arguments: [], currentDirectory: "/work/repo", fileExists: fakeFS),
            .success(.openRepo(path: URL(fileURLWithPath: "/work/repo")))
        )
        XCTAssertEqual(
            GraphCLIParser.parse(arguments: ["open", "/tmp/demo"], currentDirectory: "/work/repo", fileExists: fakeFS),
            .success(.openRepo(path: URL(fileURLWithPath: "/tmp/demo")))
        )
        XCTAssertEqual(
            GraphCLIParser.parse(arguments: ["--help"], currentDirectory: "/work/repo", fileExists: fakeFS),
            .success(.help)
        )
        XCTAssertEqual(
            GraphCLIParser.parse(arguments: ["-v"], currentDirectory: "/work/repo", fileExists: fakeFS),
            .success(.version)
        )
        XCTAssertEqual(
            GraphCLIParser.parse(arguments: ["quick", "file.txt"], currentDirectory: "/work/repo", fileExists: fakeFS),
            .failure(.notADirectory("/work/repo/file.txt"))
        )
        XCTAssertEqual(
            GraphCLIParser.parse(arguments: ["quick", "/nope"], currentDirectory: "/work/repo", fileExists: fakeFS),
            .failure(.pathNotFound("/nope"))
        )
        XCTAssertEqual(
            GraphCLIParser.parse(arguments: ["--bogus"], currentDirectory: "/work/repo", fileExists: fakeFS),
            .failure(.unknownCommand("--bogus"))
        )
    }
}

final class CLIInstallerTests: XCTestCase {
    func testInstallUpdateAndUninstallSymlink() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("graph-cli-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let binA = root.appendingPathComponent("GraphA.app/Contents/SharedSupport/graph")
        let binB = root.appendingPathComponent("GraphB.app/Contents/SharedSupport/graph")
        for bin in [binA, binB] {
            try FileManager.default.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "#!/bin/sh\n".write(to: bin, atomically: true, encoding: .utf8)
        }

        let linkPath = root.appendingPathComponent("bin/graph").path
        let installerA = CLIInstaller(bundledBinaryURL: binA, searchPaths: [linkPath])
        let installerB = CLIInstaller(bundledBinaryURL: binB, searchPaths: [linkPath])

        XCTAssertEqual(installerA.status(), .notInstalled)

        let installedPath = try installerA.install()
        XCTAssertEqual(installedPath, linkPath)
        XCTAssertEqual(installerA.status(), .installed(path: linkPath))

        // Another app bundle sees the symlink pointing elsewhere, then updates it cleanly.
        if case .installedElsewhere(let path, _) = installerB.status() {
            XCTAssertEqual(path, linkPath)
        } else {
            XCTFail("Expected installedElsewhere status")
        }
        _ = try installerB.install()
        XCTAssertEqual(installerB.status(), .installed(path: linkPath))

        try installerB.uninstall()
        XCTAssertEqual(installerB.status(), .notInstalled)
    }

    func testRefusesToOverwriteRegularFile() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("graph-cli-reg-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let bin = root.appendingPathComponent("graph-bin")
        let existing = root.appendingPathComponent("existing-graph")
        try "bin".write(to: bin, atomically: true, encoding: .utf8)
        try "user file".write(to: existing, atomically: true, encoding: .utf8)

        let installer = CLIInstaller(bundledBinaryURL: bin, searchPaths: [existing.path])
        XCTAssertEqual(installer.status(), .installedElsewhere(path: existing.path, pointsTo: nil))
        XCTAssertThrowsError(try installer.install())
    }
}

final class QuickCommitAIReviewParserTests: XCTestCase {
    func testParsesFencedJSONWithSummaryGroupsDedupAndLeftovers() {
        let raw = """
        \u{1B}[0m```json
        {
          "summary": "Adds a CLI helper and fixes floating panel corners.",
          "commitMessage": "feat: add CLI and fix panel corners",
          "groups": [
            {
              "title": "CLI helper",
              "paths": ["./GraphCLI/main.swift", "nonexistent.swift"],
              "commitMessage": "feat(cli): add graph CLI helper"
            },
            {
              "title": "Panel corners",
              "paths": ["b/Panel.swift", "GraphCLI/main.swift"],
              "commitMessage": "fix(ui): clip panel corners cleanly"
            }
          ]
        }
        ```
        """
        let valid = ["GraphCLI/main.swift", "Panel.swift", "README.md"]
        let parsed = QuickCommitAIReviewParser.parse(
            rawStdout: raw,
            provider: .claude,
            validPaths: valid,
            includeBody: true,
            source: .unstaged,
            truncated: false,
            note: "Generated from 3 selected files"
        )

        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.summary, "Adds a CLI helper and fixes floating panel corners.")
        XCTAssertEqual(parsed?.commitMessage, "feat: add CLI and fix panel corners")
        XCTAssertEqual(parsed?.groups.count, 3)
        XCTAssertEqual(parsed?.groups[0].paths, ["GraphCLI/main.swift"])
        XCTAssertEqual(parsed?.groups[1].paths, ["Panel.swift"])
        XCTAssertEqual(parsed?.groups[2].title, "Other changes")
        XCTAssertEqual(parsed?.groups[2].paths, ["README.md"])
    }

    func testDropsSingleGroupAndFallsBackForPlainText() {
        let singleGroupJSON = """
        {"summary":"Small tweak.","commitMessage":"chore: tweak","groups":[{"title":"All","paths":["a.swift","b.swift"],"commitMessage":"chore: tweak"}]}
        """
        let single = QuickCommitAIReviewParser.parse(
            rawStdout: singleGroupJSON,
            provider: .claude,
            validPaths: ["a.swift", "b.swift"],
            includeBody: false,
            source: .unstaged,
            truncated: false,
            note: "note"
        )
        XCTAssertEqual(single?.summary, "Small tweak.")
        XCTAssertEqual(single?.groups, [])

        let plain = QuickCommitAIReviewParser.parse(
            rawStdout: "Here is the commit message:\n\nfix: handle nil case",
            provider: .claude,
            validPaths: ["a.swift"],
            includeBody: false,
            source: .unstaged,
            truncated: false,
            note: "note"
        )
        XCTAssertNil(plain?.summary)
        XCTAssertEqual(plain?.commitMessage, "fix: handle nil case")
        XCTAssertEqual(plain?.groups, [])
    }
}

final class FileGroupingTests: XCTestCase {
    func testFolderAndStatusGrouping() {
        let files = [
            FileChange(path: "Graph/Features/QuickCommit/A.swift", oldPath: nil, status: .modified, staged: false),
            FileChange(path: "Graph/Features/QuickCommit/B.swift", oldPath: nil, status: .untracked, staged: false),
            FileChange(path: "GraphTests/QuickCommitTests.swift", oldPath: nil, status: .modified, staged: false),
            FileChange(path: "project.yml", oldPath: nil, status: .modified, staged: false)
        ]

        let folders = FileGrouping.folderGroups(for: files)
        XCTAssertEqual(folders.map(\.label), ["Graph/Features", "GraphTests", "Root"])
        XCTAssertEqual(folders[0].count, 2)

        let statuses = FileGrouping.statusGroups(for: files)
        XCTAssertEqual(statuses.map(\.label), ["Modified", "New & Untracked"])
        XCTAssertEqual(statuses[0].count, 3)
        XCTAssertEqual(statuses[1].count, 1)
    }

    func testSingleFolderReturnsEmpty() {
        let files = [
            FileChange(path: "Sources/A.swift", oldPath: nil, status: .modified, staged: false),
            FileChange(path: "Sources/B.swift", oldPath: nil, status: .modified, staged: false)
        ]
        XCTAssertTrue(FileGrouping.folderGroups(for: files).isEmpty)
        XCTAssertTrue(FileGrouping.statusGroups(for: files).isEmpty)
    }
}
