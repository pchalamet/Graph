import XCTest
import SwiftUI
import AppKit
@testable import Graph

/// Main-thread cost of the Changes screen: the staged / unstaged file list and a fully expanded diff.
/// Set `TEST_RUNNER_GRAPH_UI_PERF=1` to run.
@MainActor
final class ChangesPerfTests: XCTestCase {
    private func ms(_ since: CFAbsoluteTime) -> Double { (CFAbsoluteTimeGetCurrent() - since) * 1000 }

    private func requirePerfRun() throws {
        guard ProcessInfo.processInfo.environment["GRAPH_UI_PERF"] != nil else {
            throw XCTSkip("Set TEST_RUNNER_GRAPH_UI_PERF=1 to run the UI performance probes")
        }
    }

    private func host<V: View>(_ view: V, size: CGSize = CGSize(width: 1500, height: 900)) -> (NSWindow, NSHostingView<V>) {
        let hv = NSHostingView(rootView: view)
        let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.animationBehavior = .none
        w.contentView = hv
        w.orderBack(nil)
        return (w, hv)
    }

    /// With GRAPH_UI_SAMPLE=<dir>: profiles this process for a few seconds and returns how many times the next
    /// loop should repeat so there is something to see.
    private func profile(_ name: String) -> Int {
        guard let dir = ProcessInfo.processInfo.environment["GRAPH_UI_SAMPLE"] else { return 1 }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        p.arguments = ["\(ProcessInfo.processInfo.processIdentifier)", "3", "-file", "\(dir)/\(name).sample.txt"]
        try? p.run()
        return 6
    }

