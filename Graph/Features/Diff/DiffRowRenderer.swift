import AppKit
import CoreText

/// Blame gutter data for a single rendered row.
struct BlameCellInfo: Equatable {
    let sha: String
    let author: String
    let dateText: String
    let ageRatio: Double
    let isGroupStart: Bool
    let isUncommitted: Bool
    let isHighlighted: Bool
}

/// What every row of one diff table shares.
struct DiffRowStyle: Equatable {
    var mode: DiffViewMode
    var wrap: Bool
    var metrics: DiffMetrics
    var blameWidth: CGFloat = 0
    var blameSide: DiffPaneSide = .b

    /// Character columns available to code when wrapping, for a table of the given width.
    func wrapColumns(width: CGFloat) -> Int {
        let code: CGFloat = if mode == .sideBySide {
            (width - metrics.connectorWidth - blameWidth) / 2 - metrics.gutterWidth - metrics.markerWidth
        } else {
            width - blameWidth - (mode == .blocks ? metrics.bracketWidth : 0) - 2 * metrics.gutterWidth - metrics.markerWidth
        }
        return max(8, Int((code - DiffMetrics.wrapTrailing) / metrics.charWidth))
    }

    func rowHeight(_ row: DiffRow, wrapColumns: Int) -> CGFloat {
        guard wrap else { return metrics.rowHeight }
        func height(_ cell: DiffCell?) -> CGFloat {
            guard let cell else { return 0 }
            return CGFloat(DiffWrap.lineCount(cell.text, width: wrapColumns)) * metrics.wrapLineHeight + 2
        }
        let content = mode == .sideBySide ? max(height(row.left), height(row.right)) : height(row.right ?? row.left)
        return max(metrics.rowHeight, content)
    }
}

/// The CoreText lines of one code cell, built when a recycled row first draws it and reused while it scrolls
/// horizontally. Memory is bounded by the number of on-screen rows.
struct DiffTextLayout {
    private struct Line {
        let text: CTLine
        let range: Range<Int>        // UTF-16 offsets into the cell's text
    }

    private let lines: [Line]
    private let emphasis: [Range<Int>]
    /// Columns skipped at the start (long lines only keep a window around what is visible).
    private let firstColumn: Int
    private let font: NSFont
    private let charWidth: CGFloat

    var lineCount: Int { lines.count }

    /// ASCII lines longer than this only get CoreText lines for a window around the visible columns.
    private static let windowingThreshold = 1_000
    private static let windowStep = 256

    /// First column of the window needed at `offset`, or `nil` when the whole line is laid out.
    static func window(for text: String, offset: CGFloat, charWidth: CGFloat = DiffMetrics.charWidth) -> Int? {
        guard text.utf8.count > windowingThreshold, text.utf8.count == text.utf16.count else { return nil }
        return max(0, Int(offset / charWidth) / windowStep - 1) * windowStep
    }

