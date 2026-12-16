import SwiftUI

private enum PaneSide { case ours, result, theirs }

private let columnDividerColor = Color.primary.opacity(0.08)

// MARK: - Breadcrumbs

struct MergeBreadcrumbs: View {
    let model: MergeResolverModel
    let colW: CGFloat
    let conn: CGFloat

    var body: some View {
        let path = model.selectedPath ?? ""
        let crumbs = path.replacingOccurrences(of: "/", with: " › ")
        HStack(spacing: 0) {
            bar(marker: "A", color: Palette.mergeOurs, path: crumbs, note: "Version from \(model.header?.oursBranch ?? "ours")")
                .frame(width: colW)
            connectorSpacer
            HStack(spacing: Spacing.s) {
                Image(systemName: "arrow.triangle.merge").foregroundStyle(Palette.accent)
                Text(crumbs).lineLimit(1).truncationMode(.head)
                if model.isEditing { Text("Editing").appFont(.label, .semibold).foregroundStyle(Palette.warning) }
            }
            .appFont(.detail)
            .padding(.horizontal, Spacing.l)
            .frame(width: colW, height: 26, alignment: .leading)
            connectorSpacer
            bar(marker: "B", color: Palette.mergeTheirs, path: crumbs, note: "Version from \(model.header?.theirsBranch ?? "theirs")")
                .frame(width: colW)
        }
        .frame(height: 26)
        .background(Palette.surface)
    }

    private var connectorSpacer: some View {
        HStack(spacing: 0) {
            Rectangle().fill(columnDividerColor).frame(width: 1)
            Spacer(minLength: 0)
            Rectangle().fill(columnDividerColor).frame(width: 1)
        }
        .frame(width: conn, height: 26)
    }

    private func bar(marker: String, color: Color, path: String, note: String) -> some View {
        HStack(spacing: Spacing.s) {
            SideMarker(label: marker, color: color)
            Text(path).lineLimit(1).truncationMode(.head)
            Text(note).foregroundStyle(.secondary).lineLimit(1)
            Spacer(minLength: 0)
        }
        .appFont(.detail)
        .padding(.horizontal, Spacing.l)
        .frame(height: 26)
    }
}

// MARK: - Aligned rows

struct MergeRowsScroll: View {
    let model: MergeResolverModel
    let colW: CGFloat
    let conn: CGFloat

