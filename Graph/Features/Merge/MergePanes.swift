import SwiftUI

private enum PaneSide { case ours, result, theirs }

private let columnDividerColor = Color.primary.opacity(0.08)

struct MergeRenderStyle: Equatable {
    let codeFont: Font
    let gutterFont: Font
    let rowHeight: CGFloat
    let tabWidth: Int
    let letterSpacing: CGFloat
    let colorScheme: ColorScheme
    let appearance: AppearanceSnapshot
    private let resolvedColors: [SyntaxToken: Color]

    init(appearance: AppearanceSnapshot, colorScheme: ColorScheme) {
        self.appearance = appearance
        self.colorScheme = colorScheme
        self.codeFont = appearance.swiftUICodeFont()
        self.gutterFont = appearance.swiftUIGutterFont()
        self.rowHeight = max(MergeMetrics.rowHeight, appearance.codeLineMetrics().rowHeight + 1)
        self.tabWidth = appearance.codeTabWidth
        self.letterSpacing = CGFloat(appearance.codeLetterSpacing)

        let tokens: [SyntaxToken] = [
            .keyword, .string, .comment, .number, .type, .function, .property, .constant,
            .attribute, .tag, .variable, .parameter, .builtin, .escape, .regexp,
            .heading, .link, .emphasis, .operator, .punctuation, .plain
        ]
        var colors: [SyntaxToken: Color] = [:]
        let name: NSAppearance.Name = colorScheme == .dark ? .darkAqua : .aqua
        if let app = NSAppearance(named: name) {
            app.performAsCurrentDrawingAppearance {
                for token in tokens {
                    if let ns = Palette.syntaxNSColor(token) {
                        colors[token] = Color(nsColor: ns.usingColorSpace(.sRGB) ?? ns)
                    }
                }
            }
        } else {
            for token in tokens {
                if let ns = Palette.syntaxNSColor(token) {
                    colors[token] = Color(nsColor: ns)
                }
            }
        }
        self.resolvedColors = colors
    }

    static func == (lhs: MergeRenderStyle, rhs: MergeRenderStyle) -> Bool {
        lhs.appearance == rhs.appearance && lhs.colorScheme == rhs.colorScheme
    }

    func syntaxColor(for token: SyntaxToken) -> Color? {
        resolvedColors[token]
    }

    func styledCode(text: String, spans: [SyntaxSpan]?) -> AttributedString {
        let expanded: String
        let mappedSpans: [SyntaxSpan]?
        if text.contains("\t") {
            let width = max(1, tabWidth)
            expanded = text.replacingOccurrences(of: "\t", with: String(repeating: " ", count: width))
            if let spans, !spans.isEmpty {
                let extra = width - 1
                var offsets = [Int](repeating: 0, count: text.utf16.count + 1)
                var shift = 0
                for (i, u) in text.utf16.enumerated() {
                    offsets[i] = i + shift
                    if u == 9 { shift += extra }
                }
                offsets[offsets.count - 1] = text.utf16.count + shift
                mappedSpans = spans.compactMap { s in
                    guard s.start >= 0, s.end < offsets.count else { return nil }
                    let lo = offsets[s.start], hi = offsets[s.end]
                    return hi > lo ? SyntaxSpan(start: lo, length: hi - lo, token: s.token) : nil
                }
            } else {
                mappedSpans = nil
            }
        } else {
            expanded = text
            mappedSpans = spans
        }

        var attributed = AttributedString(expanded)
        guard let mappedSpans, !mappedSpans.isEmpty else { return attributed }
        let utf16 = expanded.utf16
        let total = utf16.count
        for span in mappedSpans {
            let lo = max(0, span.start)
            let hi = min(total, span.end)
            guard lo < hi, let color = syntaxColor(for: span.token) else { continue }
            let startUTF16 = utf16.index(utf16.startIndex, offsetBy: lo)
            let endUTF16 = utf16.index(utf16.startIndex, offsetBy: hi)
            guard let start = AttributedString.Index(startUTF16, within: attributed),
                  let end = AttributedString.Index(endUTF16, within: attributed),
                  start < end else { continue }
            attributed[start..<end].foregroundColor = color
        }
        return attributed
    }
}

// MARK: - Breadcrumbs