    private func settle(_ hv: NSView, passes: Int = 3) async {
        for _ in 0..<passes {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.002))
            await Task.yield()
            hv.layoutSubtreeIfNeeded()
            hv.displayIfNeeded()
        }
    }

    private func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        var out: [T] = []
        if let v = view as? T { out.append(v) }
        for sub in view.subviews { out += descendants(type, in: sub) }
        return out
    }

    private func viewCount(_ view: NSView) -> Int { descendants(NSView.self, in: view).count }

    private func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
    }

    private func stat(_ a: [Double]) -> String {
        guard !a.isEmpty else { return "n/a" }
        let s = a.sorted()
        return String(format: "median %.1f p95 %.1f max %.1f total %.0f", s[s.count / 2],
                      s[min(s.count - 1, Int(Double(s.count) * 0.95))], s.last ?? 0, a.reduce(0, +))
    }

    private func snapshot(_ hv: NSView, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["GRAPH_UI_SNAPSHOT"],
              let rep = hv.bitmapImageRepForCachingDisplay(in: hv.bounds) else { return }
        hv.cacheDisplay(in: hv.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }

    /// Scrolls like a trackpad: `step` points per frame, timing layout + display + commit of each frame.
    private func smoothScroll(_ sv: NSScrollView, in hv: NSView, step: CGFloat, frames: Int) -> [Double] {
        var times: [Double] = []
        let clip = sv.contentView
        let maxY = max(0, (sv.documentView?.frame.height ?? 0) - clip.bounds.height)
        var y = clip.bounds.origin.y
        var direction: CGFloat = 1
        for _ in 0..<frames {
            if y + step * direction > maxY || y + step * direction < 0 { direction = -direction }
            y += step * direction
            let t = CFAbsoluteTimeGetCurrent()
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
            sv.reflectScrolledClipView(clip)
            hv.window?.layoutIfNeeded()
            hv.window?.displayIfNeeded()
            CATransaction.flush()
            times.append(ms(t))
        }
        return times
    }

    private func frameStat(_ a: [Double]) -> String {
        let s = a.sorted()
        return String(format: "median %.2f p95 %.2f p99 %.2f max %.1f  >8.3ms %d  >16.7ms %d of %d", s[s.count / 2],
                      s[Int(Double(s.count) * 0.95)], s[Int(Double(s.count) * 0.99)], s.last ?? 0,
                      a.filter { $0 > 8.3 }.count, a.filter { $0 > 16.7 }.count, a.count)
    }

    /// Scrolls `sv` from top to bottom in `steps`, timing each step.
    private func scrollThrough(_ sv: NSScrollView, in hv: NSView, steps: Int) async -> [Double] {
        var times: [Double] = []
        for step in 1...steps {
            let height = sv.documentView?.frame.height ?? 0
            let y = max(0, height - sv.contentView.bounds.height) * CGFloat(step) / CGFloat(steps)
            let t = CFAbsoluteTimeGetCurrent()
            sv.contentView.scroll(to: NSPoint(x: 0, y: y))
            sv.reflectScrolledClipView(sv.contentView)
            await settle(hv, passes: 1)
            times.append(ms(t))
        }
        return times
    }

    private func runList(label: String, untracked: Int, staged: Int) async throws {
        try requirePerfRun()
        let r = try await TempRepo(initialFiles: ["seed.txt": "seed\n"])
        for i in 0..<staged { try r.write("staged/group\(i % 20)/File\(i).swift", "let a\(i) = \(i)\n") }
        try await r.g("add", "-A")
        for i in 0..<untracked { try r.write("work/group\(i % 40)/Component\(i).swift", "let b\(i) = \(i)\n") }

        let store = RepositoryStore(repo: r.repo)
        await store.reload()
        store.sidebarSelection = .changes
        let total = store.status.staged.count + store.status.unstaged.count
        XCTAssertEqual(total, untracked + staged)

        let before = footprintMB()
        var t = CFAbsoluteTimeGetCurrent()
        let (w, hv) = host(ChangesView(store: store))
        defer { w.close() }
        w.appearance = NSAppearance(named: .darkAqua)
        await settle(hv, passes: 6)
        let mount = ms(t)
        try await Task.sleep(nanoseconds: 500_000_000)
        await settle(hv, passes: 6)
        snapshot(hv, "changes-list-\(label)")

        guard let table = descendants(NSTableView.self, in: hv).max(by: { $0.numberOfRows < $1.numberOfRows }),
              let sv = table.enclosingScrollView else { return XCTFail("no list table") }
        let viewsBefore = viewCount(sv)
        let scroll = await scrollThrough(sv, in: hv, steps: 60)
        let viewsAfter = viewCount(sv)
        sv.contentView.scroll(to: .zero)
        sv.reflectScrolledClipView(sv.contentView)
        await settle(hv)
        for step: CGFloat in [8, 30, 90] {
            let n = profile("list-\(label)-smooth\(Int(step))")
            print("PERF list[\(label)] smooth\(Int(step))pt \(frameStat(smoothScroll(sv, in: hv, step: step, frames: 400 * n)))")
        }
        sv.contentView.scroll(to: .zero)
        sv.reflectScrolledClipView(sv.contentView)
        await settle(hv)

        var select: [Double] = []
        for i in 0..<20 {
            t = CFAbsoluteTimeGetCurrent()
            table.selectRowIndexes(IndexSet(integer: 2 + i), byExtendingSelection: false)
            await settle(hv, passes: 2)
            select.append(ms(t))
        }

        var selectMany: [Double] = []
        for i in 0..<3 {
            t = CFAbsoluteTimeGetCurrent()
            table.selectRowIndexes(IndexSet(integersIn: 2..<(1_002 + i)), byExtendingSelection: false)
            await settle(hv, passes: 3)
            selectMany.append(ms(t))
        }
        table.selectRowIndexes(IndexSet(integer: 2), byExtendingSelection: false)
        await settle(hv)

        var status: [Double] = []
        for i in 0..<10 {
            t = CFAbsoluteTimeGetCurrent()
            var next = store.status
            next.unstaged[i].additions += 1
            store.status = next
            await settle(hv, passes: 2)
            status.append(ms(t))
        }

        var resize: [Double] = []
        for k in 0..<30 {
            t = CFAbsoluteTimeGetCurrent()
            w.setContentSize(CGSize(width: 1500 - Double(k % 15) * 16, height: 900))
            await settle(hv, passes: 1)
            resize.append(ms(t))
        }

        print("PERF list[\(label)] files=\(total) mount \(String(format: "%.0f", mount))ms views(before=\(viewsBefore), afterScroll=\(viewsAfter)) footprint +\(String(format: "%.0f", footprintMB() - before))MB")
        print("PERF list[\(label)] scroll60 \(stat(scroll))")
        print("PERF list[\(label)] select+render \(stat(select))")
        print("PERF list[\(label)] select1000+render \(stat(selectMany))")
        print("PERF list[\(label)] status+render \(stat(status))")
        print("PERF list[\(label)] resize+render \(stat(resize))")
    }

    func testChangesListMedium() async throws { try await runList(label: "medium", untracked: 600, staged: 100) }
    func testChangesListLarge() async throws { try await runList(label: "large", untracked: 5000, staged: 500) }

    private func runExpandedDiff(label: String, lines: Int, changes: Int, mode: DiffViewMode, wrap: Bool) async throws {
        try requirePerfRun()
        var base: [String] = []
        for i in 0..<lines { base.append("export function fn\(i)(a: number, b: string): number { return a + b.length + \(i) } // note \(i)") }
        let r = try await TempRepo(initialFiles: ["big.ts": base.joined(separator: "\n") + "\n"])
        var mod = base
        let step = max(1, lines / changes)
        var i = 3
        while i < lines { mod[i] = "export function fn\(i)(a: number, b: string): number { return a * b.length - \(i) } // changed"; i += step }
        try r.write("big.ts", mod.joined(separator: "\n") + "\n")

        let model = DiffViewModel(repo: r.repo, source: .workingTree(path: "big.ts"))
        model.hunkEditing = ProcessInfo.processInfo.environment["GRAPH_PERF_NOHUNK"] == nil
        model.mode = mode
        model.wrapLines = wrap
        let (w, hv) = host(DiffBody(model: model, embedded: true), size: CGSize(width: 1200, height: 900))
        defer { w.close() }
        w.appearance = NSAppearance(named: .darkAqua)
        let end = Date().addingTimeInterval(30)
        await settle(hv)
        while model.document == nil || model.isLoading, Date() < end {
            try await Task.sleep(nanoseconds: 20_000_000)
            await settle(hv, passes: 1)
        }
        await settle(hv, passes: 6)
        try await Task.sleep(nanoseconds: 500_000_000)
        await settle(hv, passes: 3)
        snapshot(hv, "diff-\(label)")

        let before = footprintMB()
        var t = CFAbsoluteTimeGetCurrent()
        model.expandAll()
        await settle(hv, passes: 4)
        let expand = ms(t)

        guard let sv = descendants(NSScrollView.self, in: hv)
            .max(by: { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }) else { return XCTFail("no scroll view") }
        let viewsBefore = viewCount(sv)
        let scroll = await scrollThrough(sv, in: hv, steps: 120)
        let viewsAfter = viewCount(sv)
        let height = sv.documentView?.frame.height ?? 0
        for step: CGFloat in [8, 30, 90] {
            let n = profile("\(label)-smooth\(Int(step))")
            print("PERF xdiff[\(label)] smooth\(Int(step))pt \(frameStat(smoothScroll(sv, in: hv, step: step, frames: 400 * n)))")
        }

        var hscroll: [Double] = []
        for k in 0..<(30 * profile("\(label)-hscroll")) {
            t = CFAbsoluteTimeGetCurrent()
            model.horizontalOffset = CGFloat((k % 30) * 12)
            await settle(hv, passes: 1)
            hscroll.append(ms(t))
        }

        var resize: [Double] = []
        for k in 0..<(30 * profile("\(label)-resize")) {
            t = CFAbsoluteTimeGetCurrent()
            w.setContentSize(CGSize(width: 1200 - Double(k % 15) * 16, height: 900))
            await settle(hv, passes: 1)
            resize.append(ms(t))
        }

        var nav: [Double] = []
        for k in 0..<15 {
            t = CFAbsoluteTimeGetCurrent()
            model.go(to: (k * 11) % max(1, model.changeCount))
            await settle(hv, passes: 2)
            nav.append(ms(t))
        }

        print("PERF xdiff[\(label)] lines=\(lines) expandAll \(String(format: "%.0f", expand))ms contentH=\(Int(height)) views(before=\(viewsBefore), afterScroll=\(viewsAfter)) footprint +\(String(format: "%.0f", footprintMB() - before))MB")
        print("PERF xdiff[\(label)] scroll120 \(stat(scroll))")
        print("PERF xdiff[\(label)] hscroll \(stat(hscroll))")
        print("PERF xdiff[\(label)] resize \(stat(resize))")
        print("PERF xdiff[\(label)] goto \(stat(nav))")
    }

    func testExpandedDiffSideBySide() async throws { try await runExpandedDiff(label: "sbs", lines: 15_000, changes: 150, mode: .sideBySide, wrap: false) }
    func testExpandedDiffUnified() async throws { try await runExpandedDiff(label: "unified", lines: 15_000, changes: 150, mode: .unified, wrap: false) }
    func testExpandedDiffWrapped() async throws { try await runExpandedDiff(label: "wrap", lines: 4_000, changes: 80, mode: .sideBySide, wrap: true) }
}

