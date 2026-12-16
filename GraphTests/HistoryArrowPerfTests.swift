import XCTest
import SwiftUI
import AppKit
@testable import Graph

/// Main-thread cost of holding ↓/↑ in the commit graph: every key press runs the real `GraphTableView.keyDown`, then
/// the run loop, layout, display and the CoreAnimation commit are driven the way a display link frame would.
/// Hosts the full `RepositoryContentView` (split view, toolbar, inspector), not just the table.
/// Set `TEST_RUNNER_GRAPH_UI_PERF=1` to run. `GRAPH_ARROW_PRESSES` overrides the press count.
@MainActor
final class HistoryArrowPerfTests: XCTestCase {
    private func ms(_ since: CFAbsoluteTime) -> Double { (CFAbsoluteTimeGetCurrent() - since) * 1000 }

    private func requirePerfRun() throws {
        guard ProcessInfo.processInfo.environment["GRAPH_UI_PERF"] != nil else {
            throw XCTSkip("Set TEST_RUNNER_GRAPH_UI_PERF=1 to run the UI performance probes")
        }
    }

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

    private func childProcessCount() -> Int {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        p.arguments = ["-P", "\(ProcessInfo.processInfo.processIdentifier)"]
        let pipe = Pipe()
        p.standardOutput = pipe
        try? p.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").count
    }