struct MergeBreadcrumbs: View {
    let model: MergeResolverModel
    let colW: CGFloat
    let conn: CGFloat

    private var showSideNote: Bool { colW >= 250 }

    var body: some View {
        let path = model.selectedPath ?? ""
        let crumbs = path.replacingOccurrences(of: "/", with: " › ")
        let compactName = (path as NSString).lastPathComponent
        let displayPath = colW < 185 ? compactName : crumbs
        HStack(spacing: 0) {
            bar(marker: "A", color: Palette.mergeOurs, path: displayPath,
                note: showSideNote ? "Version from \(model.header?.oursBranch ?? "ours")" : nil)
                .frame(width: colW)
            connectorSpacer
            HStack(spacing: Spacing.s) {
                Image(systemName: "arrow.triangle.merge").foregroundStyle(Palette.accent)
                Text(displayPath).lineLimit(1).truncationMode(.head)
                if model.isEditing { Text("Editing").appFont(.label, .semibold).foregroundStyle(Palette.warning) }
            }
            .appFont(.detail)
            .padding(.horizontal, colW < 200 ? Spacing.s : Spacing.l)
            .frame(width: colW, height: 26, alignment: .leading)
            .clipped()
            connectorSpacer
            bar(marker: "B", color: Palette.mergeTheirs, path: displayPath,
                note: showSideNote ? "Version from \(model.header?.theirsBranch ?? "theirs")" : nil)
                .frame(width: colW)
        }
        .frame(width: colW * 3 + conn * 2, height: 26, alignment: .leading)
        .background(Palette.surface)
        .clipped()
    }

    private var connectorSpacer: some View {
        HStack(spacing: 0) {
            Rectangle().fill(columnDividerColor).frame(width: 1)
            Spacer(minLength: 0)
            Rectangle().fill(columnDividerColor).frame(width: 1)
        }
        .frame(width: conn, height: 26)
    }

    private func bar(marker: String, color: Color, path: String, note: String?) -> some View {
        HStack(spacing: Spacing.s) {
            SideMarker(label: marker, color: color)
            Text(path).lineLimit(1).truncationMode(.head)
            if let note {
                Text(note).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            }
            Spacer(minLength: 0)
        }
        .appFont(.detail)
        .padding(.horizontal, colW < 200 ? Spacing.s : Spacing.l)
        .frame(height: 26)
        .clipped()
    }
}

// MARK: - Aligned rows

struct MergeRowsScroll: View {
    let model: MergeResolverModel
    let colW: CGFloat
    let conn: CGFloat
    @Environment(\.appearance) private var appearance
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let session = model.session
        let style = MergeRenderStyle(appearance: appearance, colorScheme: colorScheme)
        let currentHunk = model.currentHunk
        let popoverHunk = model.popoverHunk
        let oursBranch = model.header?.oursBranch
        let theirsBranch = model.header?.theirsBranch
        let fileLevel = session?.fileLevel != nil
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(model.layout.rows) { row in
                        let hunk = row.hunk
                        let res = hunk.map { session?.resolution($0) ?? .unresolved } ?? .unresolved
                        let canBase = row.firstOfHunk && hunk.map { model.canTakeBase($0) } == true
                        MergeRowView(
                            model: model,
                            row: row,
                            colW: colW,
                            conn: conn,
                            isCurrent: hunk != nil && hunk == currentHunk,
                            resolved: res != .unresolved,
                            resolution: res,
                            renderStyle: style,
                            oursBranch: oursBranch,
                            theirsBranch: theirsBranch,
                            fileLevel: fileLevel,
                            canTakeBase: canBase,
                            isPopoverOpen: hunk != nil && popoverHunk == hunk
                        )
                        .equatable()
                        .id(row.id)
                    }
                }
                .frame(width: colW * 3 + conn * 2, alignment: .leading)
            }
            .onChange(of: model.scrollToken) { _, _ in
                withAnimation(.easeInOut(duration: 0.2)) { proxy.scrollTo(model.scrollRow, anchor: .top) }
            }
            .onAppear {
                DispatchQueue.main.async { proxy.scrollTo(model.scrollRow, anchor: .top) }
            }
        }
    }
}

