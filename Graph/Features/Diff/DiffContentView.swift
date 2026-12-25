import SwiftUI
import AppKit

// MARK: - Public embeddable view

/// Embeddable diff (no history panel). Used by the Changes screen.
struct DiffContentView: View {
    let repo: GitRepository
    let source: DiffSource
    let refreshToken: String
    var findTriggerToken: Int = 0
    let showBlame: Binding<Bool>?
    var isFindPresented: Binding<Bool>? = nil
    var fileID: String? = nil
    var changesSession: ChangesSessionState? = nil
    let hunkActions: ((HunkAction, HunkEntry, String) -> Void)?
    let lineActions: ((HunkAction, RawHunk, IndexSet, String) -> Void)?
    @State private var model: DiffViewModel

    /// - Parameters:
    ///   - hunkActions: when set, working-copy diffs show Stage / Unstage / Discard buttons per hunk and call this
    ///     with the action, the hunk and the file path.
    ///   - refreshToken: changing it reloads the diff in place (scroll position is kept).
    init(repo: GitRepository, source: DiffSource, refreshToken: String = "",
         findTriggerToken: Int = 0, showBlame: Binding<Bool>? = nil,
         isFindPresented: Binding<Bool>? = nil,
         fileID: String? = nil,
         changesSession: ChangesSessionState? = nil,
         hunkActions: ((HunkAction, HunkEntry, String) -> Void)? = nil,
         lineActions: ((HunkAction, RawHunk, IndexSet, String) -> Void)? = nil) {
        self.repo = repo
        self.source = source
        self.refreshToken = refreshToken
        self.findTriggerToken = findTriggerToken
        self.showBlame = showBlame
        self.isFindPresented = isFindPresented
        self.fileID = fileID
        self.changesSession = changesSession
        self.hunkActions = hunkActions
        self.lineActions = lineActions
        // Nothing may load here: this runs on every evaluation of the parent's body, and `State` drops all but the
        // first model. Loading from a dropped one also made the parent observe it, so its progress re-evaluated the
        // parent, which made another one, starting git without end.
        let m = DiffViewModel(repo: repo, source: source, hunkEditing: hunkActions != nil,
                              showBlame: showBlame?.wrappedValue ?? false)
        m.hunkHandler = hunkActions
        m.lineHandler = lineActions
        _model = State(initialValue: m)
    }

    private struct SessionBindKey: Equatable {
        let repoURL: URL
        let source: DiffSource
        let fileID: String?
        let refreshToken: String
        let sessionID: ObjectIdentifier?
    }

    private var sessionBindKey: SessionBindKey {
        SessionBindKey(
            repoURL: repo.url,
            source: source,
            fileID: fileID,
            refreshToken: refreshToken,
            sessionID: changesSession.map(ObjectIdentifier.init)
        )
    }

    private var isFindBarVisible: Bool {
        model.isFindPresented && !model.isShowingVisualOrBinary
    }

    var body: some View {
        DiffBody(model: model, embedded: true, loadsOnAppear: changesSession == nil)
            .onAppear {
                isFindPresented?.wrappedValue = isFindBarVisible
                if let changesSession {
                    model.bindSession(repo: repo, source: source, fileID: fileID, refreshToken: refreshToken, changesSession: changesSession)
                }
            }
            .onChange(of: sessionBindKey) { _, _ in
                model.hunkHandler = hunkActions
                model.lineHandler = lineActions
                if let changesSession {
                    model.bindSession(repo: repo, source: source, fileID: fileID, refreshToken: refreshToken, changesSession: changesSession)
                } else if model.source != source || model.repo.url != repo.url {
                    model.setSource(source, repo: repo)
                } else {
                    model.reloadSoon()
                }
            }
            // Keep the header and the diff toolbar in sync, including restored per-file state in Changes.
            .onChange(of: showBlame?.wrappedValue) { _, enabled in
                if let enabled, enabled != model.showBlame { model.showBlame = enabled }
            }
            .onChange(of: model.showBlame) { _, enabled in
                if let showBlame, enabled != showBlame.wrappedValue { showBlame.wrappedValue = enabled }
            }
            .onChange(of: findTriggerToken) { _, _ in model.openFind() }
            .onChange(of: isFindBarVisible) { _, visible in isFindPresented?.wrappedValue = visible }
            .onChange(of: isFindPresented?.wrappedValue) { _, presented in
                if presented == false, model.isFindPresented {
                    model.closeFind()
                }
            }
            .onDisappear {
                isFindPresented?.wrappedValue = false
                model.saveCurrentSessionState()
            }
    }
}