extension ChangesPerfTests {
    private var viewerPaths: [String] {
        ["docs/DESIGN_SYSTEM.md", "Graph/App/RepositoryCommands.swift",
         "docs/ARCHITECTURE.md", "Graph/Features/History/CommitGraphTableView.swift"]
    }

    private func viewerFiles() throws -> [String: String] {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var files: [String: String] = [:]
        for path in viewerPaths {
            files[path] = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        }
        return files
    }

    /// Time to the first display pass with the requested text. Report the first visit
    /// separately from the next three, which may reuse parsed or rendered content.
    private func measureViewer(_ hv: NSView, label: String, changed: Bool, open: (String) -> Void) async throws {
        var timings: [String: [Double]] = [:]
        for _ in 0..<4 {
            for path in viewerPaths {
                let marker = (changed ? "// changed " : "// ") + path
                let start = CFAbsoluteTimeGetCurrent()
                open(path)
                while true {
                    await settle(hv, passes: 1)
                    if let table = descendants(DiffNSTableView.self, in: hv).first,
                       table.coordinator?.snapshot.layout.rows.first?.right?.text == marker {
                        break
                    }
                    if ms(start) > 4000 { return XCTFail("No preview for \(path)") }
                    try await Task.sleep(for: .milliseconds(1))
                }
                timings[path, default: []].append(ms(start))
                if changed { try await Task.sleep(for: .milliseconds(100)) }
            }
        }
        for path in viewerPaths {
            let samples = try XCTUnwrap(timings[path])
            print("VIEWER \(label) \(path) first \(Int(samples[0])) ms revisits \(stat(Array(samples.dropFirst())))")
        }
    }

