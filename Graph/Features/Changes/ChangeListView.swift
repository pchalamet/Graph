import SwiftUI
import AppKit

struct ChangeListActions {
    var stage: ([FileChange]) -> Void
    var unstage: ([FileChange]) -> Void
    var discard: ([FileChange]) -> Void
    var stash: ([FileChange]) -> Void
    var activate: (FileChange) -> Void
    var stageAll: () -> Void
    var unstageAll: () -> Void
    var reveal: ([FileChange]) -> Void
    var open: (FileChange) -> Void
    var copyPaths: ([FileChange]) -> Void
    var openSubmodule: ((FileChange) -> Void)? = nil
    var updateSubmodule: ((FileChange) -> Void)? = nil
}

enum ChangeListMetrics {
    static let headerHeight: CGFloat = 33
    /// A file in a folder: name over path.
    static let tallRowHeight: CGFloat = 39
    static let shortRowHeight: CGFloat = 34

    static func height(of row: ChangeListRow) -> CGFloat {
        switch row {
        case .header: headerHeight
        case .file(let c): c.path.contains("/") ? tallRowHeight : shortRowHeight
        }
    }
}

// MARK: - SwiftUI bridge

/// Virtualized staged / unstaged file list. An `NSTableView` recycles a viewport-sized pool of
/// `ChangeCellView`s that draw with CoreGraphics, so mounting, scrolling, selecting and resizing cost O(visible)
/// however many files changed.
struct ChangeListView: NSViewRepresentable {
    var repoID: ObjectIdentifier? = nil
    var scrollOffset: ScrollOffsetBox? = nil
    let index: ChangeListIndex
    /// Changes whenever `index` was rebuilt.
    let version: Int
    @Binding var selection: Set<String>
    var stagingPaths: Set<String> = []
    var isUpdatingIndex = false
    let actions: ChangeListActions

    private var canStageAll: Bool { !isUpdatingIndex && stagingPaths.isEmpty }

    private func canToggle(_ change: FileChange) -> Bool {
        !isUpdatingIndex && !stagingPaths.contains(change.path)
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.contentView.drawsBackground = false

        let table = ChangeTableView()
        table.style = .inset
        table.headerView = nil
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.allowsMultipleSelection = true
        table.allowsEmptySelection = true
        table.floatsGroupRows = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.setAccessibilityLabel("Changed files")
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ChangeColumn"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)

        context.coordinator.attach(table, scrollView: scrollView)
        scrollView.documentView = table
        table.sizeLastColumnToFit()
        context.coordinator.apply(self)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.apply(self)
    }

    /// Takes whatever it is offered. Without this SwiftUI asks AppKit for a fitting size on every resize.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    // MARK: Coordinator

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        private var parent: ChangeListView
        private var repoID: ObjectIdentifier?
        private(set) var index = ChangeListIndex()
        private var version = -1
        private weak var scrollView: NSScrollView?
        private weak var table: ChangeTableView?
        private var boundsObserver: NSObjectProtocol?
        /// Set while the binding is being pushed into the table, so that does not echo back into the binding.
        private var isApplying = false
        private var isRestoringScroll = false
        private var menuActions: [() -> Void] = []

        init(_ parent: ChangeListView) { self.parent = parent }

