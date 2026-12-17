import SwiftUI
import AppKit
import CoreText

struct ReflogListActions {
    var createBranch: (ReflogEntry) -> Void
    /// `mode` is a `git reset` flag.
    var reset: (ReflogEntry, _ mode: String) -> Void
    var checkout: (ReflogEntry) -> Void
    var cherryPick: (ReflogEntry) -> Void
    var reveal: (ReflogEntry) -> Void
    var copySHA: (ReflogEntry) -> Void
}

enum ReflogMetrics {
    static let tallRowHeight: CGFloat = 46
    static let shortRowHeight: CGFloat = 32
    static let fileRowHeight: CGFloat = 26

    static func height(of entry: ReflogEntry) -> CGFloat {
        entry.commitSubject.isEmpty ? shortRowHeight : tallRowHeight
    }
}

// MARK: - Entry list

/// Virtualized reflog entries, following `ChangeListView`: an `NSTableView` recycles a viewport-sized pool of
/// `ReflogCellView`s drawn with CoreGraphics, so scrolling costs O(visible) however long the reflog is.
struct ReflogEntryList: NSViewRepresentable {
    var repoID: ObjectIdentifier? = nil
    var scrollOffset: ScrollOffsetBox? = nil
    /// Which reflog this is; a different one starts at the top.
    let ref: String
    let entries: [ReflogEntry]
    /// Changes whenever `entries` was rebuilt.
    let version: Int
    let unreachable: Set<String>
    @Binding var selection: String?
    /// False on a detached HEAD, where there is no branch to reset.
    let canReset: Bool
    let actions: ReflogListActions
    /// The user scrolled to the last few rows.
    let onNearEnd: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.contentView.drawsBackground = false
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(top: Spacing.m, left: 0, bottom: Spacing.m, right: 0)