struct MergeRowView: View, Equatable {
    let model: MergeResolverModel
    let row: MergeRow
    let colW: CGFloat
    let conn: CGFloat
    let isCurrent: Bool
    let resolved: Bool
    var resolution: ConflictResolution? = nil
    var renderStyle: MergeRenderStyle? = nil
    var oursBranch: String? = nil
    var theirsBranch: String? = nil
    var fileLevel: Bool? = nil
    var canTakeBase: Bool? = nil
    var isPopoverOpen: Bool = false
    @Environment(\.appearance) private var appearance
    @Environment(\.colorScheme) private var colorScheme

    static func == (lhs: MergeRowView, rhs: MergeRowView) -> Bool {
        lhs.row == rhs.row
            && lhs.colW == rhs.colW
            && lhs.conn == rhs.conn
            && lhs.isCurrent == rhs.isCurrent
            && lhs.resolved == rhs.resolved
            && lhs.resolution == rhs.resolution
            && lhs.renderStyle == rhs.renderStyle
            && lhs.oursBranch == rhs.oursBranch
            && lhs.theirsBranch == rhs.theirsBranch
            && lhs.fileLevel == rhs.fileLevel
            && lhs.canTakeBase == rhs.canTakeBase
            && lhs.isPopoverOpen == rhs.isPopoverOpen
    }

    private var style: MergeRenderStyle {
        renderStyle ?? MergeRenderStyle(appearance: appearance, colorScheme: colorScheme)
    }

    private var inHunk: Bool { row.hunk != nil }
    private var dim: Double { inHunk && !isCurrent ? 0.72 : 1 }
    private var accentColor: Color { resolved ? Palette.addition : Palette.conflict }
    private var rowHeight: CGFloat { style.rowHeight }
    private var numberSlotWidth: CGFloat { colW < 210 ? 28 : MergeMetrics.numberWidth - 10 }
    private var codeLeadingPad: CGFloat { colW < 210 ? 6 : 10 }

    private var effectiveResolution: ConflictResolution {
        resolution ?? row.hunk.flatMap { model.session?.resolution($0) } ?? .unresolved
    }