        func attach(_ table: ChangeTableView, scrollView: NSScrollView) {
            self.table = table
            self.scrollView = scrollView
            self.repoID = parent.repoID
            table.dataSource = self
            table.delegate = self
            table.target = self
            table.doubleAction = #selector(doubleClicked)
            let menu = NSMenu()
            menu.delegate = self
            menu.autoenablesItems = false
            table.menu = menu
            table.onSpace = { [weak self] in self?.toggleSelection() ?? false }
            table.onReturn = { [weak self] in self?.activateSelection() ?? false }
            table.onCommandDelete = { [weak self] in self?.discardSelection() ?? false }
            scrollView.contentView.postsBoundsChangedNotifications = true
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, let clip = self.scrollView?.contentView else { return }
                    let offset = max(0, clip.bounds.origin.y)
                    // AppKit adds a full-width shadow to the first floating header even at rest.
                    if let table = self.table, table.floatsGroupRows != (offset > 0) {
                        table.floatsGroupRows = offset > 0
                    }
                    if !self.isRestoringScroll { self.parent.scrollOffset?.y = offset }
                }
            }
        }

        func detach() {
            if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
            boundsObserver = nil
        }

        private func restoreSavedScrollOffset() {
            guard let targetY = parent.scrollOffset?.y, let scrollView, let table else { return }
            let apply = { [weak self, weak scrollView, weak table] in
                guard let self, let scrollView, let table else { return }
                let clipView = scrollView.contentView
                let maxY = max(0, table.frame.height - clipView.bounds.height)
                let clamped = min(max(0, targetY), maxY)
                self.isRestoringScroll = true
                clipView.setBoundsOrigin(NSPoint(x: 0, y: clamped))
                scrollView.reflectScrolledClipView(clipView)
                self.isRestoringScroll = false
            }
            apply()
            if scrollView.contentView.bounds.height <= 1 {
                DispatchQueue.main.async(execute: apply)
            }
        }

        func apply(_ new: ChangeListView) {
            let previousScroll = parent.scrollOffset
            let repoChanged = repoID != new.repoID
            if repoChanged, let clip = scrollView?.contentView, !isRestoringScroll {
                previousScroll?.y = max(0, clip.bounds.origin.y)
            }
            let stagingChanged = parent.stagingPaths != new.stagingPaths || parent.isUpdatingIndex != new.isUpdatingIndex
            parent = new
            repoID = new.repoID
            guard let table else { return }
            isApplying = true
            defer { isApplying = false }

            let initialLoad = (version == -1)
            if repoChanged || new.version != version {
                let old = index
                index = new.index
                version = new.version
                if !repoChanged && !initialLoad && old.hasSameStructure(as: index) {
                    configureVisibleRows()
                } else {
                    table.reloadData()
                    if repoChanged || initialLoad {
                        restoreSavedScrollOffset()
                    }
                }
            } else if stagingChanged {
                configureVisibleRows()
            }

            let wanted = index.rowIndexes(of: new.selection)
            if wanted != table.selectedRowIndexes {
                table.selectRowIndexes(wanted, byExtendingSelection: false)
                redrawSeparators()
            }
        }

        // MARK: Rows

        func numberOfRows(in tableView: NSTableView) -> Int { index.rows.count }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            ChangeListMetrics.height(of: index.rows[row])
        }

        func tableView(_ tableView: NSTableView, isGroupRow row: Int) -> Bool {
            if case .header = index.rows[row] { true } else { false }
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let view: NSView
            switch index.rows[row] {
            case .header:
                view = tableView.makeView(withIdentifier: ChangeHeaderCellView.reuseIdentifier, owner: nil)
                    ?? ChangeHeaderCellView()
            case .file:
                view = tableView.makeView(withIdentifier: ChangeCellView.reuseIdentifier, owner: nil)
                    ?? ChangeCellView()
            }
            configure(view, row: row)
            return view
        }

        private func configureVisibleRows() {
            table?.enumerateAvailableRowViews { [weak self] rowView, row in
                guard let view = rowView.view(atColumn: 0) as? NSView else { return }
                self?.configure(view, row: row)
            }
        }

        private func configure(_ view: NSView, row: Int) {
            switch index.rows[row] {
            case .header(let section, let count):
                (view as? ChangeHeaderCellView)?.configure(section: section, count: count, enabled: parent.canStageAll) { [weak self] in
                    guard let self else { return }
                    section == .staged ? self.parent.actions.unstageAll() : self.parent.actions.stageAll()
                }
            case .file(let change):
                guard let cell = view as? ChangeCellView else { return }
                cell.configure(change, canToggle: parent.canToggle(change),
                               separatorBelow: index.change(atRow: row + 1) != nil)
                cell.onToggle = { [weak self] in
                    guard let self, self.parent.canToggle(change) else { return }
                    if change.staged { self.parent.actions.unstage([change]) }
                    else { self.parent.actions.stage([change]) }
                }
            }
        }

        // MARK: Selection

        func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
            proposed.filteredIndexSet { index.change(atRow: $0) != nil }
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            redrawSeparators()
            guard !isApplying, let table else { return }
            let ids = Set(table.selectedRowIndexes.compactMap { index.change(atRow: $0)?.id })
            if ids != parent.selection { parent.selection = ids }
        }

        /// Separators hide next to selected rows, so a selection change repaints the (visible) cells.
        private func redrawSeparators() {
            table?.enumerateAvailableRowViews { rowView, _ in (rowView.view(atColumn: 0) as? NSView)?.needsDisplay = true }
        }

        private var selectedChanges: [FileChange] {
            table?.selectedRowIndexes.compactMap { index.change(atRow: $0) } ?? []
        }

        private func toggleSelection() -> Bool {
            let items = selectedChanges
            guard !items.isEmpty else { return false }
            let unstaged = items.filter { !$0.staged }
            let eligible = (unstaged.isEmpty ? items : unstaged).filter(parent.canToggle)
            guard !eligible.isEmpty else { return true }
            if unstaged.isEmpty { parent.actions.unstage(eligible) }
            else { parent.actions.stage(eligible) }
            return true
        }

        private func activateSelection() -> Bool {
            guard let first = selectedChanges.first else { return false }
            parent.actions.activate(first)
            return true
        }

        private func discardSelection() -> Bool {
            let unstaged = selectedChanges.filter { !$0.staged }
            guard !unstaged.isEmpty else { return false }
            if parent.canStageAll { parent.actions.discard(unstaged) }
            return true
        }

        @objc private func doubleClicked() {
            guard let table, let change = index.change(atRow: table.clickedRow) else { return }
            parent.actions.activate(change)
        }

        // MARK: Context menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            menuActions = []
            guard let table, let clicked = index.change(atRow: table.clickedRow) else { return }
            // A click inside the selection acts on all of it, a click outside only on that row.
            let items = table.selectedRowIndexes.contains(table.clickedRow) ? selectedChanges : [clicked]
            let actions = parent.actions
            let unstaged = items.filter { !$0.staged }
            let staged = items.filter { $0.staged }
            func add(_ title: String, enabled: Bool = true, _ action: @escaping () -> Void) {
                let item = NSMenuItem(title: title, action: #selector(runMenuAction(_:)), keyEquivalent: "")
                item.target = self
                item.tag = menuActions.count
                item.isEnabled = enabled
                menuActions.append(action)
                menu.addItem(item)
            }
            if !unstaged.isEmpty {
                add("Stage", enabled: unstaged.contains(where: parent.canToggle)) { actions.stage(unstaged) }
            }
            if !staged.isEmpty {
                add("Unstage", enabled: staged.contains(where: parent.canToggle)) { actions.unstage(staged) }
            }
            if !unstaged.isEmpty {
                add("Discard…", enabled: parent.canStageAll) { actions.discard(unstaged) }
            }
            add(items.count == 1 ? "Stash File…" : "Stash Selected Files…") { actions.stash(items) }
            menu.addItem(.separator())
            guard let first = items.first else { return }
            if items.count == 1, first.isSubmodule {
                if let openSub = actions.openSubmodule {
                    add("Open Submodule in Tab", enabled: first.status != .deleted) { openSub(first) }
                }
                if let updateSub = actions.updateSubmodule {
                    add("Update Submodule", enabled: !first.staged) { updateSub(first) }
                }
                menu.addItem(.separator())
            }
            add("Reveal in Finder") { actions.reveal(items) }
            add("Open with Default App", enabled: first.status != .deleted) { actions.open(first) }
            add("Copy Path") { actions.copyPaths(items) }
        }

        @objc private func runMenuAction(_ sender: NSMenuItem) {
            guard menuActions.indices.contains(sender.tag) else { return }
            menuActions[sender.tag]()
        }
    }
}