// MARK: - Metrics

struct DiffMetrics: Equatable {
    static let blameGutterWidth: CGFloat = 176
    static let wrapTrailing: CGFloat = 6
    static let foldHeight: CGFloat = 28
    /// Default single-character advance width (kept for callers/tests without a custom `AppearanceSnapshot`).
    static let charWidth: CGFloat = {
        let font = NSFont.monospacedSystemFont(ofSize: CodeFont.size, weight: .regular)
        return ("M" as NSString).size(withAttributes: [.font: font]).width
    }()

    let appearance: AppearanceSnapshot
    let fontSize: CGFloat
    let nsCodeFont: NSFont
    let nsGutterFont: NSFont
    let nsBlameFont: NSFont
    let nsBlameHighlightFont: NSFont
    let nsMarkerFont: NSFont
    let charWidth: CGFloat
    let wrapLineHeight: CGFloat
    let rowHeight: CGFloat
    let ligatureValue: Int
    let letterSpacing: CGFloat
    let connectorWidth: CGFloat = 44
    let markerWidth: CGFloat
    let bracketWidth: CGFloat = 16
    let gutterWidth: CGFloat

    init(document: DiffDocument, appearance: AppearanceSnapshot = .default) {
        self.appearance = appearance
        self.fontSize = CGFloat(appearance.codeFontSize)
        let codeFont = appearance.resolveNSCodeFont()
        let gutterFont = appearance.resolveNSGutterFont()
        let blameSize = appearance.scaledSize(for: .caption)

        self.nsCodeFont = codeFont
        self.nsGutterFont = gutterFont
        self.nsBlameFont = NSFont.systemFont(ofSize: blameSize, weight: .regular)
        self.nsBlameHighlightFont = NSFont.systemFont(ofSize: blameSize, weight: .medium)
        self.nsMarkerFont = NSFont.monospacedSystemFont(ofSize: gutterFont.pointSize, weight: .bold)

        let kern = CGFloat(appearance.codeLetterSpacing)
        self.letterSpacing = kern
        self.ligatureValue = appearance.codeLigatures ? 1 : 0

        let rawAdvance = ("M" as NSString).size(withAttributes: [.font: codeFont]).width
        self.charWidth = max(4, rawAdvance + kern)

        let (wrapH, rowH) = appearance.codeLineMetrics(for: codeFont)
        self.wrapLineHeight = wrapH
        self.rowHeight = rowH

        self.markerWidth = max(14, ceil(gutterFont.pointSize * 1.25))

        let digits = max(3, String(document.maxLineNumber).count)
        let digitWidth = max(7, ceil(("8" as NSString).size(withAttributes: [.font: gutterFont]).width))
        self.gutterWidth = CGFloat(digits) * digitWidth + 12
    }

    static func == (lhs: DiffMetrics, rhs: DiffMetrics) -> Bool {
        lhs.appearance == rhs.appearance
            && lhs.gutterWidth == rhs.gutterWidth
            && lhs.rowHeight == rhs.rowHeight
            && lhs.wrapLineHeight == rhs.wrapLineHeight
    }

    static func nsColor(_ kind: DiffChangeKind) -> NSColor {
        switch kind {
        case .added: Palette.additionNS
        case .deleted: Palette.deletionNS
        case .modified: Palette.modificationNS
        }
    }
}

// MARK: - Body (breadcrumbs + content + bottom bar)