        let table = ReflogNSTableView()
        table.style = .plain
        table.headerView = nil
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.allowsMultipleSelection = false
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.setAccessibilityLabel("Reflog entries")
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("ReflogColumn"))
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

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSMenuDelegate {
        private var parent: ReflogEntryList
        private var repoID: ObjectIdentifier?
        private var entries: [ReflogEntry] = []
        private var rowByID: [String: Int] = [:]
        private var unreachable: Set<String> = []
        private var version = -1
        private var ref = ""
        private var shownSelection: String?
        private weak var scrollView: NSScrollView?
        private weak var table: ReflogNSTableView?
        private var boundsObserver: NSObjectProtocol?
        private var isApplying = false
        private var isRestoringScroll = false
        private var menuActions: [() -> Void] = []
        private var hoveredRow: Int?

        init(_ parent: ReflogEntryList) { self.parent = parent }

        func attach(_ table: ReflogNSTableView, scrollView: NSScrollView) {
            self.table = table
            self.scrollView = scrollView
            self.repoID = parent.repoID
            table.dataSource = self
            table.delegate = self
            let menu = NSMenu()
            menu.delegate = self
            menu.autoenablesItems = false
            table.menu = menu
            table.onHover = { [weak self] row in self?.hover(row) }
            scrollView.contentView.postsBoundsChangedNotifications = true
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification, object: scrollView.contentView, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.didScroll() }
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
                let contentHeight = table.frame.height + scrollView.contentInsets.top + scrollView.contentInsets.bottom
                let maxY = max(0, contentHeight - clipView.bounds.height)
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

        func apply(_ new: ReflogEntryList) {
            let previousScroll = parent.scrollOffset
            let repoChanged = repoID != new.repoID
            if repoChanged, let clip = scrollView?.contentView, !isRestoringScroll {
                previousScroll?.y = max(0, clip.bounds.origin.y)
            }
            let initialLoad = (version == -1)
            parent = new
            repoID = new.repoID
            guard let table else { return }
            isApplying = true
            defer { isApplying = false }

            let refChanged = !initialLoad && !repoChanged && new.ref != ref
            ref = new.ref
            if repoChanged || initialLoad || new.version != version || new.unreachable != unreachable {
                version = new.version
                unreachable = new.unreachable
                entries = new.entries
                rowByID = Dictionary(entries.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
                hoveredRow = nil
                table.reloadData()
                table.refreshHover()
            }

            let row = new.selection.flatMap { rowByID[$0] }
            let wanted = row.map { IndexSet(integer: $0) } ?? IndexSet()
            if wanted != table.selectedRowIndexes { table.selectRowIndexes(wanted, byExtendingSelection: false) }

            if repoChanged || initialLoad {
                shownSelection = new.selection
                restoreSavedScrollOffset()
            } else if refChanged {
                new.scrollOffset?.y = 0
                if table.numberOfRows > 0 { table.scrollRowToVisible(0) }
                shownSelection = new.selection
            } else if let row, new.selection != shownSelection {
                // Follow a selection that moved to another entry, never one that merely shifted down.
                table.scrollRowToVisible(row)
                shownSelection = new.selection
            }
        }

        private func didScroll() {
            guard let table, let clip = table.enclosingScrollView?.contentView else { return }
            if !isRestoringScroll && !isApplying {
                parent.scrollOffset?.y = max(0, clip.bounds.origin.y)
            }
            table.refreshHover()
            let bottom = clip.bounds.maxY
            guard !isApplying, clip.bounds.minY > 0, bottom >= table.frame.height - ReflogMetrics.tallRowHeight * 5 else { return }
            // Not from inside a layout or view update.
            DispatchQueue.main.async { [weak self] in self?.parent.onNearEnd() }
        }

        // MARK: Rows

        func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            ReflogMetrics.height(of: entries[row])
        }

        func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
            tableView.makeView(withIdentifier: ReflogRowView.reuseIdentifier, owner: nil) as? ReflogRowView ?? ReflogRowView()
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let cell = tableView.makeView(withIdentifier: ReflogCellView.reuseIdentifier, owner: nil) as? ReflogCellView
                ?? ReflogCellView()
            let entry = entries[row]
            cell.configure(entry, isDangling: unreachable.contains(entry.sha), isHovered: row == hoveredRow)
            return cell
        }

        // MARK: Selection and hover

        /// A click below the last row keeps the current entry: the detail pane always shows one.
        func tableView(_ tableView: NSTableView, selectionIndexesForProposedSelection proposed: IndexSet) -> IndexSet {
            proposed.isEmpty ? tableView.selectedRowIndexes : proposed
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isApplying, let table, entries.indices.contains(table.selectedRow) else { return }
            let id = entries[table.selectedRow].id
            shownSelection = id
            if parent.selection != id { parent.selection = id }
        }

        private func hover(_ row: Int?) {
            guard row != hoveredRow else { return }
            if let hoveredRow { cell(at: hoveredRow)?.isHovered = false }
            hoveredRow = row
            if let row { cell(at: row)?.isHovered = true }
        }

        private func cell(at row: Int) -> ReflogCellView? {
            guard let table, row >= 0, row < table.numberOfRows else { return nil }
            return table.view(atColumn: 0, row: row, makeIfNecessary: false) as? ReflogCellView
        }

        // MARK: Context menu

        func menuNeedsUpdate(_ menu: NSMenu) {
            menu.removeAllItems()
            menuActions = []
            guard let table, entries.indices.contains(table.clickedRow) else { return }
            let entry = entries[table.clickedRow]
            let actions = parent.actions
            func add(_ title: String, to target: NSMenu, _ action: @escaping () -> Void) {
                let item = NSMenuItem(title: title, action: #selector(runMenuAction(_:)), keyEquivalent: "")
                item.target = self
                item.tag = menuActions.count
                menuActions.append(action)
                target.addItem(item)
            }
            add("Create Branch Here…", to: menu) { actions.createBranch(entry) }
            let reset = NSMenu()
            reset.autoenablesItems = false
            add("Soft (Keep Staged & Working Tree)", to: reset) { actions.reset(entry, "--soft") }
            add("Mixed (Keep Working Tree)", to: reset) { actions.reset(entry, "--mixed") }
            add("Hard (Discard All Changes)…", to: reset) { actions.reset(entry, "--hard") }
            let resetItem = NSMenuItem(title: "Reset Current Branch Here", action: nil, keyEquivalent: "")
            resetItem.submenu = reset
            resetItem.isEnabled = parent.canReset
            menu.addItem(resetItem)
            add("Check Out Commit (Detached HEAD)", to: menu) { actions.checkout(entry) }
            add("Cherry-Pick Commit", to: menu) { actions.cherryPick(entry) }
            menu.addItem(.separator())
            if !unreachable.contains(entry.sha) { add("Reveal in Commit Graph", to: menu) { actions.reveal(entry) } }
            add("Copy Commit SHA", to: menu) { actions.copySHA(entry) }
        }

        @objc private func runMenuAction(_ sender: NSMenuItem) {
            guard menuActions.indices.contains(sender.tag) else { return }
            menuActions[sender.tag]()
        }
    }
}