// MARK: - Table

final class ChangeTableView: NSTableView {
    var onSpace: (() -> Bool)?
    var onReturn: (() -> Bool)?
    var onCommandDelete: (() -> Bool)?

    override func keyDown(with event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
        switch (event.keyCode, mods) {
        case (49, []): if onSpace?() == true { return }
        case (36, []), (76, []): if onReturn?() == true { return }
        case (51, [.command]): if onCommandDelete?() == true { return }
        default: break
        }
        super.keyDown(with: event)
    }

    /// Lets the controls inside rows take clicks directly, without selecting the row first.
    override func validateProposedFirstResponder(_ responder: NSResponder, for event: NSEvent?) -> Bool {
        if let view = responder as? NSView, sequence(first: view, next: \.superview).contains(where: { $0 is ChangeHostedControl }) {
            return true
        }
        return super.validateProposedFirstResponder(responder, for: event)
    }
}

/// Marks row views that carry their own buttons.
protocol ChangeHostedControl: NSView {}

private final class ChangeStageCheckbox: NSButton, ChangeHostedControl {
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .checkBox }
    override func accessibilityValue() -> Any? { NSNumber(value: state.rawValue) }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        performClick(nil)
        return true
    }
}

// MARK: - Cells

/// One recycled file row, drawn with CoreGraphics.
final class ChangeCellView: NSTableCellView, NSViewToolTipOwner {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("ChangeCell")