struct DiffBody: View {
    @Bindable var model: DiffViewModel
    var embedded: Bool
    /// False when the owner starts loading itself.
    var loadsOnAppear = true
    @AppStorage(SyntaxSettings.enabledKey) private var syntaxEnabled = true
    @Environment(\.appearance) private var appearance

    var body: some View {
        VStack(spacing: 0) {
            DiffBreadcrumbBar(model: model)
            Divider()
            if model.showBlame, let error = model.blameError, !model.isShowingVisualOrBinary {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary).padding(6)
            }
            if model.isFindPresented && !model.isShowingVisualOrBinary {
                DiffFindBar(model: model)
                Divider()
            }
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !model.isShowingVisualOrBinary {
                Divider()
                DiffBottomBar(model: model, showsModePicker: embedded)
            }
        }
        .background(Palette.surface)
        .onAppear { if loadsOnAppear { model.start() } }
        .onChange(of: syntaxEnabled) { _, _ in model.reload(keepPosition: true) }
        .onChange(of: appearance.codeTabWidth) { _, _ in model.reload(keepPosition: true) }
    }

    @ViewBuilder
    private var content: some View {
        switch model.result {
        case nil:
            ProgressView().controlSize(.small)
        case .binary(let payload):
            if payload.kind.supportsVisualDiff {
                ImageDiffView(model: model, payload: payload, showsSVGToggle: false)
            } else {
                BinaryPreviewView(model: model, payload: payload)
            }
        case .svg(let doc, let a, let b, let payload):
            if model.svgDisplayMode == .visual {
                ImageDiffView(model: model, payload: payload, showsSVGToggle: true)
            } else {
                textDocumentView(doc: doc, a: a, b: b)
            }
        case .submodule(let payload):
            SubmoduleDiffView(model: model, payload: payload)
        case .notFound:
            ContentUnavailableView("File Not Found", systemImage: "questionmark.folder",
                                   description: Text("\(model.sideB.path) doesn't exist in either revision."))
        case .failed(let msg):
            ContentUnavailableView("Couldn't Load Diff", systemImage: "exclamationmark.triangle", description: Text(msg))
        case .document(let doc, let a, let b):
            textDocumentView(doc: doc, a: a, b: b)
        }
    }

    @ViewBuilder
    private func textDocumentView(doc: DiffDocument, a: DiffSideInfo, b: DiffSideInfo) -> some View {
        if doc.sideBySide.rows.isEmpty {
            ContentUnavailableView(a.exists || b.exists ? "Empty File" : "No Content", systemImage: "doc",
                                   description: Text(emptyDescription(a: a, b: b)))
        } else {
            DiffRowsView(model: model, document: doc, version: model.resultVersion)
                .overlay(alignment: .top) {
                    if doc.isIdentical {
                        Label("No differences between A and B", systemImage: "equal.circle")
                            .appFont(.control)
                            .padding(.horizontal, 12).padding(.vertical, 6)
                            .glassCapsule()
                            .padding(.top, 10)
                    }
                }
                .overlay(alignment: .topTrailing) {
                    if model.isLoading { ProgressView().controlSize(.small).padding(10) }
                }
        }
    }

    private func emptyDescription(a: DiffSideInfo, b: DiffSideInfo) -> String {
        if !a.exists { return "New empty file." }
        if !b.exists { return "Deleted empty file." }
        return "Both revisions of this file are empty."
    }
}

// MARK: - Rows

struct DiffRowsView: View {
    let model: DiffViewModel
    let document: DiffDocument
    let version: Int
    var isFilePreview = false
    @Environment(\.appearance) private var appearance