// MARK: - Table

final class ReflogNSTableView: NSTableView {
    var onHover: ((Int?) -> Void)?
    private var hoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        hover(at: event.locationInWindow)
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        hover(at: event.locationInWindow)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        onHover?(nil)
    }

    /// Re-evaluates the hovered row after the content moved under a still pointer.
    func refreshHover() {
        guard let window, window.isKeyWindow else { return }
        hover(at: window.mouseLocationOutsideOfEventStream)
    }

    private func hover(at windowPoint: NSPoint) {
        let point = convert(windowPoint, from: nil)
        let r = visibleRect.contains(point) ? row(at: point) : -1
        onHover?(r >= 0 ? r : nil)
    }
}

/// The accent selection pill, whether or not the list has keyboard focus.
private final class ReflogRowView: NSTableRowView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("ReflogRow")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseIdentifier
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isEmphasized: Bool { get { true } set {} }

    override func drawSelection(in dirtyRect: NSRect) {
        NSColor.controlAccentColor.setFill()
        NSBezierPath(roundedRect: ReflogCellView.pillRect(in: bounds), xRadius: Radius.row, yRadius: Radius.row).fill()
    }
}

// MARK: - Entry cell

/// One recycled reflog row: selector, action kind, message over subject, SHA and age.
final class ReflogCellView: NSTableCellView, NSViewToolTipOwner {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("ReflogCell")

    private static let selectorFont = NSFont.monospacedSystemFont(ofSize: AppFont.label.size, weight: .medium)
    private static let kindFont = NSFont.systemFont(ofSize: AppFont.micro.size, weight: .semibold)
    private static let actionFont = NSFont.systemFont(ofSize: AppFont.row.size, weight: .medium)
    private static let subjectFont = NSFont.systemFont(ofSize: AppFont.detail.size)
    private static let tagFont = NSFont.systemFont(ofSize: AppFont.mini.size, weight: .semibold)
    private static let shaFont = NSFont.monospacedSystemFont(ofSize: AppFont.label.size, weight: .regular)
    private static let dateFont = NSFont.monospacedDigitSystemFont(ofSize: AppFont.label.size, weight: .regular)
    private static let columnWidth: CGFloat = 72
    private static let dateWidth: CGFloat = 36

    private(set) var entry: ReflogEntry?
    private(set) var isDangling = false
    var isHovered = false {
        didSet { if oldValue != isHovered { needsDisplay = true } }
    }
    private var danglingRect = CGRect.zero

    static func pillRect(in bounds: CGRect) -> CGRect { bounds.insetBy(dx: Spacing.m, dy: 1) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        identifier = Self.reuseIdentifier
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }
    override var backgroundStyle: NSView.BackgroundStyle { didSet { needsDisplay = true } }