    private static let nameFont = NSFont.systemFont(ofSize: AppFont.body.size)
    private static let pathFont = NSFont.systemFont(ofSize: AppFont.micro.size)
    private static let countFont = NSFont.monospacedSystemFont(ofSize: AppFont.label.size, weight: .medium)

    private(set) var change: FileChange?
    /// Only between files in the same section.
    private var separatorBelow = false
    var onToggle: (() -> Void)?

    private let checkbox = ChangeStageCheckbox(checkboxWithTitle: "", target: nil, action: nil)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseIdentifier
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        checkbox.controlSize = .small
        checkbox.imagePosition = .imageOnly
        checkbox.target = self
        checkbox.action = #selector(toggleStaging)
        addSubview(checkbox)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { needsDisplay = true } }

    func configure(_ change: FileChange, canToggle: Bool, separatorBelow: Bool) {
        if checkbox.isEnabled != canToggle { checkbox.isEnabled = canToggle }
        guard self.change != change || self.separatorBelow != separatorBelow else { return }
        if self.change?.id != change.id {
            checkbox.state = change.staged ? .on : .off
            let action = change.staged ? "Unstage" : "Stage"
            checkbox.setAccessibilityLabel("\(action) \(change.path)")
            checkbox.toolTip = "\(action) File"
            checkbox.setAccessibilityHelp(checkbox.toolTip)
        }
        self.change = change
        self.separatorBelow = separatorBelow
        updateToolTip()
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed {
            updateToolTip()
            needsLayout = true
            needsDisplay = true
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    private var badgeRect: CGRect {
        CGRect(x: Sizing.rowButton, y: floor((bounds.height - FileStatusBadge.side) / 2),
               width: FileStatusBadge.side, height: FileStatusBadge.side)
    }

    private func updateToolTip() {
        removeAllToolTips()
        if change != nil { addToolTip(badgeRect, owner: self, userData: nil) }
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let change else { return "" }
        guard let sub = change.submoduleState else { return change.status.label }
        var details: [String] = []
        if sub.commitChanged { details.append("new commit") }
        if sub.hasModifiedContent { details.append("modified content") }
        if sub.hasUntrackedContent { details.append("untracked content") }
        return details.isEmpty ? "Submodule · \(change.status.label)" : "Submodule (\(details.joined(separator: ", ")))"
    }

    private struct Counts {
        let lines: [CTLine]
        let width: CGFloat
    }

    private func counts() -> Counts {
        guard let change else { return Counts(lines: [], width: 0) }
        var lines: [CTLine] = []
        if let sub = change.submoduleState {
            let tag = sub.isDirty ? "sub · dirty" : "sub"
            let color: NSColor = sub.isDirty ? Palette.conflictNS : Palette.modificationNS
            lines.append(CanvasText.line(tag, font: Self.countFont, color: color))
        } else {
            if change.additions > 0 { lines.append(CanvasText.line("+\(change.additions)", font: Self.countFont, color: Palette.additionNS)) }
            if change.deletions > 0 { lines.append(CanvasText.line("−\(change.deletions)", font: Self.countFont, color: Palette.deletionNS)) }
        }
        let width = lines.reduce(0) { $0 + CanvasText.width($1) } + CGFloat(max(0, lines.count - 1)) * Spacing.xs
        return Counts(lines: lines, width: ceil(width))
    }

    override func layout() {
        super.layout()
        let side = Sizing.rowButton
        // Fill the leading slot so the hit target is bigger than the small checkbox glyph.
        checkbox.frame = CGRect(x: 0, y: floor((bounds.height - side) / 2), width: side, height: side)
    }

    @objc private func toggleStaging() {
        // The Git status snapshot owns the checkmark, including after a failed command.
        guard let change else { return }
        checkbox.state = change.staged ? .on : .off
        onToggle?()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let change, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let emphasized = backgroundStyle == .emphasized
        let h = bounds.height
        FileStatusBadge.draw(change.status, at: badgeRect.origin, in: ctx)

        let counts = counts()
        var right = bounds.width
        var x = right - counts.width
        for line in counts.lines {
            CanvasText.draw(line, x: x, baseline: CanvasText.baseline(Self.countFont, top: 0, height: h), in: ctx)
            x += CanvasText.width(line) + Spacing.xs
        }
        if counts.width > 0 { right -= counts.width + Spacing.m }

        let textX = badgeRect.maxX + Spacing.m
        let width = right - textX
        if width > 8 {
            let primary: NSColor = emphasized ? .alternateSelectedControlTextColor : .labelColor
            let secondary: NSColor = emphasized ? .alternateSelectedControlTextColor.faded(0.7) : .tertiaryLabelColor
            let nameHeight: CGFloat = 16, pathHeight: CGFloat = 13
            let directory = change.directory
            let top = floor((h - nameHeight - (directory.isEmpty ? 0 : pathHeight)) / 2)
            CanvasText.draw(CanvasText.truncated(change.fileName, font: Self.nameFont, color: primary, width: width, type: .middle),
                            x: textX, baseline: CanvasText.baseline(Self.nameFont, top: top, height: nameHeight), in: ctx)
            if !directory.isEmpty {
                CanvasText.draw(CanvasText.truncated(directory, font: Self.pathFont, color: secondary, width: width, type: .start),
                                x: textX, baseline: CanvasText.baseline(Self.pathFont, top: top + nameHeight, height: pathHeight), in: ctx)
            }
        }

        drawSeparators(in: ctx)
    }

    /// Separators hide where they would touch a selection highlight.
    private func drawSeparators(in ctx: CGContext) {
        guard separatorBelow, let table = enclosingTableView else { return }
        let row = table.row(for: self)
        guard row >= 0, !table.isRowSelected(row) else { return }
        ctx.setFillColor(NSColor.separatorColor.cgColor)
        if !table.isRowSelected(row + 1) {
            ctx.fill(CGRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1))
        }
    }

    private var enclosingTableView: NSTableView? {
        sequence(first: superview, next: { $0?.superview }).lazy.compactMap { $0 as? NSTableView }.first
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .cell }
    override func accessibilityLabel() -> String? {
        guard let change else { return nil }
        var parts = [change.fileName, change.directory, change.status.label, change.staged ? "staged" : "unstaged"]
        if change.additions > 0 { parts.append("\(change.additions) added") }
        if change.deletions > 0 { parts.append("\(change.deletions) removed") }
        return parts.filter { !$0.isEmpty }.joined(separator: ", ")
    }
    override func accessibilityChildren() -> [Any]? { [checkbox] }

    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        guard let change, checkbox.isEnabled else { return nil }
        return [NSAccessibilityCustomAction(name: change.staged ? "Unstage" : "Stage") { [weak self] in
            guard let self, self.checkbox.isEnabled else { return false }
            self.onToggle?()
            return true
        }]
    }
}

