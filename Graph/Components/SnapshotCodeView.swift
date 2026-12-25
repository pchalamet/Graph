import AppKit
import SwiftUI

/// Read-only Git inspection rendering, shared by merge preview and merge/patch review.
struct SnapshotCodeView: NSViewRepresentable {
    let document: InspectionDocument
    var wrap = false
    var query = ""
    var scrollRow: Int?
    var scrollToken = 0
    @Environment(\.appearance) private var appearance
    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        let table = InspectionTableView()
        table.style = .plain
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.gridStyleMask = [.solidVerticalGridLineMask]
        table.gridColor = NSColor.separatorColor.withAlphaComponent(0.28)
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.autoresizingMask = [.width]
        table.headerView = InspectionTableHeaderView(frame: CGRect(x: 0, y: 0, width: 0, height: Sizing.inspectionHeaderHeight))
        table.dataSource = context.coordinator
        table.delegate = context.coordinator
        table.setAccessibilityLabel("Read-only Git snapshot")
        scroll.documentView = table
        context.coordinator.table = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        guard let table = coordinator.table else { return }
        let documentChanged = coordinator.document?.id != document.id
        let isDark = colorScheme == .dark
        let metricsChanged = coordinator.appearance != appearance || coordinator.isDark != isDark
        let changed = documentChanged || coordinator.wrap != wrap || metricsChanged
        let queryChanged = coordinator.query != query
        coordinator.document = document
        coordinator.wrap = wrap
        coordinator.query = query
        coordinator.appearance = appearance
        coordinator.isDark = isDark
        if metricsChanged || coordinator.renderMetrics == nil {
            coordinator.renderMetrics = InspectionRenderMetrics(appearance: appearance, isDark: isDark)
        }
        if changed {
            coordinator.heightCache.removeAll(keepingCapacity: true)
            if documentChanged { coordinator.focusedRow = nil }
        }
        table.inspectionDocument = document

        if table.tableColumns.count != document.titles.count {
            for column in table.tableColumns { table.removeTableColumn(column) }
            for (index, title) in document.titles.enumerated() {
                let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(String(index)))
                column.headerCell = InspectionHeaderCell(textCell: title, style: document.style, columnIndex: index)
                column.title = title
                column.minWidth = Sizing.inspectionColumnMin
                column.width = max(Sizing.inspectionColumnMin, scroll.contentSize.width / CGFloat(max(1, document.titles.count)))
                column.resizingMask = [.autoresizingMask, .userResizingMask]
                table.addTableColumn(column)
            }
        } else {
            for (index, title) in document.titles.enumerated() {
                let column = table.tableColumns[index]
                if let header = column.headerCell as? InspectionHeaderCell {
                    header.documentStyle = document.style
                    header.columnIndex = index
                    header.stringValue = title
                } else {
                    column.headerCell = InspectionHeaderCell(textCell: title, style: document.style, columnIndex: index)
                }
            }
            table.headerView?.needsDisplay = true
        }

        if changed {
            table.reloadData()
        } else if queryChanged {
            reloadVisibleRows(in: table, columnCount: document.titles.count)
        }

        if coordinator.scrollToken != scrollToken, let row = scrollRow, document.rows.indices.contains(row) {
            let previousFocused = coordinator.focusedRow
            coordinator.scrollToken = scrollToken
            coordinator.focusedRow = documentChanged ? nil : row
            scrollRowCentered(row, in: table)
            var dirty = IndexSet(integer: row)
            if let previousFocused, document.rows.indices.contains(previousFocused) {
                dirty.insert(previousFocused)
            }
            table.reloadData(forRowIndexes: dirty, columnIndexes: IndexSet(integersIn: 0..<document.titles.count))
        }
    }

    private func reloadVisibleRows(in table: NSTableView, columnCount: Int) {
        let visible = table.rows(in: table.visibleRect)
        guard visible.length > 0, visible.location != NSNotFound else { return }
        let upper = min(table.numberOfRows, NSMaxRange(visible))
        guard visible.location < upper else { return }
        table.reloadData(forRowIndexes: IndexSet(integersIn: visible.location..<upper),
                         columnIndexes: IndexSet(integersIn: 0..<columnCount))
    }

    private func scrollRowCentered(_ row: Int, in table: NSTableView) {
        let visibleHeight = table.enclosingScrollView?.contentView.bounds.height ?? table.visibleRect.height
        guard table.bounds.height > visibleHeight else {
            table.scroll(.zero)
            return
        }
        let rowRect = table.rect(ofRow: row)
        let targetY = max(0, rowRect.midY - visibleHeight * 0.35)
        table.scroll(CGPoint(x: 0, y: targetY))
    }

    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        weak var table: InspectionTableView?
        var document: InspectionDocument?
        var appearance = AppearanceSnapshot.default
        var isDark = true
        var renderMetrics: InspectionRenderMetrics?
        var heightCache: [Int: CGFloat] = [:]
        var wrap = false
        var query = ""
        var scrollToken = 0
        var focusedRow: Int?

        private var metrics: InspectionRenderMetrics {
            if let renderMetrics { return renderMetrics }
            let created = InspectionRenderMetrics(appearance: appearance, isDark: isDark)
            renderMetrics = created
            return created
        }

        func numberOfRows(in tableView: NSTableView) -> Int { document?.rows.count ?? 0 }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            InspectionRowView()
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            let m = metrics
            guard wrap, let document, document.rows.indices.contains(row) else { return m.rowHeight }
            if let cached = heightCache[row] { return cached }
            let cells = document.rows[row].cells
            var maxLines = 1
            for (index, cell) in cells.enumerated() {
                guard tableView.tableColumns.indices.contains(index) else { continue }
                let rawText = (document.style == .patch && cell.hasPatchPrefix)
                    ? String(cell.text.dropFirst())
                    : cell.text
                guard !rawText.isEmpty else { continue }
                let expanded = rawText.contains("\t") ? appearance.expandTabs(rawText) : rawText
                let cols = m.wrapColumns(columnWidth: tableView.tableColumns[index].width, style: document.style)
                let count = DiffWrap.lineCount(expanded, width: cols)
                if count > maxLines { maxLines = count }
            }
            let height = max(m.rowHeight, CGFloat(maxLines) * m.wrapLineHeight + Spacing.xs)
            heightCache[row] = height
            return height
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard let document, document.rows.indices.contains(row),
                  let identifier = tableColumn?.identifier, let index = Int(identifier.rawValue),
                  document.rows[row].cells.indices.contains(index) else { return nil }
            let reuse = NSUserInterfaceItemIdentifier("InspectionCodeCell")
            let view = (tableView.makeView(withIdentifier: reuse, owner: nil) as? SnapshotCodeCellView) ?? SnapshotCodeCellView()
            view.identifier = reuse
            view.configure(document.rows[row].cells[index], metrics: metrics, wrap: wrap, query: query,
                           style: document.style, columnIndex: index, isFocusedRow: focusedRow == row)
            return view
        }

        func tableViewColumnDidResize(_ notification: Notification) {
            heightCache.removeAll(keepingCapacity: true)
            guard wrap, let table, let count = document?.rows.count, count > 0 else { return }
            table.noteHeightOfRows(withIndexesChanged: IndexSet(integersIn: 0..<count))
        }
    }
}