    func configure(_ entry: ReflogEntry, isDangling: Bool, isHovered: Bool) {
        self.entry = entry
        self.isDangling = isDangling
        self.isHovered = isHovered
        danglingRect = .zero
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed {
            removeAllToolTips()
            addToolTip(bounds, owner: self, userData: nil)
            needsDisplay = true
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        guard let entry else { return "" }
        if danglingRect.contains(point) { return "This commit is not reachable from any branch, tag or stash" }
        if point.x >= Self.pillRect(in: bounds).maxX - Spacing.l - Self.dateWidth { return entry.date.longGraphDate }
        return ""
    }

    private static func color(of kind: ReflogActionKind) -> NSColor {
        switch kind {
        case .reset: Palette.deletionNS
        case .rebase: .systemOrange
        case .commit, .amend: Palette.additionNS
        case .merge, .pull: Palette.modificationNS
        case .checkout, .branch: .systemBlue
        case .cherryPick, .revert: .controlAccentColor
        case .other: .secondaryLabelColor
        }
    }

    private static func lineHeight(_ font: NSFont) -> CGFloat { ceil(font.ascender - font.descender + font.leading) }

    /// `text` on a rounded fill, vertically centred on `midY`.
    @discardableResult
    private func chip(_ text: CTLine, font: NSFont, x: CGFloat, midY: CGFloat, padding: CGSize, radius: CGFloat?,
                      fill: NSColor, in ctx: CGContext) -> CGRect {
        let height = Self.lineHeight(font) + padding.height * 2
        let rect = CGRect(x: x, y: floor(midY - height / 2), width: ceil(CanvasText.width(text)) + padding.width * 2, height: height)
        let corner = min(radius ?? height / 2, height / 2)
        ctx.addPath(CGPath(roundedRect: rect, cornerWidth: corner, cornerHeight: corner, transform: nil))
        ctx.setFillColor(fill.cgColor)
        ctx.fillPath()
        CanvasText.draw(text, x: x + padding.width, baseline: CanvasText.baseline(font, top: rect.minY, height: height), in: ctx)
        return rect
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let entry, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let selected = backgroundStyle == .emphasized
        let pill = Self.pillRect(in: bounds)
        if isHovered, !selected {
            ctx.addPath(CGPath(roundedRect: pill, cornerWidth: Radius.row, cornerHeight: Radius.row, transform: nil))
            ctx.setFillColor(NSColor.labelColor.faded(0.06).cgColor)
            ctx.fillPath()
        }
        func color(_ normal: NSColor, selectedAlpha: CGFloat = 1) -> NSColor {
            selected ? NSColor.white.withAlphaComponent(selectedAlpha) : normal
        }
        let midY = bounds.midY
        func centred(_ line: CTLine, _ font: NSFont, x: CGFloat) {
            CanvasText.draw(line, x: x, baseline: CanvasText.baseline(font, top: pill.minY, height: pill.height), in: ctx)
        }

        var x = pill.minX + Spacing.l
        centred(CanvasText.truncated(entry.selector, font: Self.selectorFont, color: color(.secondaryLabelColor, selectedAlpha: 0.9),
                                     width: Self.columnWidth, type: .middle), Self.selectorFont, x: x)
        x += Self.columnWidth + Spacing.m

        let kindColor = Self.color(of: entry.kind)
        chip(CanvasText.line(entry.kind.label, font: Self.kindFont, color: color(kindColor)), font: Self.kindFont,
             x: x, midY: midY, padding: CGSize(width: Spacing.s, height: Spacing.xxs), radius: nil,
             fill: selected ? NSColor.white.withAlphaComponent(0.2) : kindColor.faded(0.14), in: ctx)
        x += Self.columnWidth + Spacing.m

        // Trailing: age, then the SHA chip.
        var right = pill.maxX - Spacing.l
        let date = CanvasText.line(entry.date.compactRelativeDate(), font: Self.dateFont,
                                   color: color(.tertiaryLabelColor, selectedAlpha: 0.85))
        centred(date, Self.dateFont, x: right - CanvasText.width(date))
        right -= Self.dateWidth + Spacing.m
        let sha = CanvasText.line(entry.shortSHA, font: Self.shaFont, color: color(.secondaryLabelColor, selectedAlpha: 0.9))
        let shaWidth = ceil(CanvasText.width(sha)) + Spacing.s * 2
        right -= shaWidth
        chip(sha, font: Self.shaFont, x: right, midY: midY, padding: CGSize(width: Spacing.s, height: Spacing.xxs),
             radius: Radius.chip, fill: selected ? NSColor.white.withAlphaComponent(0.15) : NSColor.secondaryLabelColor.faded(0.18), in: ctx)
        right -= Spacing.m

        let width = right - x
        guard width > 8 else { return }
        let actionHeight = Self.lineHeight(Self.actionFont)
        let subjectHeight = entry.commitSubject.isEmpty ? 0 : Self.lineHeight(Self.subjectFont) + Spacing.xxs
        let top = floor(midY - (actionHeight + subjectHeight) / 2)

        let tag = isDangling ? CanvasText.line("Dangling", font: Self.tagFont, color: color(.systemOrange)) : nil
        let tagWidth = tag.map { ceil(CanvasText.width($0)) + Spacing.xs * 2 + Spacing.s } ?? 0
        let action = CanvasText.truncated(entry.action, font: Self.actionFont, color: color(.labelColor),
                                          width: max(8, width - tagWidth), type: .end)
        CanvasText.draw(action, x: x, baseline: CanvasText.baseline(Self.actionFont, top: top, height: actionHeight), in: ctx)
        danglingRect = .zero
        if let tag, width > tagWidth {
            danglingRect = chip(tag, font: Self.tagFont, x: x + ceil(CanvasText.width(action)) + Spacing.s,
                                midY: top + actionHeight / 2, padding: CGSize(width: Spacing.xs, height: 1), radius: Radius.badge,
                                fill: selected ? NSColor.white.withAlphaComponent(0.2) : NSColor.systemOrange.faded(0.16), in: ctx)
        }
        if !entry.commitSubject.isEmpty {
            let height = Self.lineHeight(Self.subjectFont)
            CanvasText.draw(CanvasText.truncated(entry.commitSubject, font: Self.subjectFont,
                                                 color: color(.secondaryLabelColor, selectedAlpha: 0.8), width: width, type: .end),
                            x: x, baseline: CanvasText.baseline(Self.subjectFont, top: top + actionHeight + Spacing.xxs, height: height),
                            in: ctx)
        }
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .cell }
    override func accessibilityLabel() -> String? {
        guard let entry else { return nil }
        return [entry.selector, entry.kind.label, entry.action, entry.commitSubject, entry.shortSHA,
                isDangling ? "dangling" : "", entry.date.longGraphDate]
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

// MARK: - Changed files

/// The selected entry’s changed files.
struct ReflogFileList: NSViewRepresentable {
    let files: [CommitFile]
    let onOpen: (_ path: String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.contentView.drawsBackground = false

        let table = ReflogFilesTableView()
        table.style = .plain
        table.headerView = nil
        table.backgroundColor = .clear
        table.intercellSpacing = .zero
        table.rowHeight = ReflogMetrics.fileRowHeight
        table.selectionHighlightStyle = .none
        table.focusRingType = .none
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.setAccessibilityLabel("Changed files")
        let column = NSTableColumn(identifier: ReflogFileCellView.columnIdentifier)
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)

        context.coordinator.attach(table)
        scrollView.documentView = table
        table.sizeLastColumnToFit()
        context.coordinator.apply(self)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.apply(self)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        proposal.replacingUnspecifiedDimensions()
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        private var parent: ReflogFileList
        private var files: [CommitFile] = []
        private weak var table: ReflogFilesTableView?

        init(_ parent: ReflogFileList) { self.parent = parent }

        func attach(_ table: ReflogFilesTableView) {
            self.table = table
            table.dataSource = self
            table.delegate = self
            table.onClickRow = { [weak self] row in
                guard let self, self.files.indices.contains(row) else { return }
                self.parent.onOpen(self.files[row].path)
            }
            table.onToolTipRow = { [weak self] row in
                guard let self, self.files.indices.contains(row) else { return "" }
                let file = self.files[row]
                return file.oldPath.map { "\($0) → \(file.path)" } ?? file.path
            }
        }

        func apply(_ new: ReflogFileList) {
            parent = new
            guard new.files != files else { return }
            files = new.files
            table?.reloadData()
            table?.scrollRowToVisible(0)
        }

        func numberOfRows(in tableView: NSTableView) -> Int { files.count }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            let cell = tableView.makeView(withIdentifier: ReflogFileCellView.reuseIdentifier, owner: nil)
                as? ReflogFileCellView ?? ReflogFileCellView()
            cell.identifier = ReflogFileCellView.reuseIdentifier
            let file = files[row]
            cell.configure(file, isHovered: table?.hoveredRowIndex == row)
            cell.setAccessibilityElement(true)
            cell.setAccessibilityRole(.cell)
            cell.setAccessibilityLabel("\(file.path), \(file.status.label)")
            return cell
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    }
}

// MARK: - Reflog file table and cells

final class ReflogFilesTableView: NSTableView, NSViewToolTipOwner {
    var onClickRow: ((Int) -> Void)?
    var onToolTipRow: ((Int) -> String)?

    private(set) var hoveredRowIndex: Int = -1
    private var hoverArea: NSTrackingArea?
    private var registeredToolTipBounds: CGRect = .zero

    override var isOpaque: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        hoverArea = area

        if registeredToolTipBounds != bounds {
            removeAllToolTips()
            registeredToolTipBounds = bounds
            if !bounds.isEmpty {
                addToolTip(bounds, owner: self, userData: nil)
            }
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        setHoveredRow(row(at: pt))
    }

    override func mouseExited(with event: NSEvent) {
        setHoveredRow(-1)
    }

    // Route clicks on the drawn cells and the whitespace to the same row handler,
    // including the click that brings the repository window back to the front.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is ReflogFileCellView ? self : hit
    }

    private var pressedRow = -1

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.control) {
            pressedRow = -1
            if let menu = menu(for: event) {
                NSMenu.popUpContextMenu(menu, with: event, for: self)
            }
            return
        }
        pressedRow = row(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressedRow = -1 }
        let point = convert(event.locationInWindow, from: nil)
        guard pressedRow >= 0, visibleRect.contains(point), row(at: point) == pressedRow else { return }
        onClickRow?(pressedRow)
    }

    private func setHoveredRow(_ next: Int) {
        guard next != hoveredRowIndex else { return }
        let old = hoveredRowIndex
        hoveredRowIndex = next
        updateHoverCell(at: old)
        updateHoverCell(at: next)
    }

    private func updateHoverCell(at row: Int) {
        guard row >= 0, row < numberOfRows else { return }
        guard let cell = view(atColumn: 0, row: row, makeIfNecessary: false) as? ReflogFileCellView else { return }
        cell.setHovered(row == hoveredRowIndex)
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        let r = row(at: point)
        guard r >= 0 else { return "" }
        return onToolTipRow?(r) ?? ""
    }
}