    /// - Parameters:
    ///   - wrapColumns: wrap at this many columns; `nil` for a single line.
    ///   - window: `window(for:offset:)` of this cell.
    ///   - visibleWidth: width of the code column, for sizing the window.
    ///   - metrics: font, character width, ligature and tracking metrics for this diff.
    init(cell: DiffCell, wrapColumns: Int?, window: Int?, visibleWidth: CGFloat, metrics: DiffMetrics) {
        self.font = metrics.nsCodeFont
        self.charWidth = metrics.charWidth
        let total = cell.text.utf16.count
        let ranges: [Range<Int>]
        if let wrapColumns {
            ranges = DiffWrap.lines(cell.text, width: wrapColumns)
            firstColumn = 0
        } else if let window {
            let length = Int(visibleWidth / metrics.charWidth) + 3 * Self.windowStep
            ranges = [min(window, total)..<min(window + length, total)]
            firstColumn = ranges[0].lowerBound
        } else {
            ranges = [0..<total]
            firstColumn = 0
        }

        let string = cell.text as NSString
        let spans = cell.syntax ?? []
        var spanIndex = 0
        // Resolved once per layout (rows drop their layouts when the appearance changes); a dynamic colour left in
        // the line would be resolved again on every draw.
        var colors: [SyntaxToken: NSColor] = [:]
        func resolved(_ token: SyntaxToken) -> NSColor? {
            if let color = colors[token] { return color }
            guard let color = Palette.syntaxNSColor(token) else { return nil }
            let concrete = color.usingColorSpace(.sRGB) ?? color
            colors[token] = concrete
            return concrete
        }
        var baseAttrs: [NSAttributedString.Key: Any] = [
            .font: metrics.nsCodeFont,
            .foregroundColor: NSColor.labelColor,
            .ligature: metrics.ligatureValue,
        ]
        if abs(metrics.letterSpacing) > 0.001 {
            baseAttrs[.kern] = metrics.letterSpacing
        }
        lines = ranges.map { range in
            let text = NSMutableAttributedString(
                string: range.count == total ? cell.text : string.substring(with: NSRange(location: range.lowerBound, length: range.count)),
                attributes: baseAttrs)
            while spanIndex < spans.count, spans[spanIndex].end <= range.lowerBound { spanIndex += 1 }
            var i = spanIndex
            while i < spans.count, spans[i].start < range.upperBound {
                let lo = max(spans[i].start, range.lowerBound), hi = min(spans[i].end, range.upperBound)
                if lo < hi, let color = resolved(spans[i].token) {
                    text.addAttribute(.foregroundColor, value: color, range: NSRange(location: lo - range.lowerBound, length: hi - lo))
                }
                i += 1
            }
            return Line(text: CTLineCreateWithAttributedString(text), range: range)
        }

        var emphasized: [Range<Int>] = []
        if let segments = cell.emphasis, segments.contains(where: \.emphasized) {
            var position = 0
            for segment in segments {
                let n = segment.text.utf16.count
                if segment.emphasized { emphasized.append(position..<min(position + n, total)) }
                position += n
            }
        }
        emphasis = emphasized
    }

    /// Draws word emphasis, search highlights, text selection, then the text. `origin.x` is where column 0 goes.
    func draw(
        at origin: CGPoint,
        lineHeight: CGFloat,
        emphasisColor: NSColor,
        searchRanges: [(range: Range<Int>, isActive: Bool)] = [],
        selectionRange: Range<Int>? = nil,
        isSelectionFocused: Bool = true,
        in ctx: CGContext
    ) {
        let font = self.font
        let x = origin.x + CGFloat(firstColumn) * charWidth
        let hasSearch = !searchRanges.isEmpty
        let matchColor = hasSearch ? Palette.findMatchNS : nil
        let activeMatchColor = hasSearch ? Palette.findCurrentMatchNS : nil
        let selColor: NSColor? = selectionRange != nil
            ? (isSelectionFocused ? NSColor.selectedTextBackgroundColor : NSColor.unemphasizedSelectedTextBackgroundColor).withAlphaComponent(0.75)
            : nil

        func fillRange(_ range: Range<Int>, in line: Line, baseline: CGFloat, color: NSColor) {
            let lo = max(range.lowerBound, line.range.lowerBound)
            let hi = min(range.upperBound, line.range.upperBound)
            guard lo < hi else { return }
            let x0 = CTLineGetOffsetForStringIndex(line.text, lo - line.range.lowerBound, nil)
            let x1 = CTLineGetOffsetForStringIndex(line.text, hi - line.range.lowerBound, nil)
            ctx.setFillColor(color.cgColor)
            ctx.fill(CGRect(x: x + x0, y: baseline - font.ascender, width: max(1, x1 - x0), height: font.ascender - font.descender))
        }

        for (index, line) in lines.enumerated() {
            let baseline = CanvasText.baseline(font, top: origin.y + CGFloat(index) * lineHeight, height: lineHeight)
            for range in emphasis {
                fillRange(range, in: line, baseline: baseline, color: emphasisColor)
            }
            if hasSearch, let matchColor, let activeMatchColor {
                for match in searchRanges {
                    fillRange(match.range, in: line, baseline: baseline, color: match.isActive ? activeMatchColor : matchColor)
                }
            }
            if let selectionRange, let selColor {
                if selectionRange.isEmpty && line.range.isEmpty {
                    ctx.setFillColor(selColor.cgColor)
                    ctx.fill(CGRect(x: x, y: baseline - font.ascender, width: charWidth * 0.6, height: font.ascender - font.descender))
                } else {
                    fillRange(selectionRange, in: line, baseline: baseline, color: selColor)
                }
            }
            CanvasText.draw(line.text, x: x, baseline: baseline, in: ctx)
        }
    }