    var body: some View {
        VStack(spacing: 0) {
            if row.firstOfHunk, let h = row.hunk {
                HunkHeaderBar(
                    model: model,
                    hunk: h,
                    colW: colW,
                    conn: conn,
                    isCurrent: isCurrent,
                    resolved: resolved,
                    resolution: effectiveResolution,
                    fileLevel: fileLevel ?? (model.session?.fileLevel != nil),
                    canTakeBase: canTakeBase ?? model.canTakeBase(h),
                    theirsBranch: theirsBranch ?? model.header?.theirsBranch
                )
            }
            HStack(spacing: 0) {
                cell(row.a, side: .ours)
                connector(leading: true)
                cell(row.r, side: .result)
                connector(leading: false)
                cell(row.b, side: .theirs)
            }
            .frame(width: colW * 3 + conn * 2, height: rowHeight, alignment: .leading)
            .overlay(alignment: .bottom) {
                if row.lastOfHunk {
                    Rectangle()
                        .fill(isCurrent ? accentColor : Color.primary.opacity(0.12))
                        .frame(height: isCurrent ? 1.5 : 1)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if let h = row.hunk { model.setCurrent(h) } }
        .contextMenu { if let h = row.hunk { HunkContextMenu(model: model, hunk: h) } }
    }

    @ViewBuilder
    private func cell(_ c: MergeCell?, side: PaneSide) -> some View {
        if let c, isStructuredMarker(c.kind) {
            markerCell(c)
        } else {
            let (bg, bar) = cellColors(c?.kind, side: side)
            let s = style
            HStack(spacing: 0) {
                Rectangle()
                    .fill(bar.opacity(dim))
                    .frame(width: 2.5)
                Text(c?.number.flatMap { $0 > 0 ? String($0) : nil } ?? "")
                    .font(s.gutterFont).foregroundStyle(.tertiary)
                    .frame(width: numberSlotWidth, alignment: .trailing)
                codeTextView(c, style: s)
                    .padding(.leading, codeLeadingPad)
                Spacer(minLength: 0)
            }
            .frame(width: colW, height: rowHeight, alignment: .leading)
            .background(bg.opacity(dim))
            .clipped()
        }
    }

    @ViewBuilder
    private func codeTextView(_ c: MergeCell?, style: MergeRenderStyle) -> some View {
        if let c, c.kind != .placeholder, c.kind != .marker, let spans = c.syntax, !spans.isEmpty {
            Text(style.styledCode(text: c.text, spans: spans))
                .font(style.codeFont)
                .tracking(style.letterSpacing)
                .lineLimit(1)
        } else {
            let text = c?.text ?? ""
            let expanded = text.contains("\t") ? style.appearance.expandTabs(text) : text
            Text(expanded)
                .font(style.codeFont)
                .tracking(style.letterSpacing)
                .italic(c?.kind == .placeholder)
                .foregroundStyle(c?.kind == .placeholder ? AnyShapeStyle(.secondary)
                                 : c?.kind == .marker ? AnyShapeStyle(Palette.conflict) : AnyShapeStyle(.primary))
                .lineLimit(1)
        }
    }

    private func isStructuredMarker(_ kind: MergeCellKind) -> Bool {
        switch kind {
        case .markerOurs, .markerBase, .markerSeparator, .markerTheirs: true
        default: false
        }
    }

    @ViewBuilder
    private func markerCell(_ c: MergeCell) -> some View {
        switch c.kind {
        case .markerOurs:
            markerBanner(
                tag: "A",
                tagColor: Palette.mergeOurs,
                title: "Current · \(c.text.isEmpty ? (oursBranch ?? model.header?.oursBranch ?? "HEAD") : c.text)",
                rawMarker: colW >= 220 ? "<<<<<<<" : nil,
                bg: Palette.mergeOursHeaderBG
            )
        case .markerBase:
            markerBanner(
                tag: "BASE",
                tagColor: .secondary,
                title: c.text.isEmpty ? "Common ancestor" : c.text,
                rawMarker: colW >= 220 ? "|||||||" : nil,
                bg: Color.secondary.opacity(0.14)
            )
        case .markerSeparator:
            HStack(spacing: Spacing.s) {
                Rectangle().fill(Palette.conflict.opacity(0.45)).frame(height: 1)
                Text("vs")
                    .appFont(.nano, .bold, design: .rounded)
                    .foregroundStyle(Palette.conflict)
                    .padding(.horizontal, Spacing.xs)
                Rectangle().fill(Palette.conflict.opacity(0.45)).frame(height: 1)
            }
            .padding(.horizontal, Spacing.l)
            .frame(width: colW, height: rowHeight)
            .background(Palette.conflictBG.opacity(dim))
        case .markerTheirs:
            markerBanner(
                tag: "B",
                tagColor: Palette.mergeTheirs,
                title: "Incoming · \(c.text.isEmpty ? (theirsBranch ?? model.header?.theirsBranch ?? "theirs") : c.text)",
                rawMarker: colW >= 220 ? ">>>>>>>" : nil,
                bg: Palette.mergeTheirsHeaderBG
            )
        default:
            EmptyView()
        }
    }

    private func markerBanner(tag: String, tagColor: Color, title: String, rawMarker: String?, bg: Color) -> some View {
        HStack(spacing: Spacing.s) {
            Rectangle().fill(tagColor).frame(width: 2.5)
            Text(tag)
                .appFont(.nano, .bold, design: .rounded)
                .foregroundStyle(Palette.onFill)
                .padding(.horizontal, 5)
                .frame(height: 13)
                .background(tagColor, in: RoundedRectangle(cornerRadius: Radius.badge, style: .continuous))
            Text(title)
                .appFont(.label, .semibold)
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: Spacing.xs)
            if let rawMarker {
                Text(rawMarker)
                    .appFont(.nano, .medium, design: .monospaced)
                    .foregroundStyle(.tertiary)
                    .padding(.trailing, Spacing.m)
            }
        }
        .frame(width: colW, height: rowHeight, alignment: .leading)
        .background(bg.opacity(dim))
        .clipped()
    }

    private func cellColors(_ kind: MergeCellKind?, side: PaneSide) -> (Color, Color) {
        guard let kind else {
            return (inHunk ? Color.primary.opacity(0.025) : .clear, .clear)
        }
        switch (side, kind) {
        case (_, .plain): return (.clear, .clear)
        case (_, .placeholder): return (Color.secondary.opacity(0.08), .clear)
        case (_, .resolved): return (Palette.resolvedBG, Palette.addition)
        case (.ours, .modification), (.ours, .deletion), (.ours, .conflict):
            return (Palette.mergeOursBG, Palette.mergeOurs)
        case (.theirs, .modification), (.theirs, .addition), (.theirs, .conflict):
            return (Palette.mergeTheirsBG, Palette.mergeTheirs)
        case (.result, .conflictOurs): return (Palette.mergeOursBG, Palette.mergeOurs)
        case (.result, .conflictTheirs): return (Palette.mergeTheirsBG, Palette.mergeTheirs)
        case (.result, .conflictBase): return (Color.secondary.opacity(0.10), .secondary)
        case (_, .addition): return (Palette.additionBG, Palette.addition)
        case (_, .deletion): return (Palette.deletionBG, Palette.deletion)
        case (_, .modification): return (Palette.modificationBG, Palette.modification)
        case (_, .conflict), (_, .marker): return (Palette.conflictBG, Palette.conflict)
        default: return (.clear, .clear)
        }
    }

    private func connector(leading: Bool) -> some View {
        let currentRes = effectiveResolution
        return ZStack {
            if inHunk {
                Rectangle().fill(resolved ? Palette.resolvedBG : Palette.conflictBG)
                if row.firstOfHunk, let h = row.hunk {
                    HStack(spacing: conn < 40 ? 2 : 3) {
                        if leading {
                            HunkMarkerButton(model: model, hunk: h, resolved: resolved)
                            HunkActionButton(
                                symbol: "arrow.right",
                                help: "Take A (ours) for this conflict",
                                active: currentRes == .ours || currentRes == .oursThenTheirs,
                                tint: Palette.mergeOurs
                            ) {
                                model.setCurrent(h); model.resolve(h, as: .ours)
                            }
                        } else {
                            HunkActionButton(
                                symbol: "arrow.left",
                                help: "Take B (theirs) for this conflict",
                                active: currentRes == .theirs || currentRes == .theirsThenOurs,
                                tint: Palette.mergeTheirs
                            ) {
                                model.setCurrent(h); model.resolve(h, as: .theirs)
                            }
                            if resolved {
                                HunkActionButton(
                                    symbol: "arrow.uturn.backward",
                                    help: "Mark this conflict unresolved again",
                                    active: false,
                                    tint: .secondary
                                ) {
                                    model.setCurrent(h); model.resolve(h, as: .unresolved)
                                }
                            }
                        }
                    }
                }
            }
        }
        .frame(width: conn, height: rowHeight)
        .overlay(alignment: .leading) { Rectangle().fill(columnDividerColor).frame(width: 1) }
        .overlay(alignment: .trailing) { Rectangle().fill(columnDividerColor).frame(width: 1) }
    }
}

private struct HunkHeaderBar: View {
    let model: MergeResolverModel
    let hunk: Int
    let colW: CGFloat
    let conn: CGFloat
    let isCurrent: Bool
    let resolved: Bool
    let resolution: ConflictResolution
    let fileLevel: Bool
    let canTakeBase: Bool
    let theirsBranch: String?