/// Section header row: title, count, and Stage All / Unstage All. AppKit, because a floating group row moves on every
/// scroll frame and a SwiftUI hosting view re-runs its graph whenever it moves (see `GlassBackgroundView`).
final class ChangeHeaderCellView: NSTableCellView, ChangeHostedControl {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("ChangeHeaderCell")

    private static let titleFont = NSFont.systemFont(ofSize: AppFont.caption.size, weight: .semibold)
    private static let countFont = NSFont.monospacedDigitSystemFont(ofSize: AppFont.micro.size, weight: .medium)
    private let button = NSButton(title: "", target: nil, action: nil)
    private var section: ChangeSection?
    private var count = -1
    private var perform: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseIdentifier
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        if #available(macOS 26.0, *) {
            button.bezelStyle = .glass
            button.borderShape = .capsule
        } else {
            button.bezelStyle = .push
        }
        button.controlSize = .small
        button.font = .systemFont(ofSize: AppFont.micro.size, weight: .medium)
        button.target = self
        button.action = #selector(tapped)
        addSubview(button)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    func configure(section: ChangeSection, count: Int, enabled: Bool, perform: @escaping () -> Void) {
        self.perform = perform
        if button.isEnabled != enabled { button.isEnabled = enabled }
        guard section != self.section || count != self.count else { return }
        if section != self.section {
            button.title = section.actionTitle
            button.toolTip = section.actionHelp
            needsLayout = true
        }
        self.section = section
        self.count = count
        setAccessibilityLabel("\(section.title), \(count) files")
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        let size = button.fittingSize
        button.frame = CGRect(x: bounds.width - size.width, y: floor((bounds.height - size.height) / 2),
                              width: size.width, height: size.height)
    }

    override func resetCursorRects() {
        addCursorRect(button.frame, cursor: .pointingHand)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let section, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let h = bounds.height
        ctx.setFillColor(NSColor.separatorColor.withAlphaComponent(0.06).cgColor)
        ctx.fill(CGRect(x: 0, y: h - 1, width: bounds.width, height: 1))
        let title = CanvasText.line(section.title, font: Self.titleFont, color: .secondaryLabelColor)
        CanvasText.draw(title, x: 0, baseline: CanvasText.baseline(Self.titleFont, top: 0, height: h), in: ctx)

        let countLine = CanvasText.line("\(count)", font: Self.countFont, color: .secondaryLabelColor)
        let pillHeight = ceil(Self.countFont.ascender - Self.countFont.descender + Self.countFont.leading) + 2
        let pill = CGRect(x: ceil(CanvasText.width(title)) + 6, y: floor((h - pillHeight) / 2),
                          width: ceil(CanvasText.width(countLine)) + 12, height: pillHeight)
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: pill.height / 2, cornerHeight: pill.height / 2, transform: nil))
        ctx.setFillColor(NSColor.quaternaryLabelColor.cgColor)
        ctx.fillPath()
        CanvasText.draw(countLine, x: pill.minX + 6, baseline: CanvasText.baseline(Self.countFont, top: pill.minY, height: pill.height),
                        in: ctx)
    }

    @objc private func tapped() { perform?() }
}