    /// Maps a point in code-column coordinates (where column 0 is at `origin.x`) to a UTF-16 offset in the cell text.
    func column(at point: CGPoint, origin: CGPoint, lineHeight: CGFloat) -> Int {
        guard !lines.isEmpty else { return 0 }
        let lineIdx = max(0, min(lines.count - 1, Int(floor((point.y - origin.y) / max(1, lineHeight)))))
        let line = lines[lineIdx]
        let x = origin.x + CGFloat(firstColumn) * charWidth
        let relX = point.x - x
        if relX <= 0 { return line.range.lowerBound }
        let localOffset = CTLineGetStringIndexForPosition(line.text, CGPoint(x: relX, y: 0))
        if localOffset == kCFNotFound { return line.range.upperBound }
        return max(line.range.lowerBound, min(line.range.upperBound, line.range.lowerBound + localOffset))
    }
}

/// Shared column geometry for `DiffRowRenderer` and hit-testing (text selection + gutter line selection).
struct DiffRowGeometry {
    let style: DiffRowStyle
    let width: CGFloat

    var metrics: DiffMetrics { style.metrics }

    var sideBySideLeftPane: CGRect {
        let codePane = floor((width - metrics.connectorWidth - style.blameWidth) / 2)
        let extraLeft: CGFloat = style.blameSide == .a ? style.blameWidth : 0
        return CGRect(x: 0, y: 0, width: max(0, codePane + extraLeft), height: 1)
    }

    var sideBySideRightPane: CGRect {
        let rightX = sideBySideLeftPane.maxX + metrics.connectorWidth
        return CGRect(x: rightX, y: 0, width: max(0, width - rightX), height: 1)
    }

    func sideBySideBlameWidth(for side: DiffPaneSide) -> CGFloat {
        style.blameSide == side ? style.blameWidth : 0
    }

    func sideBySideBlameRange(for side: DiffPaneSide) -> ClosedRange<CGFloat>? {
        let bw = sideBySideBlameWidth(for: side)
        guard bw > 0 else { return nil }
        let pane = side == .a ? sideBySideLeftPane : sideBySideRightPane
        return pane.minX...(pane.minX + bw)
    }

    func sideBySideGutterRange(for side: DiffPaneSide) -> ClosedRange<CGFloat> {
        let pane = side == .a ? sideBySideLeftPane : sideBySideRightPane
        let start = pane.minX + sideBySideBlameWidth(for: side)
        return start...(start + metrics.gutterWidth + metrics.markerWidth)
    }

    func sideBySideCodeMinX(for side: DiffPaneSide) -> CGFloat {
        let pane = side == .a ? sideBySideLeftPane : sideBySideRightPane
        return pane.minX + sideBySideBlameWidth(for: side) + metrics.gutterWidth + metrics.markerWidth
    }

    var unifiedBlameRange: ClosedRange<CGFloat>? {
        guard style.blameWidth > 0 else { return nil }
        return 0...style.blameWidth
    }

    var unifiedGutterEndX: CGFloat {
        let x: CGFloat = style.blameWidth + (style.mode == .blocks ? metrics.bracketWidth : 0)
        return x + 2 * metrics.gutterWidth + metrics.markerWidth
    }
}

/// Draws one diff row into a flipped context. A row only draws its own slice of its block, so rows can be
/// recycled freely and the shapes still join up.
@MainActor
struct DiffRowRenderer {
    let row: DiffRow
    let block: DiffBlock?
    let style: DiffRowStyle
    let isCurrent: Bool
    let horizontalOffset: CGFloat
    var searchMatches: [DiffSearchMatch] = []
    var activeMatch: DiffSearchMatch? = nil
    var selectionLeft: Range<Int>? = nil
    var selectionRight: Range<Int>? = nil
    var isSelectionFocused: Bool = true
    var isLineSelectedLeft: Bool = false
    var isLineSelectedRight: Bool = false
    var blameInfo: BlameCellInfo? = nil

    /// Cached text layouts of the row's two sides, rebuilt only when their inputs change.
    final class TextCache {
        private struct Key: Equatable {
            let wrapColumns: Int?
            let window: Int?
            let width: CGFloat
        }
        private var entries: [DiffPaneSide: (Key, DiffTextLayout)] = [:]

        func removeAll() { entries.removeAll(keepingCapacity: true) }

