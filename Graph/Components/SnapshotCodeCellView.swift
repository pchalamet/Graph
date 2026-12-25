import AppKit
import CoreText
import SwiftUI

/// Pre-resolved fonts, metrics, and syntax colors shared across recycled `SnapshotCodeCellView` instances.
struct InspectionRenderMetrics {
    let appearance: AppearanceSnapshot
    let codeFont: NSFont
    let gutterFont: NSFont
    let markerFont: NSFont
    let hunkBoldFont: NSFont
    let conflictFont: NSFont
    let charWidth: CGFloat
    let rowHeight: CGFloat
    let wrapLineHeight: CGFloat
    let tabWidth: Int
    let ligatureValue: Int
    let letterSpacing: CGFloat
    let isDark: Bool
    let syntaxColors: [SyntaxToken: NSColor]

    init(appearance: AppearanceSnapshot, isDark: Bool) {
        self.appearance = appearance
        self.isDark = isDark
        let code = appearance.resolveNSCodeFont()
        self.codeFont = code
        self.gutterFont = appearance.resolveNSGutterFont()
        self.markerFont = NSFont.monospacedSystemFont(ofSize: code.pointSize, weight: .semibold)
        self.hunkBoldFont = NSFont.monospacedSystemFont(ofSize: code.pointSize, weight: .semibold)
        self.conflictFont = NSFont.monospacedSystemFont(ofSize: code.pointSize, weight: .medium)
        self.charWidth = max(1, ("M" as NSString).size(withAttributes: [.font: code]).width)
        let metrics = appearance.codeLineMetrics(for: code)
        self.wrapLineHeight = metrics.wrapLineHeight
        self.rowHeight = metrics.rowHeight
        self.tabWidth = appearance.codeTabWidth
        self.ligatureValue = appearance.codeLigatures ? 1 : 0
        self.letterSpacing = CGFloat(appearance.codeLetterSpacing)

        let nsApp = NSAppearance(named: isDark ? .darkAqua : .aqua)
        var resolved: [SyntaxToken: NSColor] = [:]
        let tokens: [SyntaxToken] = [
            .keyword, .string, .comment, .number, .type, .function, .property, .constant,
            .attribute, .tag, .variable, .parameter, .builtin, .escape, .regexp,
            .heading, .link, .emphasis, .operator, .punctuation, .plain
        ]
        if let nsApp {
            nsApp.performAsCurrentDrawingAppearance {
                for token in tokens {
                    if let c = Palette.syntaxNSColor(token) {
                        resolved[token] = c.usingColorSpace(.sRGB) ?? c
                    }
                }
            }
        } else {
            for token in tokens {
                if let c = Palette.syntaxNSColor(token) {
                    resolved[token] = c.usingColorSpace(.sRGB) ?? c
                }
            }
        }
        self.syntaxColors = resolved
    }

    func wrapColumns(columnWidth: CGFloat, style: InspectionDocumentStyle) -> Int {
        let available = columnWidth - SnapshotCodeCellView.codeOriginX(for: style) - Spacing.m
        return max(12, Int(floor(available / charWidth)))
    }
}

final class SnapshotCodeCellView: NSTableCellView {
    private var cell = InspectionCodeCell(number: nil, text: "", kind: .unchanged)
    private var renderMetrics = InspectionRenderMetrics(appearance: .default, isDark: true)
    private var wrap = false
    private var query = ""
    private var documentStyle: InspectionDocumentStyle = .plain
    private var columnIndex = 0
    private var isFocusedRow = false

    private struct CachedLayout {
        let width: CGFloat
        let isDark: Bool
        let lines: [(ctLine: CTLine, range: Range<Int>)]
        let searchMatches: [Range<Int>]
    }
    private var cachedLayout: CachedLayout?

    override var isFlipped: Bool { true }

    static let patchOldGutterWidth: CGFloat = 40
    static let patchNewGutterWidth: CGFloat = 40
    static let patchMarkerWidth: CGFloat = 20

