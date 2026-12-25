import AppKit
import SwiftUI

struct SnapshotFileListItem: Equatable {
    let path: GitPath
    let status: FileStatusCode
    let conflicted: Bool
}

/// File selection uses raw path identity and recycled AppKit cells.
struct SnapshotFileListView: NSViewRepresentable {
    let items: [SnapshotFileListItem]
    let selection: GitPath?
    let onSelect: (GitPath?) -> Void
    @Environment(\.appearance) private var appearance

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.contentInsets = NSEdgeInsets(top: Spacing.xs, left: 0, bottom: Spacing.xs, right: 0)
        let table = NSTableView()
        table.style = .plain
        table.headerView = nil
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.rowHeight = Sizing.inspectionFileRowHeight + Spacing.xxs
        table.allowsEmptySelection = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.autoresizingMask = [.width]
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("file"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.setAccessibilityLabel("Changed files")
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? NSTableView else { return }
        let coordinator = context.coordinator
        let changed = coordinator.items != items || coordinator.appearance != appearance
        coordinator.items = items
        coordinator.onSelect = onSelect
        coordinator.appearance = appearance
        coordinator.updating = true
        defer { coordinator.updating = false }
        if changed { table.reloadData() }
        if let selection, let row = items.firstIndex(where: { $0.path == selection }) {
            if table.selectedRow != row { table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        } else if table.selectedRow >= 0 { table.deselectAll(nil) }
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var items: [SnapshotFileListItem] = []
        var onSelect: ((GitPath?) -> Void)?
        var appearance = AppearanceSnapshot.default
        var updating = false
        func numberOfRows(in tableView: NSTableView) -> Int { items.count }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            SnapshotFileRowView()
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard items.indices.contains(row) else { return nil }
            let id = NSUserInterfaceItemIdentifier("SnapshotFileCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? SnapshotFileCellView) ?? SnapshotFileCellView()
            cell.identifier = id
            cell.configure(items[row], appearance: appearance)
            return cell
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !updating, let table = notification.object as? NSTableView else { return }
            onSelect?(items.indices.contains(table.selectedRow) ? items[table.selectedRow].path : nil)
        }
    }
}

private final class SnapshotFileRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let pill = bounds.insetBy(dx: Spacing.m, dy: Spacing.xxs)
        let path = NSBezierPath(roundedRect: pill, xRadius: Radius.control, yRadius: Radius.control)
        let color = isEmphasized
            ? NSColor.controlAccentColor.withAlphaComponent(0.18)
            : NSColor.secondaryLabelColor.withAlphaComponent(0.14)
        color.setFill()
        path.fill()
    }
}

private final class SnapshotFileCellView: NSTableCellView {
    private var item: SnapshotFileListItem?
    private var codeAppearance = AppearanceSnapshot.default
    override var isFlipped: Bool { true }

    private static let conflictBadgeFont: NSFont = {
        let base = NSFont.systemFont(ofSize: AppFont.micro.size, weight: .bold)
        return base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: base.pointSize) } ?? base
    }()

    func configure(_ item: SnapshotFileListItem, appearance: AppearanceSnapshot) {
        self.item = item
        codeAppearance = appearance
        toolTip = item.path.display
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("\(item.path.display), \(item.conflicted ? "Conflict" : item.status.label)")
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let item, let context = NSGraphicsContext.current?.cgContext else { return }

        let badgeOrigin = CGPoint(x: Spacing.xl + Spacing.xxs, y: (bounds.height - FileStatusBadge.side) / 2)
        if item.conflicted {
            let rect = CGRect(origin: badgeOrigin, size: CGSize(width: FileStatusBadge.side, height: FileStatusBadge.side))
            context.setFillColor(Palette.conflictNS.cgColor)
            context.addPath(CGPath(roundedRect: rect, cornerWidth: Radius.badge, cornerHeight: Radius.badge, transform: nil))
            context.fillPath()
            let glyph = CanvasText.line("!", font: Self.conflictBadgeFont, color: NSColor.black.withAlphaComponent(0.8))
            CanvasText.draw(glyph, x: rect.midX - CanvasText.width(glyph) / 2,
                            baseline: CanvasText.baseline(Self.conflictBadgeFont, top: rect.minY, height: rect.height), in: context)
        } else {
            FileStatusBadge.draw(item.status, at: badgeOrigin, in: context)
        }

        let textX = badgeOrigin.x + FileStatusBadge.side + Spacing.m
        let textWidth = max(0, bounds.width - textX - Spacing.xl)
        let display = item.path.display as NSString
        let parent = display.deletingLastPathComponent
        let title = parent.isEmpty ? item.path.display : display.lastPathComponent
        let font = NSFont.systemFont(ofSize: codeAppearance.scaledSize(for: .row), weight: .medium)
        let titleLine = CanvasText.truncated(title, font: font, color: .labelColor, width: textWidth, type: .middle)

        if parent.isEmpty {
            CanvasText.draw(titleLine, x: textX, baseline: CanvasText.baseline(font, top: 0, height: bounds.height), in: context)
        } else {
            let small = NSFont.systemFont(ofSize: codeAppearance.scaledSize(for: .micro))
            let parentLine = CanvasText.truncated(parent, font: small, color: .secondaryLabelColor, width: textWidth, type: .middle)
            let topBaseline = CanvasText.baseline(font, top: Spacing.xs, height: bounds.height / 2 - Spacing.xxs)
            let bottomBaseline = CanvasText.baseline(small, top: bounds.height / 2, height: bounds.height / 2 - Spacing.xs)
            CanvasText.draw(titleLine, x: textX, baseline: topBaseline, in: context)
            CanvasText.draw(parentLine, x: textX, baseline: bottomBaseline, in: context)
        }
    }
}