        fileprivate func layout(_ side: DiffPaneSide, cell: DiffCell, wrapColumns: Int?, window: Int?,
                                width: CGFloat, metrics: DiffMetrics) -> DiffTextLayout {
            // Width only shapes the layout when a long line is windowed.
            let key = Key(wrapColumns: wrapColumns, window: window, width: window == nil ? 0 : width)
            if let entry = entries[side], entry.0 == key { return entry.1 }
            let layout = DiffTextLayout(cell: cell, wrapColumns: wrapColumns, window: window, visibleWidth: width, metrics: metrics)
            entries[side] = (key, layout)
            return layout
        }
    }

    private var metrics: DiffMetrics { style.metrics }

    func draw(in bounds: CGRect, cache: TextCache, ctx: CGContext) {
        // The same columns the row height was computed with.
        let columns = style.wrap ? style.wrapColumns(width: bounds.width) : nil
        if style.mode == .sideBySide { drawSideBySide(bounds, columns, cache, ctx) }
        else { drawUnified(bounds, columns, cache, ctx) }
    }

    // MARK: Side by side

    private func drawSideBySide(_ bounds: CGRect, _ columns: Int?, _ cache: TextCache, _ ctx: CGContext) {
        let geom = DiffRowGeometry(style: style, width: bounds.width)
        let left = CGRect(x: geom.sideBySideLeftPane.minX, y: 0, width: geom.sideBySideLeftPane.width, height: bounds.height)
        let connector = CGRect(x: left.maxX, y: 0, width: metrics.connectorWidth, height: bounds.height)
        let right = CGRect(x: connector.maxX, y: 0, width: max(0, bounds.width - connector.maxX), height: bounds.height)
        drawPane(.a, cell: row.left, rect: left, columns, cache, ctx)
        drawConnector(connector, ctx)
        drawPane(.b, cell: row.right, rect: right, columns, cache, ctx)
    }

    private func drawPane(_ side: DiffPaneSide, cell: DiffCell?, rect: CGRect, _ columns: Int?, _ cache: TextCache,
                          _ ctx: CGContext) {
        guard rect.width > 0 else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: rect)

        let blameW: CGFloat = style.blameSide == side ? style.blameWidth : 0
        if blameW > 0 {
            let blameRect = CGRect(x: rect.minX, y: 0, width: blameW, height: rect.height)
            drawBlame(blameInfo, in: blameRect, ctx: ctx)
        }

        let contentRect = CGRect(x: rect.minX + blameW, y: 0, width: max(0, rect.width - blameW), height: rect.height)

        let color = block.map { DiffMetrics.nsColor($0.kind) }
        if let color, cell != nil {
            fill(contentRect, color.faded(isCurrent ? 0.24 : 0.12), ctx)
        } else if row.block != nil {
            fill(contentRect, NSColor.secondaryLabelColor.faded(0.03), ctx)
        }

        if let cell {
            let isLineSelected = (side == .a && isLineSelectedLeft) || (side == .b && isLineSelectedRight)
            if isLineSelected {
                fill(CGRect(x: contentRect.minX, y: 0, width: metrics.gutterWidth + metrics.markerWidth, height: contentRect.height),
                     NSColor.controlAccentColor.withAlphaComponent(0.24), ctx)
                fill(CGRect(x: contentRect.minX, y: 0, width: 3, height: contentRect.height), NSColor.controlAccentColor, ctx)
            }
            let codeX = contentRect.minX + metrics.gutterWidth + metrics.markerWidth
            let code = CGRect(x: codeX, y: 0, width: max(0, contentRect.maxX - codeX), height: contentRect.height)
            let height = drawCode(side, cell: cell, in: code, top: 0, columns: columns,
                                  emphasis: color?.faded(0.30) ?? .clear, cache, ctx)
            drawNumber(cell.number, trailing: contentRect.minX + metrics.gutterWidth, top: 0, height: height,
                       color: isLineSelected ? .controlAccentColor : (color ?? .tertiaryLabelColor), ctx)
            drawMarker(row.block == nil ? "" : Self.marker(row.kind), x: contentRect.minX + metrics.gutterWidth, top: 0, height: height,
                       color: isLineSelected ? .controlAccentColor : (color ?? .secondaryLabelColor), ctx)
        }