    var body: some View {
        let mode = model.mode
        let metrics = DiffMetrics(document: document, appearance: appearance)
        let blameWidth: CGFloat = model.showBlame ? DiffMetrics.blameGutterWidth : 0
        let snapshot = DiffTableSnapshot(document: document, version: version, mode: mode,
                                         expanded: model.expanded, wrap: model.wrapLines,
                                         horizontalOffset: model.horizontalOffset, currentChange: model.currentChange,
                                         scrollRequest: model.scrollRequest,
                                         scrollRestoreToken: model.scrollRestoreToken,
                                         restoredScrollY: model.restoredScrollY,
                                         hunkEntries: model.hunkEntries,
                                         findResult: model.findResult, activeMatch: model.activeFindMatch,
                                         rowScrollTarget: model.rowScrollTarget,
                                         selectedLines: model.selectedLines,
                                         isFilePreview: isFilePreview,
                                         showBlame: model.showBlame,
                                         blameDocument: model.blameDocument,
                                         blameDates: model.blameDates,
                                         blameTargetSide: model.blameTargetSide,
                                         blameVersion: model.blameVersion,
                                         appearance: appearance)
        // Rows are width-agnostic and drawn by AppKit: there is no `GeometryReader` here, so resizing the pane
        // (sidebar open / close, window drag) repaints the visible rows without re-running this body.
        DiffTableView(snapshot: snapshot, model: model)
            .background(HorizontalWheelReader { dx in
                guard !model.wrapLines else { return }
                let maxOffset = maxHorizontalOffset(viewportWidth: viewport.width, mode: mode, metrics: metrics, blameWidth: blameWidth)
                model.horizontalOffset = min(maxOffset, max(0, model.horizontalOffset - dx))
            })
            .overlay(alignment: .bottom) {
                if !model.wrapLines {
                    DiffHorizontalScroller(model: model) { width in
                        maxHorizontalOffset(viewportWidth: width, mode: mode, metrics: metrics, blameWidth: blameWidth)
                    }
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
                viewport.width = w
                let maxOffset = maxHorizontalOffset(viewportWidth: w, mode: mode, metrics: metrics, blameWidth: blameWidth)
                if model.horizontalOffset > maxOffset {
                    // Hop out of the layout pass before touching observable state.
                    Task { @MainActor in model.horizontalOffset = min(model.horizontalOffset, maxOffset) }
                }
            }
            .onChange(of: mode) { _, newMode in
                let maxOffset = maxHorizontalOffset(viewportWidth: viewport.width, mode: newMode, metrics: metrics, blameWidth: blameWidth)
                if model.horizontalOffset > maxOffset { model.horizontalOffset = maxOffset }
            }
    }

    /// The scroll view's live width. A plain reference: updating it must not invalidate the body.
    private final class Viewport { var width: CGFloat = 0 }
    @State private var viewport = Viewport()

    private func maxHorizontalOffset(viewportWidth: CGFloat, mode: DiffViewMode, metrics: DiffMetrics, blameWidth: CGFloat) -> CGFloat {
        let codeWidth: CGFloat
        if mode == .sideBySide {
            codeWidth = (viewportWidth - metrics.connectorWidth - blameWidth) / 2 - metrics.gutterWidth - metrics.markerWidth
        } else {
            codeWidth = viewportWidth - blameWidth - 2 * metrics.gutterWidth - metrics.markerWidth - metrics.bracketWidth
        }
        return max(0, CGFloat(document.maxLineLength) * metrics.charWidth + 40 - codeWidth)
    }
}

enum DiffPaneSide { case a, b }

// MARK: - Breadcrumbs

struct DiffBreadcrumbBar: View {
    let model: DiffViewModel
    @Environment(\.appearance) private var appearance

    var body: some View {
        HStack(spacing: 0) {
            crumb(label: "A", side: model.sideA, info: model.infoA, active: false)
            Divider()
            crumb(label: "B", side: model.sideB, info: model.infoB, active: true)
        }
        .frame(height: max(30, ceil(appearance.scaledSize(for: .control) * 2.2)))
        .background(Palette.surface)
    }

