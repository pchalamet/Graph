import XCTest
import SwiftUI
import AppKit
@testable import Graph

/// Opt-in measurements on a reproducible local fixture, not production performance guarantees.
@MainActor
final class InspectionPerformanceTests: XCTestCase {
    private func requireProbe() throws {
        guard ProcessInfo.processInfo.environment["GRAPH_INSPECTION_PERF"] == "1" else {
            throw XCTSkip("Set TEST_RUNNER_GRAPH_INSPECTION_PERF=1 for inspection performance probes")
        }
    }

    func testThousandChangedFiles() async throws {
        try requireProbe()
        let t = try await TempRepo(initialFiles: ["base.txt": "base\n"])
        try await t.repo.createBranch("feature")
        for index in 0..<1_000 { try t.write("files/\(index).txt", "incoming \(index)\n") }
        try await t.commitAll("Add thousand files")
        try await t.repo.checkout("main")
        try t.write("current.txt", "current\n"); try await t.commitAll("Diverge")
        var times: [Double] = []
        for _ in 0..<4 {
            let start = CFAbsoluteTimeGetCurrent()
            let preview = try await t.repo.mergePreview(source: "feature")
            times.append((CFAbsoluteTimeGetCurrent() - start) * 1_000)
            XCTAssertEqual(preview.files.count, 1_000)
            XCTAssertFalse(preview.result.hasConflicts)
        }
        print("INSPECTION preview1000 milliseconds=\(times)")
    }

    func testTwentyThousandRowsStayVirtualizedWhileScrolling() async throws {
        try requireProbe()
        let document = InspectionDocument(titles: ["OURS", "RESULT", "THEIRS"], rows: (0..<20_000).map { row in
            let cells = (0..<3).map { _ in InspectionCodeCell(number: row + 1, text: "let value = \(row)", kind: .unchanged) }
            return InspectionCodeRow(cells: cells, startsChange: false)
        }, notice: nil)
        let host = NSHostingView(rootView: SnapshotCodeView(document: document))
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1_180, height: 720),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.animationBehavior = .none
        window.contentView = host; window.orderBack(nil)
        defer { window.close() }
        for _ in 0..<3 {
            await Task.yield()
            host.layoutSubtreeIfNeeded(); host.displayIfNeeded()
        }
        let table = try XCTUnwrap(descendants(InspectionTableView.self, in: host).first)
        let scroll = try XCTUnwrap(table.enclosingScrollView)
        XCTAssertEqual(table.numberOfRows, 20_000)
        var times: [Double] = []
        for frame in 0..<180 {
            let start = CFAbsoluteTimeGetCurrent()
            scroll.contentView.scroll(to: CGPoint(x: 0, y: CGFloat(frame * 90)))
            scroll.reflectScrolledClipView(scroll.contentView)
            host.layoutSubtreeIfNeeded(); window.displayIfNeeded(); CATransaction.flush()
            times.append((CFAbsoluteTimeGetCurrent() - start) * 1_000)
        }
        let live = descendants(SnapshotCodeCellView.self, in: table).count
        XCTAssertLessThan(live, 1_000, "Recycled cell count must follow the viewport, not the document")
        times.sort()
        print("INSPECTION render20000 liveCells=\(live) frames=\(times.count) p50ms=\(times[times.count / 2]) p95ms=\(times[Int(Double(times.count) * 0.95)]) maxms=\(times.last!)")
    }

    private func descendants<T: NSView>(_ type: T.Type, in view: NSView) -> [T] {
        let matching = (view as? T).map { [$0] } ?? []
        return matching + view.subviews.flatMap { descendants(type, in: $0) }
    }
}