    private var hunkNumber: Int {
        (model.session?.hunks.firstIndex(where: { $0.id == hunk }) ?? hunk) + 1
    }

    private var compactPills: Bool { colW < 250 }
    private var tightPills: Bool { colW < 195 }

    private var resolutionBadge: String? {
        switch resolution {
        case .unresolved: nil
        case .ours: "A"
        case .theirs: "B"
        case .oursThenTheirs: "A+B"
        case .theirsThenOurs: "B+A"
        case .base: "Base"
        }
    }

    var body: some View {
        let topBorder = isCurrent ? (resolved ? Palette.addition : Palette.conflict) : Color.primary.opacity(0.12)
        let pad: CGFloat = tightPills ? Spacing.s : Spacing.l
        HStack(spacing: 0) {
            HStack(spacing: Spacing.s) {
                Image(systemName: resolved ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .appFont(.label, .semibold)
                    .foregroundStyle(resolved ? Palette.addition : Palette.conflict)
                Text(tightPills ? "#\(hunkNumber)" : "Conflict \(hunkNumber)")
                    .appFont(.label, .semibold)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if let badge = resolutionBadge {
                    Text(badge)
                        .appFont(.nano, .bold, design: .rounded)
                        .foregroundStyle(Palette.onFill)
                        .padding(.horizontal, 5)
                        .frame(height: 14)
                        .background(Palette.addition, in: Capsule())
                }
                Spacer(minLength: Spacing.xs)
                HunkInlinePill(title: compactPills ? nil : "Compare", symbol: "arrow.left.and.right",
                               active: model.popoverHunk == hunk, tint: .secondary) {
                    model.setCurrent(hunk)
                    model.popoverHunk = hunk
                }
                .help("Compare this conflict with the common ancestor")
            }
            .padding(.horizontal, pad)
            .frame(width: colW, height: 26)
            .clipped()

            connectorDivider

            HStack(spacing: tightPills ? 3 : Spacing.xs) {
                HunkInlinePill(title: compactPills ? "A" : "Take A", active: resolution == .ours, tint: Palette.mergeOurs) {
                    model.setCurrent(hunk)
                    model.resolve(hunk, as: .ours)
                }
                .help("Take A (ours) for this conflict")

                HunkInlinePill(title: compactPills ? "B" : "Take B", active: resolution == .theirs, tint: Palette.mergeTheirs) {
                    model.setCurrent(hunk)
                    model.resolve(hunk, as: .theirs)
                }
                .help("Take B (theirs) for this conflict")

                if !fileLevel {
                    HunkInlinePill(title: compactPills ? "A+B" : "Both",
                                   active: resolution == .oursThenTheirs || resolution == .theirsThenOurs, tint: Palette.accent) {
                        model.setCurrent(hunk)
                        model.resolve(hunk, as: .oursThenTheirs)
                    }
                    .help("Take A, then B for this conflict")
                }

                if canTakeBase {
                    HunkInlinePill(title: tightPills ? nil : "Base", symbol: tightPills ? "clock.arrow.circlepath" : nil,
                                   active: resolution == .base, tint: .secondary) {
                        model.setCurrent(hunk)
                        model.resolve(hunk, as: .base)
                    }
                    .help("Take common ancestor (BASE)")
                }

                if resolved {
                    HunkInlinePill(symbol: "arrow.uturn.backward", active: false, tint: .secondary) {
                        model.setCurrent(hunk)
                        model.resolve(hunk, as: .unresolved)
                    }
                    .help("Mark this conflict unresolved again")
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, pad)
            .frame(width: colW, height: 26)
            .clipped()

            connectorDivider

            HStack(spacing: Spacing.s) {
                if let branch = theirsBranch {
                    Text(branch)
                        .appFont(.label)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if isCurrent && !compactPills {
                    Text("Focused")
                        .appFont(.nano, .semibold)
                        .foregroundStyle(resolved ? Palette.addition : Palette.conflict)
                        .padding(.horizontal, 6)
                        .frame(height: 14)
                        .background((resolved ? Palette.addition : Palette.conflict).opacity(0.14), in: Capsule())
                }
            }
            .padding(.horizontal, pad)
            .frame(width: colW, height: 26)
            .clipped()
        }
        .frame(width: colW * 3 + conn * 2, height: 26, alignment: .leading)
        .background(resolved ? Palette.resolvedBG : Palette.conflictBG)
        .overlay(alignment: .top) {
            Rectangle().fill(topBorder).frame(height: isCurrent ? 1.5 : 1)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(columnDividerColor).frame(height: 1)
        }
    }

    private var connectorDivider: some View {
        HStack(spacing: 0) {
            Rectangle().fill(columnDividerColor).frame(width: 1)
            Spacer(minLength: 0)
            Rectangle().fill(columnDividerColor).frame(width: 1)
        }
        .frame(width: conn, height: 26)
    }
}

private struct HunkMarkerButton: View {
    let model: MergeResolverModel
    let hunk: Int
    let resolved: Bool
    @State private var isHovered = false

    var body: some View {
        Button {
            model.setCurrent(hunk)
            model.popoverHunk = hunk
        } label: {
            ZStack {
                Circle()
                    .fill(resolved ? Palette.addition : Palette.conflict)
                    .brightness(isHovered ? 0.08 : 0)
                if resolved {
                    Image(systemName: "checkmark").appFont(.mini, .heavy).foregroundStyle(Palette.onFill)
                } else {
                    Text("!").appFont(.caption, .heavy, design: .rounded).foregroundStyle(.black.opacity(0.75))
                }
            }
            .frame(width: 18, height: 18)
            .overlay(
                Circle()
                    .strokeBorder(.primary.opacity(isHovered ? 0.35 : 0), lineWidth: 1)
            )
        }
        .buttonStyle(InteractivePillButtonStyle())
        .onHover { isHovered = $0 }
        .pointingHandCursor()
        .help("Compare this conflict with the common ancestor")
        .popover(isPresented: Binding(get: { model.popoverHunk == hunk },
                                      set: { if !$0 && model.popoverHunk == hunk { model.popoverHunk = nil } }),
                 arrowEdge: .trailing) {
            if let h = model.session?.hunks.first(where: { $0.id == hunk }) {
                HunkComparePopover(model: model, hunk: h)
            }
        }
    }
}

private struct HunkInlinePill: View {
    var title: String? = nil
    var symbol: String? = nil
    let active: Bool
    let tint: Color
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                if let symbol {
                    Image(systemName: symbol).appFont(.nano, .bold)
                }
                if let title {
                    Text(title).appFont(.label, .semibold)
                }
            }
            .foregroundStyle(active ? Palette.onFill : (isHovered ? .primary : tint))
            .padding(.horizontal, title == nil ? Spacing.s : Spacing.m)
            .frame(height: 18)
            .background(
                active ? tint : tint.opacity(isHovered ? 0.24 : 0.13),
                in: Capsule()
            )
            .overlay(
                Capsule()
                    .strokeBorder(tint.opacity(active ? 0 : (isHovered ? 0.55 : 0.25)), lineWidth: 1)
            )
        }
        .buttonStyle(InteractivePillButtonStyle())
        .onHover { isHovered = $0 }
        .pointingHandCursor()
    }
}

struct InteractivePillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.94 : 1.0)
            .opacity(configuration.isPressed ? 0.78 : 1.0)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