    private func crumb(label: String, side: DiffSide, info: DiffSideInfo?, active: Bool) -> some View {
        HStack(spacing: 7) {
            SideMarker(label: label, active: true, color: active ? Palette.accent : Color.secondary)
            Text(pathText(side))
                .lineLimit(1)
                .truncationMode(.head)
                .help("\(side.path) — \(side.revision.label)")
            if let info, !info.exists {
                Text(label == "A" ? "Not present (new file)" : "Not present (deleted)")
                    .appFont(.micro, .medium)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6).padding(.vertical, 1)
                    .background(Color.secondary.opacity(0.12), in: Capsule())
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity)
    }

    private func pathText(_ side: DiffSide) -> AttributedString {
        let controlSize = appearance.scaledSize(for: .control)
        let microSize = appearance.scaledSize(for: .micro)
        let captionSize = appearance.scaledSize(for: .caption)
        var s = AttributedString()
        let comps = side.path.split(separator: "/").map(String.init)
        for (i, c) in comps.enumerated() {
            var part = AttributedString(c)
            if i == comps.count - 1 {
                part.font = .system(size: controlSize, weight: .semibold)
            } else {
                part.font = .system(size: controlSize)
                part.foregroundColor = .secondary
            }
            s += part
            if i < comps.count - 1 {
                var sep = AttributedString("  ›  ")
                sep.font = .system(size: microSize)
                sep.foregroundColor = Color.secondary.opacity(0.6)
                s += sep
            }
        }
        var rev = AttributedString("  (\(side.revision.label))")
        rev.font = .system(size: captionSize, design: .monospaced)
        rev.foregroundColor = .secondary
        s += rev
        return s
    }
}

// MARK: - Bottom bar

struct DiffBottomBar: View {
    @Bindable var model: DiffViewModel
    var showsModePicker: Bool