    private func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        var out: [T] = []
        if let v = view as? T { out.append(v) }
        for sub in view.subviews { out += descendants(type, in: sub) }
        return out
    }

    private func stat(_ a: [Double]) -> String {
        let s = a.sorted()
        return String(format: "median %.2f p95 %.2f p99 %.2f max %.1f  >8.3ms %d  >16.7ms %d of %d", s[s.count / 2],
                      s[min(s.count - 1, Int(Double(s.count) * 0.95))], s[min(s.count - 1, Int(Double(s.count) * 0.99))],
                      s.last ?? 0, a.filter { $0 > 8.3 }.count, a.filter { $0 > 16.7 }.count, a.count)
    }

    /// A history of `commits` commits with a side branch merged back every 15 commits (one `git fast-import`).
    private func manyCommitRepo(commits: Int) async throws -> TempRepo {
        let r = try await TempRepo(initialFiles: [:])
        var s = ""
        var mark = 0
        var ts = 1_700_000_000
        func emit(_ ref: String, from: Int?, merge: Int? = nil, _ msg: String) -> Int {
            mark += 1; ts += 60
            s += "commit \(ref)\nmark :\(mark)\ncommitter Tester <tester@example.com> \(ts) +0000\ndata \(msg.utf8.count)\n\(msg)\n"
            if let from { s += "from :\(from)\n" }
            if let merge { s += "merge :\(merge)\n" }
            let body = "content \(mark)\n"
            s += "M 644 inline f\(mark % 40).txt\ndata \(body.utf8.count)\n\(body)\n"
            return mark
        }
        var head = emit("refs/heads/main", from: nil, "root")
        var made = 1
        var branch = 0
        while made < commits {
            if made % 15 == 0 {
                branch += 1
                var tip = head
                for k in 0..<3 { tip = emit("refs/heads/feature-\(branch)", from: tip, "feature \(branch).\(k): change something useful") }
                made += 3
                head = emit("refs/heads/main", from: head, merge: tip, "Merge feature-\(branch)")
            } else {
                head = emit("refs/heads/main", from: head, "commit \(made): update the renderer and fix the thing")
            }
            made += 1
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        p.arguments = ["-C", r.dir.path, "fast-import", "--quiet"]
        let pipe = Pipe()
        p.standardInput = pipe
        try p.run()
        pipe.fileHandleForWriting.write(s.data(using: .utf8)!)
        try pipe.fileHandleForWriting.close()
        p.waitUntilExit()
        try await r.g("reset", "-q", "--hard", "main")
        return r
    }

    private func arrowEvent(down: Bool, window: NSWindow) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: window.windowNumber, context: nil, characters: down ? "\u{F701}" : "\u{F700}",
            charactersIgnoringModifiers: down ? "\u{F701}" : "\u{F700}", isARepeat: true, keyCode: down ? 125 : 126)!
    }

    /// One frame: run-loop turn (SwiftUI transactions, `.task` bodies), layout, display, CA commit.
    private func frame(_ w: NSWindow, slack: TimeInterval = 0.0005) async {
        RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(slack))
        await Task.yield()
        w.layoutIfNeeded()
        w.displayIfNeeded()
        CATransaction.flush()
    }

    /// CPU time of the calling thread, in ms. With real gaps between key presses the wall clock includes idle time.
    private func threadCPUms() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1_000_000 }

    private func snapshot(_ view: NSView, _ name: String) {
        guard let dir = ProcessInfo.processInfo.environment["GRAPH_UI_SNAPSHOT"],
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/\(name).png"))
    }

    /// `intervalMS` > 0 spaces the presses like a held key (30 ms = fastest setting, 90 ms = default) and reports main
    /// thread CPU time per press plus how many times the store was updated during the hold.
    private func runArrows(inline: Bool, intervalMS: Double = 0) async throws {
        try requirePerfRun()
        let presses = Int(ProcessInfo.processInfo.environment["GRAPH_ARROW_PRESSES"] ?? "") ?? 400
        UserDefaults.standard.set((inline ? CommitInspectorStyle.bottomPanel : CommitInspectorStyle.rightPanel).rawValue,
                                  forKey: CommitInspectorStyle.storageKey)
        defer { UserDefaults.standard.removeObject(forKey: CommitInspectorStyle.storageKey) }

        let r = try await manyCommitRepo(commits: 2400)
        try await r.g("tag", "v1.0.0", "HEAD~3")
        try await r.g("update-ref", "refs/remotes/origin/main", "HEAD")
        let store = RepositoryStore(repo: r.repo)
        await store.reload()
        store.sidebarSelection = .history

        let defaults = UserDefaults(suiteName: "graph.perf.arrow.\(UUID().uuidString)")!
        let workspace = WorkspaceStore(defaults: defaults)
        let tab = RepositoryTab(content: .repository(url: r.dir, store: store, error: nil))
        workspace.adoptTabsForTesting([tab], active: tab.id)

        let hv = NSHostingView(rootView: RepositoryContentView(store: store, workspace: workspace))
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1500, height: 900),
                         styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.animationBehavior = .none
        w.contentView = hv
        w.orderBack(nil)
        defer { w.close() }
        for _ in 0..<40 { await frame(w) }
        try await Task.sleep(nanoseconds: 400_000_000)
        for _ in 0..<20 { await frame(w) }

        guard let table = descendants(GraphTableView.self, in: hv).first else { return XCTFail("no GraphTableView") }
        w.makeFirstResponder(table)
        store.selectedCommitID = store.history.rows.first?.id
        store.showCommitInspector = true
        for _ in 0..<20 { await frame(w) }

        let label = inline ? "bottomPanel" : "rightPanel"
        // Net movement of the burst: `presses` alternate in blocks of 150 down / 150 up.
        let rows = store.history.rows
        let startIndex = rows.firstIndex { $0.id == store.selectedCommitID } ?? 0
        var expectedIndex = startIndex
        for i in 0..<presses { expectedIndex = min(max(expectedIndex + ((i / 150) % 2 == 0 ? 1 : -1), 0), rows.count - 1) }
        let footBefore = footprintMB()
        let procBefore = childProcessCount()
        if intervalMS > 0 {
            // Idle baseline: the same gaps with no key press, to separate background churn from the cost of a press.
            var idle: [Double] = []
            for _ in 0..<30 {
                let cpu0 = threadCPUms()
                let end = Date().addingTimeInterval(intervalMS / 1000)
                repeat { RunLoop.main.run(mode: .default, before: end) } while Date() < end
                idle.append(threadCPUms() - cpu0)
            }
            print("PERF arrow[\(label)] idle baseline per \(Int(intervalMS))ms gap (no key): \(stat(idle))")
        }
        var times: [Double] = []
        var storeUpdates = 0
        var lastSeen = store.selectedCommitID
        for i in 0..<presses {
            let down = (i / 150) % 2 == 0
            let ev = arrowEvent(down: down, window: w)
            let t = CFAbsoluteTimeGetCurrent()
            let cpu0 = threadCPUms()
            table.keyDown(with: ev)
            if intervalMS > 0 {
                // Idle gap like a held key: just let the run loop work (timers, SwiftUI, display) until the next press.
                let end = Date().addingTimeInterval(intervalMS / 1000)
                repeat { RunLoop.main.run(mode: .default, before: end) } while Date() < end
                times.append(threadCPUms() - cpu0)
            } else {
                await frame(w)
                times.append(ms(t))
            }
            if store.selectedCommitID != lastSeen { storeUpdates += 1; lastSeen = store.selectedCommitID }
            if i == min(presses - 1, 20) { snapshot(hv, "arrow-\(label)-midskim") }
        }
        if intervalMS > 0 { print("PERF arrow[\(label)] cadence \(Int(intervalMS))ms: store updated \(storeUpdates) times during \(presses) held presses; main-thread CPU per press (ms) \(stat(times))") }
        // Releasing the key hands the selection to the store: one SwiftUI update that builds the inspector.
        let up = NSEvent.keyEvent(
            with: .keyUp, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: w.windowNumber, context: nil, characters: "\u{F701}", charactersIgnoringModifiers: "\u{F701}",
            isARepeat: false, keyCode: 125)!
        let tUp = CFAbsoluteTimeGetCurrent()
        table.keyUp(with: up)
        await frame(w, slack: 0.004)
        let releaseMS = ms(tUp) - 4
        var settleFrames: [Double] = []
        for _ in 0..<30 {
            let t = CFAbsoluteTimeGetCurrent()
            await frame(w, slack: 0.004)
            settleFrames.append(ms(t) - 4)
        }
        snapshot(hv, "arrow-\(label)-released")
        print("PERF arrow[\(label)] release frame \(String(format: "%.1f", releaseMS))ms, next frames max \(String(format: "%.1f", settleFrames.max() ?? 0))ms")
        let procPeak = childProcessCount()
        for _ in 0..<40 { await frame(w) }
        try await Task.sleep(nanoseconds: 800_000_000)
        for _ in 0..<20 { await frame(w) }
        print("PERF arrow[\(label)] presses=\(presses) \(stat(times))")
        print("PERF arrow[\(label)] footprint \(String(format: "%.1f", footBefore))MB -> \(String(format: "%.1f", footprintMB()))MB  children before=\(procBefore) at-end-of-burst=\(procPeak) after-settle=\(childProcessCount())")
        XCTAssertEqual(store.selectedCommitID, rows[expectedIndex].id, "the store must end on the commit the keys moved to")
        XCTAssertTrue(descendants(CommitGraphCellView.self, in: hv).contains { _ in true })
        print("PERF arrow[\(label)] selected=\(store.selectedCommitID?.prefix(8) ?? "nil") liveGraphTables=\(descendants(GraphTableView.self, in: hv).count) views=\(descendants(NSView.self, in: hv).count)")
    }

    /// What returning to the app costs the main thread: the window gives up and regains key status (SwiftUI re-resolves
    /// control state for the whole tree) and the licence refresh that runs on every activation lands.
    func testActivationCost() async throws {
        try requirePerfRun()
        let r = try await manyCommitRepo(commits: 2400)
        let store = RepositoryStore(repo: r.repo)
        await store.reload()
        store.sidebarSelection = .history
        store.selectedCommitID = store.history.rows.first?.id
        store.showCommitInspector = true
        let workspace = WorkspaceStore(defaults: UserDefaults(suiteName: "graph.perf.activation.\(UUID().uuidString)")!)
        let tab = RepositoryTab(content: .repository(url: r.dir, store: store, error: nil))
        workspace.adoptTabsForTesting([tab], active: tab.id)
        let hv = NSHostingView(rootView: RepositoryContentView(store: store, workspace: workspace))
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1500, height: 900),
                         styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        w.animationBehavior = .none
        w.contentView = hv
        let other = NSWindow(contentRect: NSRect(x: 1600, y: 0, width: 300, height: 300), styleMask: [.titled], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        w.makeKeyAndOrderFront(nil)
        other.orderFront(nil)
        defer { w.close(); other.close() }
        for _ in 0..<40 { await frame(w, slack: 0.004) }
        try await Task.sleep(nanoseconds: 500_000_000)

        var swapCosts: [Double] = []
        var keyStates: [Bool] = []
        for i in 0..<12 {
            let t = CFAbsoluteTimeGetCurrent()
            (i % 2 == 0 ? other : w).makeKeyAndOrderFront(nil)
            keyStates.append(w.isKeyWindow)
            var busy = 0.0
            for _ in 0..<12 {
                let t1 = CFAbsoluteTimeGetCurrent()
                await frame(w, slack: 0.004)
                busy += max(0, ms(t1) - 4)
            }
            swapCosts.append(busy + (ms(t) - ms(t)))
        }
        print("PERF activation w.isKeyWindow after each swap: \(keyStates)")
        print("PERF activation key-window swap: main-thread busy per swap \(stat(swapCosts))")

    }

    func testArrowSkimRightPanel() async throws { try await runArrows(inline: false) }
    func testArrowSkimRightPanelAt30ms() async throws { try await runArrows(inline: false, intervalMS: 30) }
    func testArrowSkimRightPanelAt90ms() async throws { try await runArrows(inline: false, intervalMS: 90) }
    func testArrowSkimInlineAt90ms() async throws { try await runArrows(inline: true, intervalMS: 90) }
    func testArrowSkimInline() async throws { try await runArrows(inline: true) }
}