        guard let color, let block else { return }
        let sideCount = side == .a ? block.leftCount : block.rightCount
        let edge = color.faded(isCurrent ? 0.9 : 0.5)
        if row.indexInBlock == 0 {
            fill(CGRect(x: contentRect.minX, y: 0, width: contentRect.width, height: sideCount == 0 ? 1.5 : 1), edge, ctx)
        }
        if sideCount > 0, row.indexInBlock == sideCount - 1 {
            fill(CGRect(x: contentRect.minX, y: contentRect.height - 1, width: contentRect.width, height: 1), edge, ctx)
        }
    }

    /// The ribbon between panes: this row's slice of the block's curved shape.
    private func drawConnector(_ rect: CGRect, _ ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: rect)
        if let block {
            let color = DiffMetrics.nsColor(block.kind)
            if style.wrap {
                fill(rect, color.faded(isCurrent ? 0.3 : 0.18), ctx)
            } else {
                let h = metrics.rowHeight
                let x0 = rect.minX, x1 = rect.maxX, mid = rect.midX
                let top = -CGFloat(row.indexInBlock) * h
                let lh = CGFloat(block.leftCount) * h
                let rh = CGFloat(block.rightCount) * h
                func curve(_ path: CGMutablePath) {
                    path.addCurve(to: CGPoint(x: x0, y: top + lh),
                                  control1: CGPoint(x: mid, y: top + rh), control2: CGPoint(x: mid, y: top + lh))
                }
                let shape = CGMutablePath()
                shape.move(to: CGPoint(x: x0, y: top))
                shape.addLine(to: CGPoint(x: x1, y: top))
                shape.addLine(to: CGPoint(x: x1, y: top + rh))
                curve(shape)
                shape.closeSubpath()
                ctx.setFillColor(color.faded(isCurrent ? 0.34 : 0.2).cgColor)
                ctx.addPath(shape)
                ctx.fillPath()
                let edges = CGMutablePath()
                edges.move(to: CGPoint(x: x0, y: top + 0.5))
                edges.addLine(to: CGPoint(x: x1, y: top + 0.5))
                edges.move(to: CGPoint(x: x1, y: top + rh))
                curve(edges)
                ctx.setStrokeColor(color.faded(isCurrent ? 0.95 : 0.6).cgColor)
                ctx.setLineWidth(1)
                ctx.addPath(edges)
                ctx.strokePath()
            }
        }
        let separator = NSColor.secondaryLabelColor.faded(0.15)
        fill(CGRect(x: rect.minX, y: 0, width: 1, height: rect.height), separator, ctx)
        fill(CGRect(x: rect.maxX - 1, y: 0, width: 1, height: rect.height), separator, ctx)
    }

    private static func marker(_ kind: DiffRowKind) -> String {
        switch kind {
        case .modified: "~"
        case .added: "+"
        case .deleted: "−"
        case .unchanged: ""
        }
    }

    // MARK: Unified and blocks

    private func drawUnified(_ bounds: CGRect, _ columns: Int?, _ cache: TextCache, _ ctx: CGContext) {
        let blocksStyle = style.mode == .blocks
        let lineColor: NSColor? = row.kind == .deleted ? Palette.deletionNS : (row.kind == .added ? Palette.additionNS : nil)
        let tint: NSColor? = blocksStyle ? block.map { DiffMetrics.nsColor($0.kind) } : lineColor

        var x: CGFloat = 0
        if style.blameWidth > 0 {
            drawBlame(blameInfo, in: CGRect(x: 0, y: 0, width: style.blameWidth, height: bounds.height), ctx: ctx)
            x = style.blameWidth
        }

        let contentBounds = CGRect(x: x, y: 0, width: max(0, bounds.width - x), height: bounds.height)
        if let tint { fill(contentBounds, tint.faded(isCurrent ? 0.24 : 0.12), ctx) }

        if blocksStyle {
            drawBracket(CGRect(x: x, y: 0, width: metrics.bracketWidth, height: bounds.height), ctx)
            x += metrics.bracketWidth
        }
        let codeX = x + 2 * metrics.gutterWidth + metrics.markerWidth
        let isLineSelected = (row.kind == .deleted && isLineSelectedLeft) || (row.kind == .added && isLineSelectedRight)
        if isLineSelected {
            fill(CGRect(x: x, y: 0, width: codeX - x, height: bounds.height),
                 NSColor.controlAccentColor.withAlphaComponent(0.24), ctx)
            fill(CGRect(x: x, y: 0, width: 3, height: bounds.height), NSColor.controlAccentColor, ctx)
        }
        var height = bounds.height, top: CGFloat = 0
        if let cell = row.right ?? row.left {
            let code = CGRect(x: codeX, y: 0, width: max(0, bounds.width - codeX), height: bounds.height)
            if let columns {
                height = CGFloat(DiffWrap.lineCount(cell.text, width: columns)) * metrics.wrapLineHeight + 2
                top = max(0, floor((bounds.height - height) / 2))
            }
            drawCode(row.right != nil ? .b : .a, cell: cell, in: code, top: top, columns: columns,
                     emphasis: lineColor?.faded(0.32) ?? .clear, cache, ctx)
        }
        if let left = row.left {
            drawNumber(left.number, trailing: x + metrics.gutterWidth, top: top, height: height,
                       color: row.kind == .deleted ? Palette.deletionNS : .tertiaryLabelColor, ctx)
        }
        if let right = row.right {
            drawNumber(right.number, trailing: x + 2 * metrics.gutterWidth, top: top, height: height,
                       color: row.kind == .added ? Palette.additionNS : .tertiaryLabelColor, ctx)
        }
        drawMarker(row.kind == .added ? "+" : (row.kind == .deleted ? "−" : ""), x: x + 2 * metrics.gutterWidth,
                   top: top, height: height, color: lineColor ?? .secondaryLabelColor, ctx)

        if blocksStyle, let tint, let block {
            if row.indexInBlock == 0 { fill(CGRect(x: contentBounds.minX, y: 0, width: contentBounds.width, height: 1), tint.faded(0.5), ctx) }
            if row.indexInBlock == block.leftCount + block.rightCount - 1 {
                fill(CGRect(x: contentBounds.minX, y: bounds.height - 1, width: contentBounds.width, height: 1), tint.faded(0.5), ctx)
            }
        }
    }

    /// Bracket in blocks mode linking a block's A part (top) to its B part (bottom).
    private func drawBracket(_ rect: CGRect, _ ctx: CGContext) {
        guard let block else { return }
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: rect)
        let total = block.leftCount + block.rightCount
        let i = row.indexInBlock
        let x = rect.minX + rect.width * 0.55
        let color = i < block.leftCount ? Palette.deletionNS : Palette.additionNS
        let y0: CGFloat = i == 0 ? rect.height * 0.5 : 0
        let y1: CGFloat = i == total - 1 ? rect.height * 0.5 : rect.height
        let path = CGMutablePath()
        if i == 0 {
            path.move(to: CGPoint(x: rect.maxX, y: y0))
            path.addQuadCurve(to: CGPoint(x: x, y: y0 + 5), control: CGPoint(x: x, y: y0))
        } else {
            path.move(to: CGPoint(x: x, y: y0))
        }
        if i == total - 1 {
            path.addLine(to: CGPoint(x: x, y: y1 - 5))
            path.addQuadCurve(to: CGPoint(x: rect.maxX, y: y1), control: CGPoint(x: x, y: y1))
        } else {
            path.addLine(to: CGPoint(x: x, y: y1))
        }
        ctx.setStrokeColor(color.faded(isCurrent ? 1 : 0.75).cgColor)
        ctx.setLineWidth(2)
        ctx.setLineCap(.round)
        ctx.addPath(path)
        ctx.strokePath()
        // Junction between the A and B halves of a modified block.
        if block.kind == .modified, i == block.leftCount {
            ctx.setFillColor(Palette.modificationNS.cgColor)
            ctx.fillEllipse(in: CGRect(x: x - 3, y: -3, width: 6, height: 6))
        }
    }

    // MARK: Pieces

    /// Draws a cell's code into `rect`, clipped. Returns the height of the text block.
    @discardableResult
    private func drawCode(_ side: DiffPaneSide, cell: DiffCell, in rect: CGRect, top: CGFloat, columns: Int?,
                          emphasis: NSColor, _ cache: TextCache, _ ctx: CGContext) -> CGFloat {
        let window = columns != nil ? nil : DiffTextLayout.window(for: cell.text, offset: horizontalOffset, charWidth: metrics.charWidth)
        let layout = cache.layout(side, cell: cell, wrapColumns: columns, window: window, width: rect.width, metrics: metrics)
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: rect)
        let searchSide: DiffSearchSide = side == .a ? .left : .right
        let sideMatches: [(range: Range<Int>, isActive: Bool)] = searchMatches.isEmpty
            ? []
            : searchMatches.compactMap { m in
                guard m.side == searchSide else { return nil }
                return (m.range, m == activeMatch)
            }
        let selRange = side == .a ? selectionLeft : selectionRight
        if columns != nil {
            layout.draw(at: CGPoint(x: rect.minX, y: top + 1), lineHeight: metrics.wrapLineHeight,
                        emphasisColor: emphasis, searchRanges: sideMatches,
                        selectionRange: selRange, isSelectionFocused: isSelectionFocused, in: ctx)
            return CGFloat(layout.lineCount) * metrics.wrapLineHeight + 2
        }
        layout.draw(at: CGPoint(x: rect.minX - horizontalOffset, y: 0), lineHeight: metrics.rowHeight,
                    emphasisColor: emphasis, searchRanges: sideMatches,
                    selectionRange: selRange, isSelectionFocused: isSelectionFocused, in: ctx)
        return metrics.rowHeight
    }

    private func drawNumber(_ number: Int, trailing: CGFloat, top: CGFloat, height: CGFloat, color: NSColor, _ ctx: CGContext) {
        let line = CanvasText.line(String(number), font: metrics.nsGutterFont, color: color)
        CanvasText.draw(line, x: trailing - CanvasText.width(line),
                        baseline: CanvasText.baseline(metrics.nsGutterFont, top: top, height: height), in: ctx)
    }

    private func drawMarker(_ marker: String, x: CGFloat, top: CGFloat, height: CGFloat, color: NSColor, _ ctx: CGContext) {
        guard !marker.isEmpty else { return }
        let line = CanvasText.line(marker, font: metrics.nsMarkerFont, color: color)
        CanvasText.draw(line, x: x + (metrics.markerWidth - CanvasText.width(line)) / 2,
                        baseline: CanvasText.baseline(metrics.nsMarkerFont, top: top, height: height), in: ctx)
    }

    private func drawBlame(_ info: BlameCellInfo?, in rect: CGRect, ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.clip(to: rect)

        let bg: NSColor = if let info, info.isHighlighted {
            NSColor.controlAccentColor.withAlphaComponent(0.14)
        } else {
            NSColor.secondaryLabelColor.withAlphaComponent(0.035)
        }
        fill(rect, bg, ctx)

        // Trailing hairline separating blame gutter from line numbers.
        fill(CGRect(x: rect.maxX - 1, y: 0, width: 1, height: rect.height),
             NSColor.separatorColor.withAlphaComponent(0.35), ctx)

        guard let info else { return }

        // 2.5pt age heat bar on the leading edge.
        let heatColor: NSColor = if info.isUncommitted {
            Palette.additionNS.withAlphaComponent(0.85)
        } else {
            NSColor.controlAccentColor.withAlphaComponent(0.18 + 0.72 * info.ageRatio)
        }
        fill(CGRect(x: rect.minX, y: 0, width: 2.5, height: rect.height), heatColor, ctx)

        if info.isGroupStart {
            fill(CGRect(x: rect.minX + 2.5, y: 0, width: max(0, rect.width - 3.5), height: 1),
                 NSColor.separatorColor.withAlphaComponent(0.22), ctx)

            let dateFont = metrics.nsGutterFont
            let dateColor: NSColor = info.isHighlighted ? .secondaryLabelColor : .tertiaryLabelColor
            let dateLine = CanvasText.line(info.dateText, font: dateFont, color: dateColor)
            let dateWidth = CanvasText.width(dateLine)
            let trailingPad: CGFloat = 8
            let dateX = rect.maxX - trailingPad - dateWidth
            let baseline = CanvasText.baseline(dateFont, top: 0, height: min(rect.height, metrics.rowHeight))
            CanvasText.draw(dateLine, x: dateX, baseline: baseline, in: ctx)

            let authorX = rect.minX + 8
            let maxAuthorWidth = max(12, dateX - authorX - 6)
            let authorFont = info.isHighlighted ? metrics.nsBlameHighlightFont : metrics.nsBlameFont
            let authorColor: NSColor = info.isUncommitted
                ? Palette.additionNS
                : (info.isHighlighted ? .labelColor : .secondaryLabelColor)
            let authorLine = CanvasText.truncated(info.author, font: authorFont, color: authorColor, width: maxAuthorWidth, type: .end)
            CanvasText.draw(authorLine, x: authorX,
                            baseline: CanvasText.baseline(authorFont, top: 0, height: min(rect.height, metrics.rowHeight)),
                            in: ctx)
        }
    }

    private func fill(_ rect: CGRect, _ color: NSColor, _ ctx: CGContext) {
        ctx.setFillColor(color.cgColor)
        ctx.fill(rect)
    }
}