    var body: some View {
        HStack(spacing: 8) {
            Button { model.openFind() } label: { Image(systemName: "magnifyingglass") }
                .pointingHandCursor()
                .help("Find in Diff (⌘F)")
            Toggle(isOn: $model.ignoreWhitespace) {
                Image(systemName: "text.word.spacing")
            }
            .toggleStyle(.button)
            .keyboardShortcut("i", modifiers: [.command, .option])
            .pointingHandCursor()
            .help("Ignore Whitespace (⌥⌘I)")
            Toggle(isOn: $model.wrapLines) {
                Image(systemName: "text.alignleft")
            }
            .toggleStyle(.button)
            .keyboardShortcut("w", modifiers: [.command, .option])
            .pointingHandCursor()
            .help("Wrap Lines (⌥⌘W)")
            Toggle(isOn: $model.showBlame) {
                HStack(spacing: Spacing.xs) {
                    if model.isLoadingBlame {
                        ProgressView().controlSize(.mini).scaleEffect(0.75)
                    } else {
                        Image(systemName: "person.text.rectangle")
                    }
                }
            }
            .toggleStyle(.button)
            .keyboardShortcut("b", modifiers: [.command, .option])
            .pointingHandCursor()
            .help("Toggle Blame Annotations (⌥⌘B)")
            Button { model.expandAll() } label: { Image(systemName: "rectangle.expand.vertical") }
                .pointingHandCursor()
                .help("Show All Unchanged Lines")
            Button { model.collapseAll() } label: { Image(systemName: "rectangle.compress.vertical") }
                .pointingHandCursor()
                .help("Collapse Unchanged Lines")
            if showsModePicker {
                Picker("Layout", selection: $model.mode) {
                    ForEach(DiffViewMode.allCases) { m in
                        Image(systemName: m.symbol).help(m.title).tag(m)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .pointingHandCursor()
            }
            if model.binaryPayload?.kind == .svg {
                Picker("SVG View", selection: $model.svgDisplayMode) {
                    Text("Visual").tag(SVGDisplayMode.visual)
                    Text("Code").tag(SVGDisplayMode.code)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .fixedSize()
                .pointingHandCursor()
                .help("Switch back to visual SVG preview")
            }
            Spacer()
            if showsModePicker, model.document != nil {
                Text(model.subtitle)
                    .appFont(.micro)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Divider().frame(height: 14)
            }
            Text(model.changeCount == 0 ? "No Changes" : "Change \(model.currentChange + 1) of \(model.changeCount)")
                .appFont(.detail).monospacedDigit()
                .foregroundStyle(.secondary)
            ControlGroup {
                Button { model.previousChange() } label: { Image(systemName: "chevron.up") }
                    .keyboardShortcut(.upArrow, modifiers: .option)
                    .help(showsModePicker ? "Previous Change (⌥↑)" : "Previous Change (⌥↑ / ⌘↑)")
                    .disabled(model.currentChange <= 0)
                    .pointingHandCursor(model.currentChange > 0)
                Button { model.nextChange() } label: { Image(systemName: "chevron.down") }
                    .keyboardShortcut(.downArrow, modifiers: .option)
                    .help(showsModePicker ? "Next Change (⌥↓)" : "Next Change (⌥↓ / ⌘↓)")
                    .disabled(model.currentChange >= model.changeCount - 1)
                    .pointingHandCursor(model.currentChange < model.changeCount - 1)
            }
            .fixedSize()
        }
        .controlSize(.small)
        .buttonStyle(.borderless)
        .padding(.horizontal, 10)
        .frame(height: 32)
        .background(Palette.surface)
        .background {
            // Alternate ⌘↑ / ⌘↓ shortcuts in standalone DiffWindow only (avoid hijacking TextEditor cursor keys in ChangesView).
            if !showsModePicker {
                Group {
                    Button("") { model.previousChange() }.keyboardShortcut(.upArrow, modifiers: .command)
                    Button("") { model.nextChange() }.keyboardShortcut(.downArrow, modifiers: .command)
                }
                .opacity(0)
                .frame(width: 0, height: 0)
                .accessibilityHidden(true)
            }
        }
    }
}

// MARK: - Horizontal scrolling

/// Captures horizontal scroll-wheel/trackpad deltas over its frame (both panes scroll together).
struct HorizontalWheelReader: NSViewRepresentable {
    var onDelta: (CGFloat) -> Void

    func makeNSView(context: Context) -> WheelView {
        let v = WheelView()
        v.onDelta = onDelta
        return v
    }

    func updateNSView(_ nsView: WheelView, context: Context) {
        nsView.onDelta = onDelta
    }

    static func dismantleNSView(_ nsView: WheelView, coordinator: ()) {
        nsView.removeMonitor()
    }

    final class WheelView: NSView {
        var onDelta: ((CGFloat) -> Void)?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            removeMonitor()
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let p = self.convert(event.locationInWindow, from: nil)
                guard self.bounds.contains(p) else { return event }
                return self.handle(event)
            }
        }

        /// Axis chosen by the current trackpad gesture's first movement; its momentum keeps it.
        private enum Axis { case undecided, horizontal, vertical, both }
        private var gestureAxis: Axis = .undecided

        /// Routes the horizontal part of a scroll to `onDelta` and leaves the vertical part to the table.
        /// A gesture that starts clearly along one axis stays on it, as in any macOS scroll view; one that starts
        /// diagonally pans both ways at once.
        private func handle(_ event: NSEvent) -> NSEvent? {
            let dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
            guard event.hasPreciseScrollingDeltas, event.phase != [] || event.momentumPhase != [] else {
                // Mouse wheel; Shift + wheel arrives as dx.
                guard dx != 0, abs(dx) >= abs(dy) else { return event }
                onDelta?(event.hasPreciseScrollingDeltas ? dx : dx * 8)
                return nil
            }
            if event.phase.contains(.began) || event.phase.contains(.mayBegin) { gestureAxis = .undecided }
            if gestureAxis == .undecided, dx != 0 || dy != 0 {
                if abs(dx) > 2 * abs(dy) { gestureAxis = .horizontal }
                else if abs(dy) > 2 * abs(dx) { gestureAxis = .vertical }
                else { gestureAxis = .both }
            }
            switch gestureAxis {
            case .undecided, .vertical:
                return event
            case .horizontal:
                if dx != 0 { onDelta?(dx) }
                // Let the phase-only events through so the table sees its gesture begin and end.
                return dx == 0 && dy == 0 ? event : nil
            case .both:
                if dx != 0 { onDelta?(dx) }
                // The table has no horizontal extent, so it only acts on the vertical part.
                return event
            }
        }

        func removeMonitor() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    }
}

/// The diff's horizontal scroller, shown when some line is wider than the code column. It measures its own width,
/// so a resize redraws this bar only, never the rows. It follows the system scroller style: with overlay scrollers
/// it is a slim knob that shows while scrolling or under the pointer and fades out, like the vertical one.
private struct DiffHorizontalScroller: View {
    let model: DiffViewModel
    let maxOffset: (CGFloat) -> CGFloat
    @State private var width: CGFloat = 0
    @State private var style = NSScroller.preferredScrollerStyle
    @State private var shown = false
    @State private var hovering = false
    @State private var hideTask: Task<Void, Never>?