/// Small square button shown in the gutter of a hunk's first row.
struct HunkActionButton: View {
    let symbol: String
    let help: String
    let active: Bool
    var tint: Color = Palette.accent
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).appFont(.mini, .heavy)
                .foregroundStyle(active ? Palette.onFill : tint)
                .frame(width: 18, height: 18)
                .background(active ? tint : tint.opacity(isHovered ? 0.28 : 0.14),
                            in: Circle())
                .overlay(
                    Circle()
                        .strokeBorder(tint.opacity(active ? 0 : (isHovered ? 0.55 : 0.22)), lineWidth: 1)
                )
        }
        .buttonStyle(InteractivePillButtonStyle())
        .onHover { isHovered = $0 }
        .pointingHandCursor()
        .help(help)
    }
}

/// Right-click menu on any row of a hunk: every way to resolve it.
struct HunkContextMenu: View {
    let model: MergeResolverModel
    let hunk: Int

    var body: some View {
        let fileLevel = model.session?.fileLevel != nil
        let res = model.session?.resolution(hunk) ?? .unresolved
        Button("Take A (ours)") { apply(.ours) }
        Button("Take B (theirs)") { apply(.theirs) }
        if !fileLevel {
            Button("Take A, then B") { apply(.oursThenTheirs) }
            Button("Take B, then A") { apply(.theirsThenOurs) }
        }
        if model.canTakeBase(hunk) { Button("Take Base (common ancestor)") { apply(.base) } }
        if res != .unresolved {
            Divider()
            Button("Mark Unresolved") { apply(.unresolved) }
        }
    }