    static func codeOriginX(for style: InspectionDocumentStyle) -> CGFloat {
        switch style {
        case .patch:
            patchOldGutterWidth + patchNewGutterWidth + patchMarkerWidth + Spacing.m
        case .threeWay, .plain:
            Sizing.inspectionGutter + Spacing.s
        }
    }

    func configure(_ cell: InspectionCodeCell, metrics: InspectionRenderMetrics, wrap: Bool, query: String,
                   style: InspectionDocumentStyle, columnIndex: Int, isFocusedRow: Bool = false) {
        self.cell = cell
        self.renderMetrics = metrics
        self.wrap = wrap
        self.query = query
        self.documentStyle = style
        self.columnIndex = columnIndex
        self.isFocusedRow = isFocusedRow
        self.cachedLayout = nil
        toolTip = cell.text.isEmpty ? nil : cell.text
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel(cell.number.map { "Line \($0): \(cell.text)" } ?? cell.text)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let m = renderMetrics.isDark == isDark ? renderMetrics : InspectionRenderMetrics(appearance: renderMetrics.appearance, isDark: isDark)
        if m.isDark != renderMetrics.isDark {
            renderMetrics = m
            cachedLayout = nil
        }

        let codeStartX = Self.codeOriginX(for: documentStyle)

        // 1. Row background & leading accent bar
        drawBackground(isDark: isDark, in: context)

        // 2. Subtle gutter hairline
        let gutterDividerX: CGFloat = documentStyle == .patch
            ? Self.patchOldGutterWidth + Self.patchNewGutterWidth + Spacing.xs
            : Sizing.inspectionGutter - Spacing.xxs
        context.setFillColor(NSColor.separatorColor.withAlphaComponent(0.22).cgColor)
        context.fill(CGRect(x: gutterDividerX, y: 0, width: 1, height: bounds.height))

        // 3. Line numbers & patch marker
        let firstLineBaseline = CanvasText.baseline(m.gutterFont, top: 0, height: m.rowHeight)
        if documentStyle == .patch {
            if let oldNum = cell.oldNumber {
                let line = CanvasText.line(String(oldNum), font: m.gutterFont,
                                           color: cell.kind == .deleted ? Palette.deletionNS.withAlphaComponent(0.85) : .tertiaryLabelColor)
                CanvasText.draw(line, x: Self.patchOldGutterWidth - Spacing.xs - CanvasText.width(line),
                                baseline: firstLineBaseline, in: context)
            }
            if let newNum = cell.newNumber {
                let line = CanvasText.line(String(newNum), font: m.gutterFont,
                                           color: cell.kind == .added ? Palette.additionNS.withAlphaComponent(0.85) : .tertiaryLabelColor)
                CanvasText.draw(line, x: Self.patchOldGutterWidth + Self.patchNewGutterWidth - Spacing.xs - CanvasText.width(line),
                                baseline: firstLineBaseline, in: context)
            }
            if cell.hasPatchPrefix, let prefix = cell.text.first, prefix == "+" || prefix == "-" {
                let marker = prefix == "+" ? "+" : "−"
                let markerColor: NSColor = prefix == "+" ? Palette.additionNS : Palette.deletionNS
                let markerLine = CanvasText.line(marker, font: m.markerFont, color: markerColor)
                let markerSlotX = Self.patchOldGutterWidth + Self.patchNewGutterWidth + Spacing.xs + 1
                let markerX = markerSlotX + (Self.patchMarkerWidth - CanvasText.width(markerLine)) / 2
                CanvasText.draw(markerLine, x: markerX,
                                baseline: CanvasText.baseline(m.markerFont, top: 0, height: m.rowHeight), in: context)
            }
        } else if let number = cell.number {
            let line = CanvasText.line(String(number), font: m.gutterFont, color: gutterColor())
            CanvasText.draw(line, x: Sizing.inspectionGutter - Spacing.m - CanvasText.width(line),
                            baseline: firstLineBaseline, in: context)
        }

        // 4. Code / metadata text (cached CoreText lines)
        let codeRect = CGRect(x: codeStartX, y: 0,
                              width: max(0, bounds.width - codeStartX - Spacing.m), height: bounds.height)
        guard codeRect.width > 0 else { return }

        let layout = resolvedLayout(codeWidth: codeRect.width, isDark: isDark, metrics: m)
        guard !layout.lines.isEmpty else { return }

        if !layout.searchMatches.isEmpty {
            context.setFillColor(Palette.findMatchNS.withAlphaComponent(isDark ? 0.07 : 0.10).cgColor)
            context.fill(bounds)
        }

        context.saveGState()
        context.clip(to: codeRect)
        defer { context.restoreGState() }

        if wrap {
            for (idx, entry) in layout.lines.enumerated() {
                let top = CGFloat(idx) * m.wrapLineHeight + Spacing.xxs
                let baseline = CanvasText.baseline(m.codeFont, top: top, height: m.wrapLineHeight)
                drawSearchHighlights(layout.searchMatches, lineRange: entry.range, ctLine: entry.ctLine,
                                     originX: codeRect.minX, baseline: baseline, font: m.codeFont, in: context)
                CanvasText.draw(entry.ctLine, x: codeRect.minX, baseline: baseline, in: context)
            }
        } else if let entry = layout.lines.first {
            let baseline = CanvasText.baseline(m.codeFont, top: 0, height: m.rowHeight)
            drawSearchHighlights(layout.searchMatches, lineRange: entry.range, ctLine: entry.ctLine,
                                 originX: codeRect.minX, baseline: baseline, font: m.codeFont, in: context)
            CanvasText.draw(entry.ctLine, x: codeRect.minX, baseline: baseline, in: context)
        }
    }