@MainActor
final class ReflogFileCellView: NSView {
    static let columnIdentifier = NSUserInterfaceItemIdentifier("ReflogFileColumn")
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("ReflogFileCell")

    private static let fileNameFont = NSFont.systemFont(ofSize: AppFont.row.size, weight: .medium)
    private static let statFont = NSFont.monospacedSystemFont(ofSize: AppFont.caption.size, weight: .medium)

    private var file: CommitFile?
    private var isHovered = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { needsDisplay = true }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    func configure(_ file: CommitFile, isHovered: Bool) {
        guard self.file != file || self.isHovered != isHovered else { return }
        self.file = file
        self.isHovered = isHovered
        needsDisplay = true
    }

    func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let file, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let h = bounds.height
        let w = bounds.width

        if isHovered {
            let bgRect = CGRect(x: 4, y: 1, width: max(0, w - 8), height: max(0, h - 2))
            let path = CGPath(roundedRect: bgRect, cornerWidth: Radius.chip, cornerHeight: Radius.chip, transform: nil)
            ctx.saveGState()
            let color = NSColor.labelColor.withAlphaComponent(0.07)
            ctx.setFillColor(color.cgColor)
            ctx.addPath(path)
            ctx.fillPath()
            ctx.restoreGState()
        }
        let indentX: CGFloat = 10
        // Status badge: the shared solid FileStatusBadge, as in the inspector and Changes list.
        let badgeSize = FileStatusBadge.side
        FileStatusBadge.draw(file.status, at: CGPoint(x: indentX, y: floor((h - badgeSize) * 0.5)), in: ctx)
        // Right-aligned +/- stats
        var rightEdge = w - 10
        if file.deletions > 0 {
            let delStr = "−\(file.deletions)"
            let delW = measureWidth(delStr, font: Self.statFont)
            rightEdge -= delW
            drawLine(delStr, font: Self.statFont, color: Palette.deletionNS, x: rightEdge, width: delW + 1, rowHeight: h, in: ctx)
            rightEdge -= 5
        }
        if file.additions > 0 {
            let addStr = "+\(file.additions)"
            let addW = measureWidth(addStr, font: Self.statFont)
            rightEdge -= addW
            drawLine(addStr, font: Self.statFont, color: Palette.additionNS, x: rightEdge, width: addW + 1, rowHeight: h, in: ctx)
            rightEdge -= 8
        }
        let nameX = indentX + badgeSize + 8
        let availW = max(0, rightEdge - nameX)
        if availW > 2 {
            drawLine(file.path, font: Self.fileNameFont, color: .labelColor, x: nameX, width: availW, rowHeight: h, truncation: .middle, in: ctx)
        }
    }

    private func measureWidth(_ string: String, font: NSFont) -> CGFloat {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: [.font: font]))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    private func drawLine(
        _ string: String,
        font: NSFont,
        color: NSColor,
        x: CGFloat,
        width: CGFloat,
        rowHeight: CGFloat,
        truncation: CTLineTruncationType = .end,
        in ctx: CGContext
    ) {
        guard width > 0, !string.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let full = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attrs))
        let lineW = CTLineGetTypographicBounds(full, nil, nil, nil)
        let line: CTLine
        if lineW > width {
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attrs))
            line = CTLineCreateTruncatedLine(full, Double(width), truncation, ellipsis) ?? full
        } else {
            line = full
        }
        let baselineY = floor(rowHeight * 0.5 + (font.ascender + font.descender) * 0.5)
        ctx.saveGState()
        ctx.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        ctx.textPosition = CGPoint(x: x, y: baselineY)
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }
}