    private func apply(_ r: ConflictResolution) {
        model.setCurrent(hunk)
        model.resolve(hunk, as: r)
    }
}

// MARK: - Manual edit mode

struct MergeEditPanes: View {
    @Bindable var model: MergeResolverModel
    let session: MergeFileSession
    let colW: CGFloat
    let conn: CGFloat
    @Environment(\.appearance) private var appearance

    var body: some View {
        HStack(spacing: 0) {
            FlatPane(lines: session.parsed.lines(side: .ours)).frame(width: colW)
            Divider().frame(width: conn)
            TextEditor(text: $model.editText)
                .font(appearance.swiftUICodeFont())
                .scrollContentBackground(.hidden)
                .padding(.horizontal, 6)
                .background(Palette.accent.opacity(0.05))
                .frame(width: colW)
            Divider().frame(width: conn)
            FlatPane(lines: session.parsed.lines(side: .theirs)).frame(width: colW)
        }
    }
}

private struct FlatPane: View {
    let lines: [String]
    @Environment(\.appearance) private var appearance

    var body: some View {
        let rowHeight = max(MergeMetrics.rowHeight, appearance.codeLineMetrics().rowHeight + 1)
        ScrollView(.vertical) {
            LazyVStack(spacing: 0) {
                ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                    HStack(spacing: 0) {
                        Text(String(i + 1)).font(appearance.swiftUIGutterFont()).foregroundStyle(.tertiary)
                            .frame(width: MergeMetrics.numberWidth - 8, alignment: .trailing)
                        Text(appearance.expandTabs(l))
                            .font(appearance.swiftUICodeFont())
                            .tracking(appearance.codeLetterSpacing)
                            .lineLimit(1)
                            .padding(.leading, 12)
                        Spacer(minLength: 0)
                    }
                    .frame(height: rowHeight)
                }
            }
        }
    }
}