    func testChangedFilesLatency() async throws {
        try requirePerfRun()
        let files = try viewerFiles()
        let temp = try await TempRepo(initialFiles: files)
        for (path, text) in files { try temp.write(path, "// changed \(path)\n" + text) }
        for i in 0..<1000 { try temp.write("extra/file\(i).txt", "added\n") }
        try await temp.commitAll("edit files")
        let store = RepositoryStore(repo: temp.repo)
        await store.reload()
        let sha = try XCTUnwrap(store.headSHA)
        store.selectedCommitID = sha
        store.showCommitInspector = true
        _ = try await store.loadCommitFiles(for: sha)
        let commit = try XCTUnwrap(store.selectedCommit)
        let (window, hv) = host(HStack {
            CommitGraphView(store: store)
            CommitDetailView(store: store, commit: commit).frame(width: 350)
        })
        defer { window.close() }
        await settle(hv)
        let browser = CommitBrowser(store: store)
        try await measureViewer(hv, label: "changed", changed: true) { path in
            browser.preview(sha, path, showFile: false)
        }
    }

    func testFileViewerLatency() async throws {
        try requirePerfRun()
        var files = ["start.txt": "ready"]
        for (path, text) in try viewerFiles() { files[path] = "// \(path)\n" + text }
        let temp = try await TempRepo(initialFiles: files)
        let sha = try await temp.g("rev-parse", "HEAD").trimmingCharacters(in: .whitespacesAndNewlines)
        let suite = "GraphTests.viewer.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        for highlight in [true, false] {
            defaults.set(highlight, forKey: SyntaxSettings.enabledKey)
            func view(_ path: String) -> some View {
                SnapshotView(repo: temp.repo, sha: sha, path: path).defaultAppStorage(defaults)
            }
            let (window, hv) = host(view("start.txt"))
            defer { window.close() }
            await settle(hv)
            try await measureViewer(hv, label: "highlight=\(highlight)", changed: false) { path in
                hv.rootView = view(path)
            }
        }
    }
}