    var body: some View {
        let session = model.session
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVStack(spacing: 0) {
                    ForEach(model.layout.rows) { row in
                        MergeRowView(model: model, row: row, colW: colW, conn: conn,
                                     isCurrent: row.hunk != nil && row.hunk == model.currentHunk,
                                     resolved: row.hunk.map { (session?.resolution($0) ?? .unresolved) != .unresolved } ?? false)
                            .id(row.id)
                    }
                }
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

struct MergeRowView: View {
    let model: MergeResolverModel
    let row: MergeRow
    let colW: CGFloat
    let conn: CGFloat
    let isCurrent: Bool
    let resolved: Bool
    @Environment(\.appearance) private var appearance

    private var inHunk: Bool { row.hunk != nil }
    private var dim: Double { inHunk && !isCurrent ? 0.72 : 1 }
    private var accentColor: Color { resolved ? Palette.addition : Palette.conflict }
    private var rowHeight: CGFloat { max(MergeMetrics.rowHeight, appearance.codeLineMetrics().rowHeight + 1) }

    var body: some View {
        VStack(spacing: 0) {
            if row.firstOfHunk, let h = row.hunk {
                HunkHeaderBar(model: model, hunk: h, colW: colW, conn: conn, isCurrent: isCurrent, resolved: resolved)
            }
            HStack(spacing: 0) {
                cell(row.a, side: .ours)
                connector(leading: true)
                cell(row.r, side: .result)
                connector(leading: false)
                cell(row.b, side: .theirs)
            }
            .frame(height: rowHeight)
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
            HStack(spacing: 0) {
                Rectangle()
                    .fill(bar.opacity(dim))
                    .frame(width: 2.5)
                Text(c?.number.flatMap { $0 > 0 ? String($0) : nil } ?? "")
                    .font(appearance.swiftUIGutterFont()).foregroundStyle(.tertiary)
                    .frame(width: MergeMetrics.numberWidth - 10, alignment: .trailing)
                Text(appearance.expandTabs(c?.text ?? ""))
                    .font(appearance.swiftUICodeFont())
                    .tracking(appearance.codeLetterSpacing)
                    .italic(c?.kind == .placeholder)
                    .foregroundStyle(c?.kind == .placeholder ? AnyShapeStyle(.secondary)
                                     : c?.kind == .marker ? AnyShapeStyle(Palette.conflict) : AnyShapeStyle(.primary))
                    .lineLimit(1)
                    .padding(.leading, 10)
                Spacer(minLength: 0)
            }
            .frame(width: colW, height: rowHeight, alignment: .leading)
            .background(bg.opacity(dim))
            .clipped()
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
                title: "Current · \(c.text.isEmpty ? (model.header?.oursBranch ?? "HEAD") : c.text)",
                rawMarker: "<<<<<<<",
                bg: Palette.mergeOursHeaderBG
            )
        case .markerBase:
            markerBanner(
                tag: "BASE",
                tagColor: .secondary,
                title: c.text.isEmpty ? "Common ancestor" : c.text,
                rawMarker: "|||||||",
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
                title: "Incoming · \(c.text.isEmpty ? (model.header?.theirsBranch ?? "theirs") : c.text)",
                rawMarker: ">>>>>>>",
                bg: Palette.mergeTheirsHeaderBG
            )
        default:
            EmptyView()
        }
    }

    private func markerBanner(tag: String, tagColor: Color, title: String, rawMarker: String, bg: Color) -> some View {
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
            Text(rawMarker)
                .appFont(.nano, .medium, design: .monospaced)
                .foregroundStyle(.tertiary)
                .padding(.trailing, Spacing.m)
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

    private var resolution: ConflictResolution {
        row.hunk.flatMap { model.session?.resolution($0) } ?? .unresolved
    }

    private func connector(leading: Bool) -> some View {
        ZStack {
            if inHunk {
                Rectangle().fill(resolved ? Palette.resolvedBG : Palette.conflictBG)
                if row.firstOfHunk, let h = row.hunk {
                    HStack(spacing: 3) {
                        if leading {
                            HunkMarkerButton(model: model, hunk: h, resolved: resolved)
                            HunkActionButton(
                                symbol: "arrow.right",
                                help: "Take A (ours) for this conflict",
                                active: resolution == .ours || resolution == .oursThenTheirs,
                                tint: Palette.mergeOurs
                            ) {
                                model.setCurrent(h); model.resolve(h, as: .ours)
                            }
                        } else {
                            HunkActionButton(
                                symbol: "arrow.left",
                                help: "Take B (theirs) for this conflict",
                                active: resolution == .theirs || resolution == .theirsThenOurs,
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

    private var resolution: ConflictResolution {
        model.session?.resolution(hunk) ?? .unresolved
    }

    private var hunkNumber: Int {
        (model.session?.hunks.firstIndex(where: { $0.id == hunk }) ?? hunk) + 1
    }

    private var fileLevel: Bool { model.session?.fileLevel != nil }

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
        HStack(spacing: 0) {
            HStack(spacing: Spacing.s) {
                Image(systemName: resolved ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .appFont(.label, .semibold)
                    .foregroundStyle(resolved ? Palette.addition : Palette.conflict)
                Text("Conflict \(hunkNumber)")
                    .appFont(.label, .semibold)
                    .foregroundStyle(.primary)
                if let badge = resolutionBadge {
                    Text(badge)
                        .appFont(.nano, .bold, design: .rounded)
                        .foregroundStyle(Palette.onFill)
                        .padding(.horizontal, 5)
                        .frame(height: 14)
                        .background(Palette.addition, in: Capsule())
                }
                Spacer(minLength: Spacing.xs)
                HunkInlinePill(title: "Compare", symbol: "arrow.left.and.right", active: model.popoverHunk == hunk, tint: .secondary) {
                    model.setCurrent(hunk)
                    model.popoverHunk = hunk
                }
                .help("Compare this conflict with the common ancestor")
            }
            .padding(.horizontal, Spacing.l)
            .frame(width: colW, height: 26)

            connectorDivider

            HStack(spacing: Spacing.xs) {
                HunkInlinePill(title: "Take A", active: resolution == .ours, tint: Palette.mergeOurs) {
                    model.setCurrent(hunk)
                    model.resolve(hunk, as: .ours)
                }
                .help("Take A (ours) for this conflict")

                HunkInlinePill(title: "Take B", active: resolution == .theirs, tint: Palette.mergeTheirs) {
                    model.setCurrent(hunk)
                    model.resolve(hunk, as: .theirs)
                }
                .help("Take B (theirs) for this conflict")

                if !fileLevel {
                    HunkInlinePill(title: "Both", active: resolution == .oursThenTheirs || resolution == .theirsThenOurs, tint: Palette.accent) {
                        model.setCurrent(hunk)
                        model.resolve(hunk, as: .oursThenTheirs)
                    }
                    .help("Take A, then B for this conflict")
                }

                if model.canTakeBase(hunk) {
                    HunkInlinePill(title: "Base", active: resolution == .base, tint: .secondary) {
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
            .padding(.horizontal, Spacing.l)
            .frame(width: colW, height: 26)

            connectorDivider

            HStack(spacing: Spacing.s) {
                if let branch = model.header?.theirsBranch {
                    Text(branch)
                        .appFont(.label)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if isCurrent {
                    Text("Focused")
                        .appFont(.nano, .semibold)
                        .foregroundStyle(resolved ? Palette.addition : Palette.conflict)
                        .padding(.horizontal, 6)
                        .frame(height: 14)
                        .background((resolved ? Palette.addition : Palette.conflict).opacity(0.14), in: Capsule())
                }
            }
            .padding(.horizontal, Spacing.l)
            .frame(width: colW, height: 26)
        }
        .frame(height: 26)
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