final class InspectionTableView: NSTableView {
    var inspectionDocument: InspectionDocument?

    @objc func copy(_ sender: Any?) {
        guard let document = inspectionDocument else { return }
        let text = selectedRowIndexes.compactMap { index -> String? in
            guard document.rows.indices.contains(index) else { return nil }
            return document.rows[index].cells.map(\.text).joined(separator: "\t")
        }.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

private final class InspectionRowView: NSTableRowView {
    override func drawSelection(in dirtyRect: NSRect) {
        guard selectionHighlightStyle != .none else { return }
        let color = isEmphasized
            ? NSColor.controlAccentColor.withAlphaComponent(0.14)
            : NSColor.secondaryLabelColor.withAlphaComponent(0.10)
        color.setFill()
        bounds.fill()
    }
}

private final class InspectionTableHeaderView: NSTableHeaderView {
    override func draw(_ dirtyRect: NSRect) {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        NSColor.secondaryLabelColor.withAlphaComponent(isDark ? 0.06 : 0.04).setFill()
        dirtyRect.fill()
        super.draw(dirtyRect)
        NSColor.separatorColor.withAlphaComponent(0.35).setFill()
        CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }
}

private final class InspectionHeaderCell: NSTableHeaderCell {
    var documentStyle: InspectionDocumentStyle
    var columnIndex: Int

    init(textCell string: String, style: InspectionDocumentStyle, columnIndex: Int) {
        self.documentStyle = style
        self.columnIndex = columnIndex
        super.init(textCell: string)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(withFrame cellFrame: NSRect, in controlView: NSView) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let isDark = controlView.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua

        // Subtle column divider on the right edge
        if cellFrame.maxX < controlView.bounds.width - 1 {
            context.setFillColor(NSColor.separatorColor.withAlphaComponent(0.28).cgColor)
            context.fill(CGRect(x: cellFrame.maxX - 1, y: cellFrame.minY + 4, width: 1, height: max(0, cellFrame.height - 8)))
        }

        var textX = cellFrame.minX + Spacing.l
        if documentStyle == .threeWay, !stringValue.isEmpty {
            let dotColor: NSColor = switch columnIndex {
            case 0: NSColor(Palette.mergeOurs)
            case 2: NSColor(Palette.mergeTheirs)
            default: .controlAccentColor
            }
            let dotSize: CGFloat = 6
            let dotRect = CGRect(x: textX, y: cellFrame.midY - dotSize / 2, width: dotSize, height: dotSize)
            context.setFillColor(dotColor.withAlphaComponent(isDark ? 0.95 : 0.85).cgColor)
            context.fillEllipse(in: dotRect)
            textX += dotSize + Spacing.s
        }

        let font = NSFont.systemFont(ofSize: AppFont.label.size, weight: .semibold)
        let color: NSColor = documentStyle == .threeWay ? .labelColor : .secondaryLabelColor
        let maxWidth = max(0, cellFrame.maxX - textX - Spacing.l)
        let line = CanvasText.truncated(stringValue, font: font, color: color, width: maxWidth, type: .middle)
        CanvasText.draw(line, x: textX, baseline: CanvasText.baseline(font, top: cellFrame.minY, height: cellFrame.height), in: context)
    }
}