// MARK: - Compare popover

struct HunkComparePopover: View {
    let model: MergeResolverModel
    let hunk: ConflictHunk
    @State private var side: MergeSide = .theirs
    @Environment(\.appearance) private var appearance

    private var other: [String] { side == .ours ? hunk.ours : hunk.theirs }

    var body: some View {
        let h = model.header
        let sha = side == .ours ? h?.oursSHA : h?.theirsSHA
        let branch = side == .ours ? h?.oursBranch : h?.theirsBranch
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                Text("BASE").appFont(.mini, .bold, design: .rounded).foregroundStyle(Palette.onFill).padding(.horizontal, 5).frame(height: 16).background(Color.gray, in: RoundedRectangle(cornerRadius: Radius.badge, style: .continuous))
                Text("vs").foregroundStyle(.secondary)
                SideMarker(label: side == .ours ? "A" : "B",
                           color: side == .ours ? Palette.mergeOurs : Palette.mergeTheirs).fixedSize()
                Text("On branch \(branch ?? "—") (\(MergeHeaderInfo.shortSHA(sha)))")
                    .appFont(.control, .medium)
                Spacer(minLength: 8)
                Picker("", selection: $side) {
                    Text("A").tag(MergeSide.ours)
                    Text("B").tag(MergeSide.theirs)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 70)
            }
            HStack(alignment: .top, spacing: 8) {
                miniPane(title: "BASE", lines: hunk.base, against: other, tint: Palette.deletionBG)
                miniPane(title: side == .ours ? "A" : "B", lines: other, against: hunk.base ?? [], tint: Palette.additionBG)
            }
            HStack {
                if hunk.base == nil {
                    Text("Common ancestor text isn't available for this conflict.")
                        .appFont(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Compare Entire Files") {
                    model.popoverHunk = nil
                    if let path = model.selectedPath {
                        model.store.openDiff(.compare(a: "HEAD", b: "MERGE_HEAD", path: path))
                    }
                }
                .glassButtonStyle()
                .pointingHandCursor()
            }
        }
        .padding(14)
        .frame(width: 560)
    }

    private func miniPane(title: String, lines: [String]?, against: [String], tint: Color) -> some View {
        let set = Set(against)
        return VStack(alignment: .leading, spacing: 0) {
            Text(title).appFont(.label, .bold).foregroundStyle(.secondary).padding(.bottom, 4)
            ScrollView([.vertical, .horizontal]) {
                VStack(alignment: .leading, spacing: 0) {
                    if let lines {
                        if lines.isEmpty {
                            Text("(empty)").font(appearance.swiftUICodeFont()).foregroundStyle(.secondary).italic()
                        }
                        ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                            let expanded = appearance.expandTabs(l)
                            Text(expanded.isEmpty ? " " : expanded)
                                .font(appearance.swiftUICodeFont(size: max(10, CGFloat(appearance.codeFontSize) - 1)))
                                .lineLimit(1)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(set.contains(l) ? Color.clear : tint)
                        }
                    } else {
                        Text("(unavailable)").font(appearance.swiftUICodeFont()).foregroundStyle(.secondary).italic()
                    }
                }
                .padding(6)
            }
            .frame(height: 170)
            .background(Palette.surface, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(.quaternary))
        }
        .frame(maxWidth: .infinity)
    }
}