    private func resolvedLayout(codeWidth: CGFloat, isDark: Bool, metrics m: InspectionRenderMetrics) -> CachedLayout {
        if let cached = cachedLayout, abs(cached.width - codeWidth) < 0.5, cached.isDark == isDark {
            return cached
        }
        let rawDisplayText = (documentStyle == .patch && cell.hasPatchPrefix)
            ? String(cell.text.dropFirst())
            : cell.text
        guard !rawDisplayText.isEmpty else {
            let empty = CachedLayout(width: codeWidth, isDark: isDark, lines: [], searchMatches: [])
            cachedLayout = empty
            return empty
        }
        let (expandedText, expandedSpans) = expandTabsWithSpans(rawDisplayText, spans: cell.syntax, tabWidth: m.tabWidth)
        let matches = queryRanges(in: expandedText)
        let attrString = buildAttributedString(text: expandedText, spans: expandedSpans, metrics: m)
        var built: [(CTLine, Range<Int>)] = []

        if wrap {
            let cols = m.wrapColumns(columnWidth: bounds.width, style: documentStyle)
            let lineRanges = DiffWrap.lines(expandedText, width: cols)
            built.reserveCapacity(lineRanges.count)
            for range in lineRanges {
                let subAttr = attrString.attributedSubstring(from: NSRange(location: range.lowerBound, length: range.count))
                built.append((CTLineCreateWithAttributedString(subAttr), range))
            }
        } else {
            let ctLine = CTLineCreateWithAttributedString(attrString)
            let width = CTLineGetTypographicBounds(ctLine, nil, nil, nil)
            let finalLine: CTLine
            if width > codeWidth {
                let token = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: [
                    .font: m.codeFont, .foregroundColor: NSColor.tertiaryLabelColor
                ]))
                finalLine = CTLineCreateTruncatedLine(ctLine, codeWidth, .end, token) ?? ctLine
            } else {
                finalLine = ctLine
            }
            built.append((finalLine, 0..<expandedText.utf16.count))
        }

        let result = CachedLayout(width: codeWidth, isDark: isDark, lines: built, searchMatches: matches)
        cachedLayout = result
        return result
    }

    // MARK: - Background & Accent Styling

    private func drawBackground(isDark: Bool, in context: CGContext) {
        let accentBarWidth: CGFloat = 2.5

        switch cell.kind {
        case .added:
            fill(bounds, Palette.additionNS.withAlphaComponent(isDark ? 0.12 : 0.14), in: context)
            fill(CGRect(x: 0, y: 0, width: accentBarWidth, height: bounds.height),
                 Palette.additionNS.withAlphaComponent(0.75), in: context)

        case .deleted:
            fill(bounds, Palette.deletionNS.withAlphaComponent(isDark ? 0.11 : 0.13), in: context)
            fill(CGRect(x: 0, y: 0, width: accentBarWidth, height: bounds.height),
                 Palette.deletionNS.withAlphaComponent(0.75), in: context)

        case .modified:
            let base = threeWayAccentColor()
            fill(bounds, base.withAlphaComponent(isDark ? 0.12 : 0.11), in: context)
            fill(CGRect(x: 0, y: 0, width: accentBarWidth, height: bounds.height),
                 base.withAlphaComponent(0.75), in: context)

        case .conflict:
            fill(bounds, Palette.conflictNS.withAlphaComponent(isDark ? 0.11 : 0.14), in: context)
            fill(CGRect(x: 0, y: 0, width: accentBarWidth, height: bounds.height),
                 Palette.conflictNS.withAlphaComponent(0.90), in: context)
            let hairline = Palette.conflictNS.withAlphaComponent(isDark ? 0.25 : 0.35)
            fill(CGRect(x: 0, y: 0, width: bounds.width, height: 1), hairline, in: context)
            fill(CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1), hairline, in: context)

        case .hunk:
            fill(bounds, Palette.modificationNS.withAlphaComponent(isDark ? 0.10 : 0.09), in: context)
            let hairline = Palette.modificationNS.withAlphaComponent(isDark ? 0.22 : 0.28)
            fill(CGRect(x: 0, y: 0, width: bounds.width, height: 1), hairline, in: context)
            fill(CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1), hairline, in: context)

        case .metadata:
            fill(bounds, NSColor.secondaryLabelColor.withAlphaComponent(isDark ? 0.045 : 0.035), in: context)

        case .placeholder:
            fill(bounds, NSColor.secondaryLabelColor.withAlphaComponent(isDark ? 0.035 : 0.025), in: context)

        case .unchanged:
            break
        }

        if isFocusedRow {
            fill(bounds, NSColor.controlAccentColor.withAlphaComponent(isDark ? 0.08 : 0.06), in: context)
        }
    }

    private func threeWayAccentColor() -> NSColor {
        guard documentStyle == .threeWay else { return Palette.modificationNS }
        switch columnIndex {
        case 0: return NSColor(Palette.mergeOurs)
        case 2: return NSColor(Palette.mergeTheirs)
        default: return Palette.modificationNS
        }
    }

    private func gutterColor() -> NSColor {
        switch cell.kind {
        case .added: Palette.additionNS.withAlphaComponent(0.85)
        case .deleted: Palette.deletionNS.withAlphaComponent(0.85)
        case .modified: threeWayAccentColor().withAlphaComponent(0.85)
        case .conflict: Palette.conflictNS.withAlphaComponent(0.90)
        default: .tertiaryLabelColor
        }
    }

    // MARK: - Attributed String & Syntax Theme

    private func buildAttributedString(text: String, spans: [SyntaxSpan]?, metrics m: InspectionRenderMetrics) -> NSAttributedString {
        var baseAttrs: [NSAttributedString.Key: Any] = [
            .font: m.codeFont,
            .foregroundColor: defaultForegroundColor(),
            .ligature: m.ligatureValue,
        ]
        if abs(m.letterSpacing) > 0.001 {
            baseAttrs[.kern] = m.letterSpacing
        }

        if cell.kind == .hunk {
            let result = NSMutableAttributedString(string: text, attributes: baseAttrs)
            if let range = text.range(of: "@@", options: .backwards, range: text.index(text.startIndex, offsetBy: min(2, text.count))..<text.endIndex) {
                let headerEnd = text.utf16.distance(from: text.startIndex, to: range.upperBound)
                result.addAttributes([.font: m.hunkBoldFont, .foregroundColor: Palette.modificationNS],
                                     range: NSRange(location: 0, length: headerEnd))
                if headerEnd < text.utf16.count {
                    result.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor,
                                        range: NSRange(location: headerEnd, length: text.utf16.count - headerEnd))
                }
            }
            return result
        }

        if cell.kind == .conflict || (documentStyle == .patch && cell.hasPatchPrefix && InspectionDocument.isConflictMarker(text)) {
            baseAttrs[.font] = m.conflictFont
            baseAttrs[.foregroundColor] = Palette.conflictNS
            return NSAttributedString(string: text, attributes: baseAttrs)
        }

        let attributed = NSMutableAttributedString(string: text, attributes: baseAttrs)
        guard let spans, !spans.isEmpty else { return attributed }

        let totalLength = text.utf16.count
        for span in spans {
            let start = max(0, span.start)
            let end = min(totalLength, span.end)
            guard start < end, let color = m.syntaxColors[span.token] else { continue }
            attributed.addAttribute(.foregroundColor, value: color, range: NSRange(location: start, length: end - start))
        }
        return attributed
    }

    private func defaultForegroundColor() -> NSColor {
        switch cell.kind {
        case .metadata: .secondaryLabelColor
        case .hunk: Palette.modificationNS
        case .conflict: Palette.conflictNS
        default: .labelColor
        }
    }

    // MARK: - Tabs & Search

    private func expandTabsWithSpans(_ text: String, spans: [SyntaxSpan]?, tabWidth: Int) -> (String, [SyntaxSpan]?) {
        guard text.contains("\t") else { return (text, spans) }
        let width = max(1, tabWidth)
        let expanded = text.replacingOccurrences(of: "\t", with: String(repeating: " ", count: width))
        guard let spans, !spans.isEmpty else { return (expanded, nil) }
        let extra = width - 1
        guard extra > 0 else { return (expanded, spans) }
        var offsets = [Int](repeating: 0, count: text.utf16.count + 1)
        var shift = 0
        for (i, unit) in text.utf16.enumerated() {
            offsets[i] = i + shift
            if unit == 9 { shift += extra }
        }
        offsets[offsets.count - 1] = text.utf16.count + shift
        let mapped = spans.compactMap { span -> SyntaxSpan? in
            guard span.start >= 0, span.end < offsets.count else { return nil }
            let lo = offsets[span.start]
            let hi = offsets[span.end]
            guard hi > lo else { return nil }
            return SyntaxSpan(start: lo, length: hi - lo, token: span.token)
        }
        return (expanded, mapped)
    }

    private func queryRanges(in text: String) -> [Range<Int>] {
        guard !query.isEmpty else { return [] }
        let ns = text as NSString
        var ranges: [Range<Int>] = []
        var searchStart = 0
        while searchStart < ns.length {
            let found = ns.range(of: query, options: .caseInsensitive,
                                 range: NSRange(location: searchStart, length: ns.length - searchStart))
            guard found.location != NSNotFound, found.length > 0 else { break }
            ranges.append(found.location..<(found.location + found.length))
            searchStart = found.location + found.length
        }
        return ranges
    }

    private func drawSearchHighlights(_ matches: [Range<Int>], lineRange: Range<Int>, ctLine: CTLine,
                                      originX: CGFloat, baseline: CGFloat, font: NSFont, in context: CGContext) {
        guard !matches.isEmpty else { return }
        context.setFillColor(Palette.findMatchNS.cgColor)
        for match in matches {
            let lo = max(match.lowerBound, lineRange.lowerBound)
            let hi = min(match.upperBound, lineRange.upperBound)
            guard lo < hi else { continue }
            let x0 = CTLineGetOffsetForStringIndex(ctLine, lo - lineRange.lowerBound, nil)
            let x1 = CTLineGetOffsetForStringIndex(ctLine, hi - lineRange.lowerBound, nil)
            let rect = CGRect(x: originX + x0, y: baseline - font.ascender,
                              width: max(2, x1 - x0), height: font.ascender - font.descender)
            let path = CGPath(roundedRect: rect, cornerWidth: 2, cornerHeight: 2, transform: nil)
            context.addPath(path)
            context.fillPath()
        }
    }

    private func fill(_ rect: CGRect, _ color: NSColor, in context: CGContext) {
        context.setFillColor(color.cgColor)
        context.fill(rect)
    }
}