    var body: some View {
        let limit = width > 0 ? maxOffset(width) : 0
        let overlay = style == .overlay
        Color.clear
            .frame(height: HorizontalScrollerBar.height(style))
            .frame(maxWidth: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .overlay {
                if limit > 0 {
                    HorizontalScrollerBar(style: style, offset: min(model.horizontalOffset, limit), maxOffset: limit,
                                          visibleWidth: width) { newOffset in
                        model.horizontalOffset = min(limit, max(0, newOffset))
                    }
                    .opacity(!overlay || shown || hovering ? 1 : 0)
                    .animation(.easeOut(duration: 0.25), value: shown || hovering)
                }
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .allowsHitTesting(limit > 0)
            .onChange(of: model.horizontalOffset) { flash() }
            .onReceive(NotificationCenter.default.publisher(for: NSScroller.preferredScrollerStyleDidChangeNotification)) { _ in
                style = NSScroller.preferredScrollerStyle
            }
    }

    private func flash() {
        shown = true
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            shown = false
        }
    }
}

/// A horizontal scroller for the diff's virtual horizontal offset (the rows draw their own horizontal scroll,
/// so the table's scroll view has none of its own). Drag the knob or click the track.
struct HorizontalScrollerBar: NSViewRepresentable {
    static func height(_ style: NSScroller.Style) -> CGFloat {
        NSScroller.scrollerWidth(for: .regular, scrollerStyle: style)
    }

    var style: NSScroller.Style
    var offset: CGFloat
    var maxOffset: CGFloat
    var visibleWidth: CGFloat
    var onScroll: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScroller {
        let scroller = NSScroller(frame: NSRect(x: 0, y: 0, width: 100, height: Self.height(style)))
        scroller.controlSize = .regular
        scroller.isEnabled = true
        scroller.target = context.coordinator
        scroller.action = #selector(Coordinator.scrolled(_:))
        scroller.setAccessibilityLabel("Horizontal scroll")
        return scroller
    }

    func updateNSView(_ scroller: NSScroller, context: Context) {
        context.coordinator.parent = self
        if scroller.scrollerStyle != style { scroller.scrollerStyle = style }
        let total = visibleWidth + maxOffset
        scroller.knobProportion = total > 0 ? max(0.05, visibleWidth / total) : 1
        scroller.doubleValue = maxOffset > 0 ? Double(offset / maxOffset) : 0
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScroller, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 100, height: Self.height(style))
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: HorizontalScrollerBar?

        @objc func scrolled(_ scroller: NSScroller) {
            guard let parent else { return }
            let page = max(40, parent.visibleWidth * 0.8)
            switch scroller.hitPart {
            case .decrementPage: parent.onScroll(parent.offset - page)
            case .incrementPage: parent.onScroll(parent.offset + page)
            case .knob, .knobSlot: parent.onScroll(CGFloat(scroller.doubleValue) * parent.maxOffset)
            default: break
            }
        }
    }
}
