import AppKit
import CoreText

/// Loading state for the files pane of the bottom panel.
enum CommitPanelFilesState: Equatable {
    case loading
    case loaded([CommitFile])
    case failed(String)
}

struct CommitPanelCallbacks {
    let onClose: () -> Void
    let onCopySHA: (String) -> Void
    let onSelectParent: (String) -> Void
    let browser: CommitBrowser?
    let onToggleFilesViewMode: () -> Void
}

/// Commit details below the independently scrolling history table.
@MainActor
final class BottomCommitDetailView: NSView {
    private static let fileRowHeight: CGFloat = 24
    private static let rightHeaderHeight: CGFloat = 28

    private var currentCommitID: String?
    private var currentRow: CommitRowModel?
    private var columns = ColumnLayout(showGraph: true, graphWidth: 56, showDate: true, showAuthor: true)
    private var filesState: CommitPanelFilesState = .loading
    private var filesViewMode: CommitFilesViewMode = .tree
    private var callbacks: CommitPanelCallbacks?
    private var copyFeedbackTask: Task<Void, Never>?

    private let headerStrip = CommitPanelHeaderView()
    private let headerDivider = SoftDividerView()

    // Left pane: author avatar + metadata chips + commit message.
    private let leftScrollView = NSScrollView()
    private let leftContentView = InlineCommitMetadataView()

    // Soft inset vertical divider between left and right panes.
    private let splitDivider = SoftDividerView()

    // Right pane: header + floating Liquid Glass action capsule + virtualized changed files well.
    private let rightContainer = FlippedContainerView()
    let filesHeaderTitle = NSTextField(labelWithString: "Changed Files")
    let snapshotButton: RowControlButton
    private var previewPath: String?
    private var showingSnapshot = false
    private var snapshotTask: Task<Void, Never>?
    private var snapshot: CommitSnapshot?
    private var snapshotRows: [CommitFileDisplayRow] = []
    private var collapsedFolders = Set<String>()
    private let filesAdditionsLabel = NSTextField(labelWithString: "")
    private let filesDeletionsLabel = NSTextField(labelWithString: "")

    private let actionCapsule = FlippedContainerView()
    private let copyButton: RowControlButton
    private let viewModeButton: RowControlButton
    private let closeButton: RowControlButton

    private let filesWell = SubtleInsetWellView()
    private let filesScrollView = NSScrollView()
    private let filesTableView = InlineCommitFilesTableView()
    private let filesStatusStack = FlippedContainerView()
    private let loadingSpinner = NSProgressIndicator()
    private let statusMessageLabel = NSTextField(labelWithString: "")

    // File list data source.
    private var displayRows: [CommitFileDisplayRow] = []

    override init(frame frameRect: NSRect) {
        // Same glyphs, sizes and tertiary colour as the inspector header's buttons.
        let iconFont = NSFont.systemFont(ofSize: AppFont.control.size, weight: .regular)
        let closeFont = NSFont.systemFont(ofSize: AppFont.heading.size, weight: .regular)
        copyButton = RowControlButton(title: "", symbol: "doc.on.doc", font: iconFont, symbolWeight: .regular, color: .tertiaryLabelColor)
        snapshotButton = RowControlButton(title: "", symbol: "folder", font: iconFont, symbolWeight: .regular, color: .tertiaryLabelColor)
        viewModeButton = RowControlButton(title: "", symbol: CommitFilesViewMode.tree.symbol, font: iconFont, symbolWeight: .regular, color: .tertiaryLabelColor)
        closeButton = RowControlButton(title: "", symbol: "xmark.circle.fill", font: closeFont, symbolWeight: .regular, color: .tertiaryLabelColor)

        super.init(frame: frameRect)
        wantsLayer = true
        setupHierarchy()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        snapshotTask?.cancel()
        copyFeedbackTask?.cancel()
    }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Palette.commitDetailBackground.setFill()
        dirtyRect.fill()
    }

    override func setFrameSize(_ newSize: NSSize) {
        let changed = newSize != frame.size
        super.setFrameSize(newSize)
        if changed { needsLayout = true }
    }

    // MARK: Setup

    private func setupHierarchy() {
        addSubview(headerStrip)
        addSubview(headerDivider)

        configureScrollView(leftScrollView)
        leftScrollView.documentView = leftContentView
        addSubview(leftScrollView)

        addSubview(splitDivider)
        addSubview(rightContainer)

        // Right pane header
        filesHeaderTitle.font = .systemFont(ofSize: AppFont.detail.size, weight: .semibold)
        filesHeaderTitle.textColor = .secondaryLabelColor
        filesHeaderTitle.lineBreakMode = .byTruncatingTail
        rightContainer.addSubview(filesHeaderTitle)

        let statFont = NSFont.monospacedSystemFont(ofSize: AppFont.detail.size, weight: .medium)
        filesAdditionsLabel.font = statFont
        filesAdditionsLabel.textColor = Palette.additionNS
        rightContainer.addSubview(filesAdditionsLabel)

        filesDeletionsLabel.font = statFont
        filesDeletionsLabel.textColor = Palette.deletionNS
        rightContainer.addSubview(filesDeletionsLabel)

        // Floating Liquid Glass action capsule
        rightContainer.addSubview(actionCapsule)
        for btn in [copyButton, viewModeButton, snapshotButton, closeButton] {
            btn.hoverColor = .labelColor
            btn.target = self
            actionCapsule.addSubview(btn)
        }
        copyButton.action = #selector(handleCopySHA)
        copyButton.toolTip = "Copy Commit SHA (⇧⌘C)"

        snapshotButton.action = #selector(toggleSnapshot)
        viewModeButton.action = #selector(handleToggleViewMode)
        viewModeButton.toolTip = "Toggle Tree / List View"

        closeButton.action = #selector(handleClose)
        closeButton.toolTip = "Close Commit Details (Esc)"

        // Subtle inset well for the virtualized changed files table
        rightContainer.addSubview(filesWell)

        configureScrollView(filesScrollView)
        filesTableView.style = .plain
        filesTableView.headerView = nil
        filesTableView.backgroundColor = .clear
        filesTableView.usesAlternatingRowBackgroundColors = false
        filesTableView.intercellSpacing = .zero
        filesTableView.rowHeight = Self.fileRowHeight
        filesTableView.selectionHighlightStyle = .none
        filesTableView.gridStyleMask = []
        filesTableView.focusRingType = .none
        filesTableView.allowsEmptySelection = true
        filesTableView.allowsMultipleSelection = false
        filesTableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        let col = NSTableColumn(identifier: InlineCommitFileCellView.columnIdentifier)
        col.resizingMask = .autoresizingMask
        filesTableView.addTableColumn(col)
        filesTableView.dataSource = self
        filesTableView.delegate = self
        filesTableView.onClickRow = { [weak self] row in
            self?.handleFileRowClick(row)
        }
        filesTableView.actionsForRow = { [weak self] row in
            guard let self, let sha = self.currentCommitID, let browser = self.callbacks?.browser,
                  self.displayRows.indices.contains(row), case .file(let file, _, _, _) = self.displayRows[row],
                  !self.showingSnapshot || self.snapshot?.submodules[file.path] == nil else { return [] }
            return browser.fileActions(at: sha, for: file)
        }
        filesTableView.onToolTipRow = { [weak self] row in
            self?.toolTipForFileRow(row) ?? ""
        }
        filesScrollView.documentView = filesTableView
        filesWell.addSubview(filesScrollView)

        // Loading / error / empty overlay
        loadingSpinner.style = .spinning
        loadingSpinner.controlSize = .small
        loadingSpinner.isDisplayedWhenStopped = false
        statusMessageLabel.font = .systemFont(ofSize: AppFont.control.size, weight: .regular)
        statusMessageLabel.textColor = .secondaryLabelColor
        statusMessageLabel.lineBreakMode = .byTruncatingTail
        filesStatusStack.addSubview(loadingSpinner)
        filesStatusStack.addSubview(statusMessageLabel)
        filesWell.addSubview(filesStatusStack)
    }

    private func configureScrollView(_ sv: NSScrollView) {
        sv.drawsBackground = false
        sv.backgroundColor = .clear
        sv.borderType = .noBorder
        sv.hasVerticalScroller = true
        sv.hasHorizontalScroller = false
        sv.autohidesScrollers = true
        sv.scrollerStyle = .overlay
        sv.contentView.drawsBackground = false
    }

    // MARK: Configuration

    func configure(
        row: CommitRowModel,
        columns: ColumnLayout,
        filesState: CommitPanelFilesState,
        filesViewMode: CommitFilesViewMode,
        callbacks: CommitPanelCallbacks
    ) {
        let snapshotChanged = currentCommitID != row.id || self.callbacks?.browser?.repo.url != callbacks.browser?.repo.url
        self.callbacks = callbacks
        let path = callbacks.browser?.store.commitPreview?.source.path
        if path != previewPath {
            previewPath = path
            filesTableView.enumerateAvailableRowViews { row, _ in
                (row.view(atColumn: 0) as? InlineCommitFileCellView)?.previewPath = path
            }
        }
        let commitChanged = currentCommitID != row.id || currentRow != row
        let columnsChanged = self.columns != columns
        let filesChanged = self.filesState != filesState || self.filesViewMode != filesViewMode

        currentCommitID = row.id
        if snapshotChanged {
            snapshotTask?.cancel()
            snapshot = nil
            snapshotRows = []
            collapsedFolders.removeAll()
        }
        currentRow = row
        self.columns = columns
        self.filesState = filesState
        self.filesViewMode = filesViewMode

        if commitChanged || columnsChanged {
            var headerColumns = columns
            headerColumns.showGraph = false
            headerStrip.configure(row: row, columns: headerColumns)
        }

        if commitChanged {
            copyFeedbackTask?.cancel()
            resetCopyButtonIcon()
            leftContentView.configure(
                row: row,
                onSelectParent: { [weak self] sha in
                    self?.callbacks?.onSelectParent(sha)
                },
                onCopySHA: { [weak self] in
                    self?.handleCopySHA()
                }
            )
            leftScrollView.contentView.scroll(to: .zero)
            leftScrollView.reflectScrolledClipView(leftScrollView.contentView)
            needsLayout = true
        }

        if filesChanged || commitChanged || snapshotChanged {
            updateViewModeButton()
            if !showingSnapshot || snapshotChanged { updateTree() }
        }

        if columnsChanged {
            needsLayout = true
        }
    }

    @objc private func toggleSnapshot() {
        callbacks?.browser?.store.commitPreview = nil
        showingSnapshot.toggle()
        updateTree()
    }

    private func updateTree() {
        let action = showingSnapshot ? "Show Changed Files" : "Show File Tree"
        snapshotButton.toolTip = action
        snapshotButton.setAccessibilityLabel(action)
        snapshotButton.image = NSImage(systemSymbolName: showingSnapshot ? "plusminus" : "folder", accessibilityDescription: action)?
            .withSymbolConfiguration(.init(pointSize: AppFont.control.size, weight: .regular))
        snapshotTask?.cancel()
        filesAdditionsLabel.isHidden = showingSnapshot
        filesDeletionsLabel.isHidden = showingSnapshot
        viewModeButton.isHidden = showingSnapshot
        needsLayout = true
        guard showingSnapshot else {
            updateFilesPane()
            return
        }
        filesHeaderTitle.stringValue = "File Tree"
        guard let browser = callbacks?.browser, let sha = currentCommitID else { return }
        if snapshot != nil {
            showSnapshot()
            return
        }
        showStatus("Loading file tree…", loading: true)
        snapshotTask = Task { [weak self] in
            do {
                let tree = try await browser.repo.snapshot(sha)
                let rows = await CommitFileDisplayRow.snapshotRows(for: tree)
                guard !Task.isCancelled, let self else { return }
                self.snapshot = tree
                self.snapshotRows = rows
                self.showSnapshot()
            } catch {
                guard !Task.isCancelled else { return }
                self?.showStatus(error.localizedDescription)
            }
        }
    }

    private func showSnapshot(resetScroll: Bool = true) {
        guard !snapshotRows.isEmpty else {
            showStatus("Empty repository tree")
            return
        }
        let rows = collapsedFolders.isEmpty ? snapshotRows : CommitFileDisplayRow.visibleRows(snapshotRows, collapsing: collapsedFolders)
        showRows(rows, resetScroll: resetScroll)
    }

    private func showStatus(_ message: String, loading: Bool = false) {
        displayRows = []
        filesTableView.reloadData()
        filesScrollView.isHidden = true
        filesStatusStack.isHidden = false
        if loading { loadingSpinner.startAnimation(nil) } else { loadingSpinner.stopAnimation(nil) }
        statusMessageLabel.stringValue = message
        needsLayout = true
    }

    private func showRows(_ rows: [CommitFileDisplayRow], resetScroll: Bool = true) {
        // Reset while the old document still spans the scrolled viewport. Reloading
        // a shorter list first can leave AppKit laying out rows beyond its end.
        if resetScroll {
            filesScrollView.contentView.scroll(to: .zero)
            filesScrollView.reflectScrolledClipView(filesScrollView.contentView)
        }
        displayRows = rows
        filesStatusStack.isHidden = true
        loadingSpinner.stopAnimation(nil)
        filesScrollView.isHidden = false
        filesTableView.reloadData()
        needsLayout = true
    }

    private func updateViewModeButton() {
        let nextMode = filesViewMode.toggled
        let config = NSImage.SymbolConfiguration(pointSize: AppFont.control.size, weight: .regular)
        viewModeButton.image = NSImage(systemSymbolName: filesViewMode.symbol, accessibilityDescription: filesViewMode.title)?
            .withSymbolConfiguration(config)
        viewModeButton.toolTip = "Switch to \(nextMode.title)"
    }

    private func updateFilesPane() {
        filesHeaderTitle.stringValue = "Changed Files"
        filesAdditionsLabel.stringValue = ""
        filesDeletionsLabel.stringValue = ""
        switch filesState {
        case .loading:
            showStatus("Loading files…", loading: true)
        case .failed(let message):
            showStatus(message)
        case .loaded(let files):
            filesHeaderTitle.stringValue = "Changed Files (\(files.count))"
            let additions = files.reduce(0) { $0 + $1.additions }
            let deletions = files.reduce(0) { $0 + $1.deletions }
            filesAdditionsLabel.stringValue = additions > 0 ? "+\(additions)" : ""
            filesDeletionsLabel.stringValue = deletions > 0 ? "−\(deletions)" : ""

            if files.isEmpty {
                showStatus("No file changes")
            } else {
                showRows(CommitFileDisplayRow.build(from: files, mode: filesViewMode))
            }
        }
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        let w = bounds.width
        let h = bounds.height
        guard w > 60, h > 40 else { return }

        let headerH = GraphMetrics.rowHeight + 2
        headerStrip.frame = CGRect(x: 0, y: 0, width: w, height: headerH)

        let bodyLeading: CGFloat = 14
        let bodyTrailing: CGFloat = 12
        headerDivider.frame = CGRect(x: bodyLeading, y: headerH, width: max(0, w - bodyLeading - bodyTrailing), height: 1)

        // Split detail body into left (author + metadata + message) and right (changed files).
        let bodyY = headerH + 1
        let bodyH = max(0, h - bodyY)
        let bodyW = max(0, w - bodyLeading - bodyTrailing)
        guard bodyW > 120, bodyH > 20 else { return }

        let splitGap: CGFloat = 14
        let leftFraction: CGFloat = bodyW >= 660 ? 0.52 : 0.49
        let leftW = max(140, floor((bodyW - splitGap) * leftFraction))
        let dividerX = bodyLeading + leftW + floor(splitGap * 0.5)
        let rightX = bodyLeading + leftW + splitGap
        let rightW = max(0, bodyW - leftW - splitGap)

        // Let the shadow fade into the panel margins without moving the card or message.
        let margin = InlineCommitMetadataView.shadowMargin
        let scrollWidth = leftW - 6 + 2 * margin
        leftScrollView.frame = CGRect(x: bodyLeading - margin, y: bodyY, width: scrollWidth, height: bodyH)
        let leftContentHeight = leftContentView.layoutForWidth(scrollWidth)
        leftContentView.frame = CGRect(x: 0, y: 0, width: scrollWidth, height: max(bodyH, leftContentHeight))

        splitDivider.frame = CGRect(x: dividerX, y: bodyY + 12, width: 1, height: max(0, bodyH - 24))
        rightContainer.frame = CGRect(x: rightX, y: bodyY, width: rightW, height: bodyH)

        // Right pane header: title + stats on left, floating Liquid Glass action capsule on right.
        let topPad: CGFloat = 8
        let rightHeaderH = Self.rightHeaderHeight
        let capsuleButtons = [copyButton, viewModeButton, snapshotButton, closeButton].filter { !$0.isHidden }
        let btnW: CGFloat = 22
        let btnH: CGFloat = 22
        let capsulePadX: CGFloat = 0
        let btnGap: CGFloat = 2
        let capsuleW = capsulePadX * 2 + CGFloat(capsuleButtons.count) * btnW + CGFloat(capsuleButtons.count - 1) * btnGap
        let capsuleH: CGFloat = 22
        let capsuleX = max(0, rightW - capsuleW)
        let capsuleY = topPad + floor((rightHeaderH - capsuleH) * 0.5)
        actionCapsule.frame = CGRect(x: capsuleX, y: capsuleY, width: capsuleW, height: capsuleH)

        var bx = capsulePadX
        for btn in capsuleButtons {
            btn.frame = CGRect(x: bx, y: floor((capsuleH - btnH) * 0.5), width: btnW, height: btnH)
            bx += btnW + btnGap
        }

        filesHeaderTitle.sizeToFit()
        filesAdditionsLabel.sizeToFit()
        filesDeletionsLabel.sizeToFit()

        let titleY = topPad + floor((rightHeaderH - 15) * 0.5)
        let maxHeaderRight = max(0, capsuleX - 8)
        let titleW = min(ceil(filesHeaderTitle.frame.width), maxHeaderRight)
        filesHeaderTitle.frame = CGRect(x: 2, y: titleY, width: titleW, height: 15)

        var statX = 2 + titleW + 8
        let addW = filesAdditionsLabel.stringValue.isEmpty ? 0 : ceil(filesAdditionsLabel.frame.width)
        if addW > 0 && statX + addW <= maxHeaderRight {
            filesAdditionsLabel.frame = CGRect(x: statX, y: titleY, width: addW, height: 15)
            statX += addW + 5
        } else {
            filesAdditionsLabel.frame = .zero
        }
        let delW = filesDeletionsLabel.stringValue.isEmpty ? 0 : ceil(filesDeletionsLabel.frame.width)
        if delW > 0 && statX + delW <= maxHeaderRight {
            filesDeletionsLabel.frame = CGRect(x: statX, y: titleY, width: delW, height: 15)
        } else {
            filesDeletionsLabel.frame = .zero
        }

        // Files well below header.
        let wellY = topPad + rightHeaderH + 4
        let wellH = max(0, bodyH - wellY - 10)
        filesWell.frame = CGRect(x: 0, y: wellY, width: rightW, height: wellH)
        filesScrollView.frame = CGRect(x: 0, y: 4, width: rightW, height: max(0, wellH - 8))
        if let col = filesTableView.tableColumns.first {
            col.width = max(40, rightW)
        }

        filesStatusStack.frame = CGRect(x: 0, y: 0, width: rightW, height: wellH)
        let spinnerSize: CGFloat = 14
        let showSpinner = !loadingSpinner.isHidden
        statusMessageLabel.sizeToFit()
        let msgW = min(ceil(statusMessageLabel.frame.width), max(0, rightW - 24 - (showSpinner ? spinnerSize + 6 : 0)))
        let msgH = max(15, ceil(statusMessageLabel.frame.height))
        let totalW = msgW + (showSpinner ? spinnerSize + 6 : 0)
        let startX = max(10, floor((rightW - totalW) * 0.5))
        let centerY = floor((wellH - msgH) * 0.5)
        if showSpinner {
            loadingSpinner.frame = CGRect(x: startX, y: floor((wellH - spinnerSize) * 0.5), width: spinnerSize, height: spinnerSize)
            statusMessageLabel.frame = CGRect(x: startX + spinnerSize + 6, y: centerY, width: msgW, height: msgH)
        } else {
            loadingSpinner.frame = .zero
            statusMessageLabel.frame = CGRect(x: startX, y: centerY, width: msgW, height: msgH)
        }
    }

    // MARK: Actions

    @objc private func handleClose() {
        callbacks?.onClose()
    }

    @objc private func handleCopySHA() {
        guard let sha = currentCommitID else { return }
        callbacks?.onCopySHA(sha)
        let config = NSImage.SymbolConfiguration(pointSize: AppFont.control.size, weight: .semibold)
        copyButton.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "Copied")?
            .withSymbolConfiguration(config)
        copyButton.color = Palette.additionNS
        leftContentView.showCopiedFeedback(true)
        copyFeedbackTask?.cancel()
        copyFeedbackTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.2))
            guard !Task.isCancelled else { return }
            self?.resetCopyButtonIcon()
        }
    }

    private func resetCopyButtonIcon() {
        let config = NSImage.SymbolConfiguration(pointSize: AppFont.control.size, weight: .regular)
        copyButton.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy SHA")?
            .withSymbolConfiguration(config)
        copyButton.color = .tertiaryLabelColor
        leftContentView.showCopiedFeedback(false)
    }

    @objc private func handleToggleViewMode() {
        callbacks?.onToggleFilesViewMode()
    }

    private func handleFileRowClick(_ row: Int) {
        guard let sha = currentCommitID, displayRows.indices.contains(row) else { return }
        switch displayRows[row] {
        case .folder(_, let path, _):
            guard showingSnapshot else { return }
            if !collapsedFolders.insert(path).inserted { collapsedFolders.remove(path) }
            showSnapshot(resetScroll: false)
        case .file(let file, _, _, _):
            guard !showingSnapshot || snapshot?.submodules[file.path] == nil else { return }
            callbacks?.browser?.preview(sha, file.path, showFile: showingSnapshot)
        }
    }

    private func toolTipForFileRow(_ row: Int) -> String? {
        guard displayRows.indices.contains(row) else { return nil }
        switch displayRows[row] {
        case .folder(_, let fullPath, _):
            return fullPath
        case .file(let file, _, _, _):
            if showingSnapshot, let oid = snapshot?.submodules[file.path] {
                return "\(file.path) · Submodule \(oid)"
            }
            return file.oldPath.map { "\($0) → \(file.path)" } ?? file.path
        }
    }

    // MARK: Accessibility

    override func isAccessibilityElement() -> Bool { false }
}

// MARK: - Files Table DataSource & Delegate

extension BottomCommitDetailView: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        displayRows.count
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard displayRows.indices.contains(row) else { return nil }
        let cell: InlineCommitFileCellView
        if let reused = tableView.makeView(withIdentifier: InlineCommitFileCellView.reuseIdentifier, owner: self) as? InlineCommitFileCellView {
            cell = reused
        } else {
            cell = InlineCommitFileCellView()
            cell.identifier = InlineCommitFileCellView.reuseIdentifier
        }
        let isHovered = filesTableView.hoveredRowIndex == row
        let item = displayRows[row]
        var symbol: String?
        if showingSnapshot, case .file(let file, _, _, _) = item {
            if snapshot?.submodules[file.path] != nil { symbol = "shippingbox" }
            else if snapshot?.links.contains(file.path) == true { symbol = "link" }
            else { symbol = "doc" }
        }
        cell.previewPath = previewPath
        cell.configure(item, showDirectory: !showingSnapshot && filesViewMode == .list,
                       isHovered: isHovered, snapshotSymbol: symbol)
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let rowView: InlineFileTableRowView
        if let reused = tableView.makeView(withIdentifier: InlineFileTableRowView.reuseIdentifier, owner: self) as? InlineFileTableRowView {
            rowView = reused
        } else {
            rowView = InlineFileTableRowView()
            rowView.identifier = InlineFileTableRowView.reuseIdentifier
        }
        return rowView
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        false
    }
}

// MARK: - Commit header

/// Shows the selected commit even when its row has scrolled out of view.
@MainActor
private final class CommitPanelHeaderView: NSView {
    private var row: CommitRowModel?
    private var columns = ColumnLayout(showGraph: true, graphWidth: 56, showDate: true, showAuthor: true)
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

    func configure(row: CommitRowModel, columns: ColumnLayout) {
        self.row = row
        self.columns = columns
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let row, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()

        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        CommitGraphRowRenderer.drawCommit(
            row,
            columns: columns,
            isSelected: false,
            isHovered: false,
            scale: scale,
            in: ctx,
            bounds: bounds,
            drawBackground: false,
            drawGraph: false
        )
        ctx.restoreGState()
    }
}

// MARK: - Left Pane: Author Avatar + Metadata Chips + Commit Message

@MainActor
final class InlineCommitMetadataView: NSView {
    private static let paddingTop: CGFloat = 10
    private static let paddingBottom: CGFloat = 12
    private static let avatarSize: CGFloat = 34
    private static let labelColumnWidth: CGFloat = 52

    static let shadowMargin: CGFloat = 12

    private final class MetadataCard: NSView {
        override var isFlipped: Bool { true }

        override func draw(_ dirtyRect: NSRect) {
            let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25),
                                    xRadius: Radius.panel, yRadius: Radius.panel)
            NSColor.textBackgroundColor.setFill()
            path.fill()
            NSColor.separatorColor.setStroke()
            path.lineWidth = 0.5
            path.stroke()
        }
    }

    private let card = MetadataCard()
    private let avatarView = InlineAvatarView()
    private let authorNameLabel = InlineCommitMetadataView.makeSingleLineLabel(
        font: .systemFont(ofSize: AppFont.subtitle.size, weight: .semibold),
        color: .labelColor,
        selectable: true
    )
    private let dateLabel = InlineCommitMetadataView.makeSingleLineLabel(
        font: .systemFont(ofSize: AppFont.detail.size, weight: .regular),
        color: .secondaryLabelColor,
        selectable: false
    )

    private let divider = SoftDividerView()
    private let commitCaptionLabel = InlineCommitMetadataView.makeSingleLineLabel(
        font: .systemFont(ofSize: AppFont.caption.size, weight: .medium),
        color: .secondaryLabelColor,
        selectable: false
    )
    private let shaChip = InlineSHAChipView()
    private let parentCaptionLabel = InlineCommitMetadataView.makeSingleLineLabel(
        font: .systemFont(ofSize: AppFont.caption.size, weight: .medium),
        color: .secondaryLabelColor,
        selectable: false
    )
    private var parentButtons: [InlineParentCapsuleButton] = []

    private let subjectLabel = InlineCommitMetadataView.makeWrappingLabel(
        font: .systemFont(ofSize: AppFont.subtitle.size, weight: .semibold),
        color: .labelColor
    )
    private let bodyLabel = InlineCommitMetadataView.makeWrappingLabel(
        font: .systemFont(ofSize: AppFont.row.size, weight: .regular),
        color: .secondaryLabelColor
    )

    private var hasBody = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        commitCaptionLabel.stringValue = "Commit"
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.075)
        shadow.shadowBlurRadius = 8
        // The metadata view is flipped, so positive Y falls below the card.
        shadow.shadowOffset = CGSize(width: 0, height: 4)
        card.wantsLayer = true
        card.shadow = shadow
        addSubview(card)
        for view in [avatarView, authorNameLabel, dateLabel, divider, commitCaptionLabel, shaChip, parentCaptionLabel] {
            card.addSubview(view)
        }
        addSubview(subjectLabel)
        addSubview(bodyLabel)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    func configure(
        row: CommitRowModel,
        onSelectParent: @escaping (String) -> Void,
        onCopySHA: @escaping () -> Void
    ) {
        let commit = row.commit

        avatarView.configure(email: commit.authorEmail, initials: row.authorInitials, colorIndex: row.authorColorIndex)
        authorNameLabel.stringValue = commit.authorName
        // One secondary line under the name: "email · date" (the inspector stacks the same two values).
        dateLabel.stringValue = [commit.authorEmail, commit.date.longGraphDate].filter { !$0.isEmpty }.joined(separator: " · ")
        dateLabel.toolTip = commit.authorEmail.isEmpty ? nil : commit.authorEmail

        shaChip.configure(sha: commit.id, onCopy: onCopySHA)

        parentCaptionLabel.stringValue = commit.parents.count > 1 ? "Parents" : "Parent"
        parentCaptionLabel.isHidden = commit.parents.isEmpty

        for btn in parentButtons { btn.removeFromSuperview() }
        parentButtons.removeAll(keepingCapacity: true)
        for sha in commit.parents {
            let btn = InlineParentCapsuleButton(sha: sha, accent: .controlAccentColor, onClick: onSelectParent)
            card.addSubview(btn)
            parentButtons.append(btn)
        }

        subjectLabel.stringValue = commit.subject
        hasBody = !commit.body.isEmpty
        bodyLabel.stringValue = commit.body
        bodyLabel.isHidden = !hasBody
    }

    func showCopiedFeedback(_ copied: Bool) {
        shaChip.showCopiedFeedback(copied)
    }

    @discardableResult
    func layoutForWidth(_ width: CGFloat) -> CGFloat {
        let innerW = max(100, width - 2 * Self.shadowMargin)
        let inset: CGFloat = 12
        let contentWidth = innerW - 2 * inset
        var y = inset

        // Author block, as in CommitDetailView: name, then email and date in secondary.
        avatarView.frame = CGRect(x: inset, y: y, width: Self.avatarSize, height: Self.avatarSize)
        let textX = inset + Self.avatarSize + 10
        let textW = max(60, innerW - inset - textX)
        authorNameLabel.frame = CGRect(x: textX, y: y - 1, width: textW, height: 19)
        dateLabel.frame = CGRect(x: textX, y: y + 19, width: textW, height: 15)
        y += Self.avatarSize + 10

        divider.frame = CGRect(x: inset, y: y, width: contentWidth, height: 1)
        y += 1 + 9

        // Labeled rows, as in CommitDetailView: "Commit" + SHA with copy, "Parent(s)" + accent capsules.
        let rowH: CGFloat = 18
        let valueX = inset + Self.labelColumnWidth + 8
        let valueW = max(40, innerW - inset - valueX)
        commitCaptionLabel.frame = CGRect(x: inset, y: y + 2, width: Self.labelColumnWidth, height: 14)
        shaChip.frame = CGRect(x: valueX, y: y, width: shaChip.idealWidth(maxWidth: valueW), height: rowH)
        y += rowH

        if !parentButtons.isEmpty {
            y += 8
            parentCaptionLabel.frame = CGRect(x: inset, y: y + 2, width: Self.labelColumnWidth, height: 14)
            var chipX = valueX
            for btn in parentButtons {
                let sz = btn.intrinsicContentSize
                if chipX > valueX && chipX + sz.width > innerW - inset {
                    chipX = valueX
                    y += rowH + 4
                }
                btn.frame = CGRect(x: chipX, y: y + floor((rowH - sz.height) * 0.5), width: sz.width, height: sz.height)
                chipX += sz.width + 6
            }
            y += rowH
        } else {
            parentCaptionLabel.frame = .zero
        }
        card.frame = CGRect(x: Self.shadowMargin, y: Self.paddingTop, width: innerW, height: y + inset)
        y = card.frame.maxY + 14

        // Commit subject + body
        let subjectHeight = measureWrappingHeight(subjectLabel, width: innerW)
        subjectLabel.frame = CGRect(x: Self.shadowMargin, y: y, width: innerW, height: subjectHeight)
        y += subjectHeight

        if hasBody {
            y += 6
            let bodyHeight = measureWrappingHeight(bodyLabel, width: innerW)
            bodyLabel.frame = CGRect(x: Self.shadowMargin, y: y, width: innerW, height: bodyHeight)
            y += bodyHeight
        } else {
            bodyLabel.frame = .zero
        }

        return y + Self.paddingBottom
    }

    private func measureWrappingHeight(_ field: NSTextField, width: CGFloat) -> CGFloat {
        guard width > 0, !field.stringValue.isEmpty, let cell = field.cell else { return 0 }
        let rect = cell.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: .greatestFiniteMagnitude))
        return ceil(rect.height)
    }

    private static func makeSingleLineLabel(font: NSFont, color: NSColor, selectable: Bool) -> NSTextField {
        let tf = NSTextField(labelWithString: "")
        tf.font = font
        tf.textColor = color
        tf.isSelectable = selectable
        tf.lineBreakMode = .byTruncatingMiddle
        tf.maximumNumberOfLines = 1
        return tf
    }

    private static func makeWrappingLabel(font: NSFont, color: NSColor) -> NSTextField {
        let tf = NSTextField(wrappingLabelWithString: "")
        tf.font = font
        tf.textColor = color
        tf.isSelectable = true
        tf.lineBreakMode = .byWordWrapping
        return tf
    }
}

/// Pure-AppKit gradient circle avatar matching `AvatarView`.
private final class InlineAvatarView: NSView {
    private static let colorSpace = CGColorSpaceCreateDeviceRGB()
    private var email = ""
    private var initials = "?"
    private var colorIndex = 0

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        NotificationCenter.default.addObserver(self, selector: #selector(avatarsDidChange), name: .avatarsDidChange, object: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isOpaque: Bool { false }

    @objc private func avatarsDidChange(_ note: Notification) {
        if let changed = note.object as? String, changed != AvatarSource.normalize(email) { return }
        needsDisplay = true
    }

    func configure(email: String, initials: String, colorIndex: Int) {
        guard self.email != email || self.initials != initials || self.colorIndex != colorIndex else { return }
        self.email = email
        self.initials = initials
        self.colorIndex = colorIndex
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let rect = bounds
        ctx.saveGState()
        ctx.addEllipse(in: rect)
        ctx.clip()

        if let picture = AvatarStore.shared.image(for: email) {
            ctx.interpolationQuality = .high
            ctx.draw(picture, in: rect)
            ctx.restoreGState()
            return
        }

        let lane = Palette.laneNSColor(colorIndex)
        let colors = [lane.withAlphaComponent(0.9).cgColor, lane.withAlphaComponent(0.6).cgColor] as CFArray
        if let grad = CGGradient(colorsSpace: Self.colorSpace, colors: colors, locations: [0, 1]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: rect.midX, y: rect.maxY),
                end: CGPoint(x: rect.midX, y: rect.minY),
                options: []
            )
        }
        ctx.restoreGState()

        let font = NSFont.systemFont(ofSize: rect.height * 0.4, weight: .semibold)
        let str = initials as NSString
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
        let sz = str.size(withAttributes: attrs)
        str.draw(at: CGPoint(x: (rect.width - sz.width) * 0.5, y: (rect.height - sz.height) * 0.5), withAttributes: attrs)
    }
}

/// Subtle pill displaying the commit SHA with a quick inline copy icon.
@MainActor
private final class InlineSHAChipView: NSView {
    private let shaLabel = NSTextField(labelWithString: "")
    private let copyButton: RowControlButton
    private var onCopy: (() -> Void)?

    override init(frame frameRect: NSRect) {
        let iconFont = NSFont.systemFont(ofSize: AppFont.caption.size, weight: .regular)
        copyButton = RowControlButton(title: "", symbol: "doc.on.doc", font: iconFont, symbolWeight: .medium, color: .secondaryLabelColor)
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerCurve = .continuous

        shaLabel.font = .monospacedSystemFont(ofSize: AppFont.caption.size, weight: .regular)
        shaLabel.textColor = .labelColor
        shaLabel.isSelectable = true
        shaLabel.lineBreakMode = .byTruncatingMiddle
        shaLabel.maximumNumberOfLines = 1
        addSubview(shaLabel)

        copyButton.hoverColor = .labelColor
        copyButton.toolTip = "Copy full SHA"
        copyButton.target = self
        copyButton.action = #selector(clickedCopy)
        addSubview(copyButton)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var isFlipped: Bool { true }

    func configure(sha: String, onCopy: @escaping () -> Void) {
        self.onCopy = onCopy
        shaLabel.stringValue = sha
        shaLabel.toolTip = sha
        needsLayout = true
    }

    func showCopiedFeedback(_ copied: Bool) {
        let symbol = copied ? "checkmark" : "doc.on.doc"
        let weight: NSFont.Weight = copied ? .semibold : .medium
        let config = NSImage.SymbolConfiguration(pointSize: AppFont.caption.size, weight: weight)
        copyButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: copied ? "Copied" : "Copy SHA")?
            .withSymbolConfiguration(config)
        copyButton.color = copied ? Palette.additionNS : .secondaryLabelColor
    }

    func idealWidth(maxWidth: CGFloat) -> CGFloat {
        let str = shaLabel.stringValue as NSString
        let textW = ceil(str.size(withAttributes: [.font: shaLabel.font ?? NSFont.monospacedSystemFont(ofSize: AppFont.caption.size, weight: .regular)]).width)
        return min(maxWidth, textW + 6 + 16)
    }

    override func layout() {
        super.layout()
        let btnSize: CGFloat = 16
        let textW = max(20, bounds.width - 6 - btnSize)
        shaLabel.frame = CGRect(x: 0, y: floor((bounds.height - 15) * 0.5), width: textW, height: 15)
        copyButton.frame = CGRect(x: bounds.width - btnSize, y: floor((bounds.height - btnSize) * 0.5), width: btnSize, height: btnSize)
    }

    @objc private func clickedCopy() {
        onCopy?()
    }
}

/// Capsule button for parent SHAs, matching `CommitDetailView`'s accent-tinted capsule pills.
private final class InlineParentCapsuleButton: NSButton {
    private let sha: String
    private let accent: NSColor
    private let onClick: (String) -> Void
    private var hovering = false
    private var hoverArea: NSTrackingArea?

    init(sha: String, accent: NSColor, onClick: @escaping (String) -> Void) {
        self.sha = sha
        self.accent = accent
        self.onClick = onClick
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        wantsLayer = true
        layer?.cornerCurve = .continuous
        toolTip = "Go to parent \(sha.prefix(8))"
        target = self
        action = #selector(clicked)
        updateAppearance()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: NSSize {
        let str = String(sha.prefix(8)) as NSString
        let size = str.size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: AppFont.caption.size, weight: .regular)])
        return NSSize(width: ceil(size.width) + 14, height: ceil(size.height) + 4)
    }

    override func layout() {
        super.layout()
        layer?.cornerRadius = bounds.height * 0.5
    }

    private func updateAppearance() {
        let str = String(sha.prefix(8))
        attributedTitle = NSAttributedString(
            string: str,
            attributes: [
                .font: NSFont.monospacedSystemFont(ofSize: AppFont.caption.size, weight: .regular),
                .foregroundColor: accent,
            ]
        )
        layer?.backgroundColor = accent.withAlphaComponent(hovering ? 0.26 : 0.16).cgColor
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateAppearance()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        updateAppearance()
    }

    @objc private func clicked() {
        onClick(sha)
    }
}

// MARK: - Right Pane: Virtualized File Tree / List Table

final class InlineCommitFilesTableView: NSTableView, NSViewToolTipOwner {
    var onClickRow: ((Int) -> Void)?
    var onToolTipRow: ((Int) -> String)?
    var actionsForRow: ((Int) -> [CommitBrowser.FileAction])?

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
        return hit is InlineCommitFileCellView || hit is InlineFileTableRowView ? self : hit
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let index = row(at: convert(event.locationInWindow, from: nil))
        guard index >= 0, let actions = actionsForRow?(index), !actions.isEmpty else { return nil }
        let menu = NSMenu()
        for action in actions {
            if action.startsGroup { menu.addItem(.separator()) }
            let item = menu.addItem(withTitle: action.title, action: #selector(performFileAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action
        }
        return menu
    }

    @objc private func performFileAction(_ sender: NSMenuItem) {
        (sender.representedObject as? CommitBrowser.FileAction)?.perform()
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
        guard let cell = view(atColumn: 0, row: row, makeIfNecessary: false) as? InlineCommitFileCellView else { return }
        cell.setHovered(row == hoveredRowIndex)
    }

    func view(_ view: NSView, stringForToolTip tag: NSView.ToolTipTag, point: NSPoint, userData data: UnsafeMutableRawPointer?) -> String {
        let r = row(at: point)
        guard r >= 0 else { return "" }
        return onToolTipRow?(r) ?? ""
    }
}

private final class InlineFileTableRowView: NSTableRowView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("InlineFileTableRowView")
    override var isOpaque: Bool { false }
    override func drawBackground(in dirtyRect: NSRect) {}
    override func drawSelection(in dirtyRect: NSRect) {}
    override func drawSeparator(in dirtyRect: NSRect) {}
}

@MainActor
final class InlineCommitFileCellView: NSView {
    static let columnIdentifier = NSUserInterfaceItemIdentifier("InlineCommitFileColumn")
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("InlineCommitFileCell")

    private static let folderFont = NSFont.systemFont(ofSize: AppFont.control.size, weight: .medium)
    private static let fileNameFont = NSFont.systemFont(ofSize: AppFont.row.size, weight: .medium)
    private static let dirFont = NSFont.systemFont(ofSize: AppFont.label.size, weight: .regular)
    private static let statFont = NSFont.monospacedSystemFont(ofSize: AppFont.caption.size, weight: .medium)
    private static let folderSymbolConfig = NSImage.SymbolConfiguration(pointSize: AppFont.caption.size, weight: .medium)
    private static let folderIcon: NSImage? = NSImage(systemSymbolName: "folder.fill", accessibilityDescription: nil)?
        .withSymbolConfiguration(folderSymbolConfig)

    var previewPath: String? {
        didSet { if oldValue != previewPath { needsDisplay = true } }
    }
    private var item: CommitFileDisplayRow?
    private var snapshotSymbol: String?
    private var showDirectory = false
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
        if case .file = item {
            addCursorRect(bounds, cursor: .pointingHand)
        }
    }

    func configure(_ item: CommitFileDisplayRow, showDirectory: Bool, isHovered: Bool, snapshotSymbol: String? = nil) {
        if self.item == item && self.snapshotSymbol == snapshotSymbol && self.showDirectory == showDirectory && self.isHovered == isHovered {
            return
        }
        let wasFile: Bool = { if case .file = self.item { return true }; return false }()
        let isFile: Bool = { if case .file = item { return true }; return false }()
        self.item = item
        self.snapshotSymbol = snapshotSymbol
        self.showDirectory = showDirectory
        self.isHovered = isHovered
        if wasFile != isFile {
            window?.invalidateCursorRects(for: self)
        }
        needsDisplay = true
    }

    func setHovered(_ hovered: Bool) {
        guard isHovered != hovered else { return }
        isHovered = hovered
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let item, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let h = bounds.height
        let w = bounds.width

        switch item {
        case .folder(let name, _, let depth):
            let x = 10 + CGFloat(depth) * 14
            var cursorX = x
            if let base = Self.folderIcon {
                let tinted = base.withSymbolConfiguration(.init(paletteColors: [.secondaryLabelColor])) ?? base
                let sz = tinted.size
                let iconRect = CGRect(x: cursorX, y: floor((h - sz.height) * 0.5), width: sz.width, height: sz.height)
                tinted.draw(in: iconRect)
                cursorX += sz.width + 6
            }
            let availW = max(0, w - cursorX - 10)
            drawLine(name, font: Self.folderFont, color: .secondaryLabelColor, x: cursorX, width: availW, rowHeight: h, in: ctx)

        case .file(let file, let name, let directory, let depth):
            let isPreviewed = previewPath == file.path
            if isHovered || isPreviewed {
                let bgRect = CGRect(x: 4, y: 1, width: max(0, w - 8), height: max(0, h - 2))
                let path = CGPath(roundedRect: bgRect, cornerWidth: Radius.chip, cornerHeight: Radius.chip, transform: nil)
                ctx.saveGState()
                let color = isPreviewed ? NSColor.controlAccentColor.withAlphaComponent(0.16) : NSColor.labelColor.withAlphaComponent(0.07)
                ctx.setFillColor(color.cgColor)
                ctx.addPath(path)
                ctx.fillPath()
                ctx.restoreGState()
            }

            let indentX = 10 + CGFloat(depth) * 14

            // Status badge: the shared solid FileStatusBadge, as in the inspector and Changes list.
            let badgeSize = FileStatusBadge.side
            if let snapshotSymbol {
                let icon = NSImage(systemSymbolName: snapshotSymbol, accessibilityDescription: nil)?
                    .withSymbolConfiguration(Self.folderSymbolConfig)?
                    .withSymbolConfiguration(.init(paletteColors: [.secondaryLabelColor]))
                if let icon {
                    let size = icon.size
                    icon.draw(in: CGRect(x: indentX + (badgeSize - size.width) / 2, y: floor((h - size.height) / 2), width: size.width, height: size.height))
                }
            } else {
                FileStatusBadge.draw(file.status, at: CGPoint(x: indentX, y: floor((h - badgeSize) * 0.5)), in: ctx)
            }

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

            // File name (+ muted directory in flat list mode)
            let nameX = indentX + badgeSize + 8
            let availW = max(0, rightEdge - nameX)
            if availW > 2 {
                if showDirectory && !directory.isEmpty {
                    let nameW = min(availW, ceil(measureWidth(name, font: Self.fileNameFont)))
                    drawLine(name, font: Self.fileNameFont, color: .labelColor, x: nameX, width: nameW, rowHeight: h, in: ctx)
                    let dirX = nameX + nameW + 6
                    let dirW = max(0, rightEdge - dirX)
                    if dirW > 12 {
                        drawLine(directory, font: Self.dirFont, color: .secondaryLabelColor, x: dirX, width: dirW, rowHeight: h, truncation: .start, in: ctx)
                    }
                } else {
                    drawLine(name, font: Self.fileNameFont, color: .labelColor, x: nameX, width: availW, rowHeight: h, truncation: .middle, in: ctx)
                }
            }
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

// MARK: - Small AppKit Surface Helpers

private final class FlippedContainerView: NSView {
    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
}

private final class SoftDividerView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(isDark ? 0.08 : 0.07).cgColor
    }
}

/// Plain container for the files list: no inset fill or border.
private final class SubtleInsetWellView: NSView {
    override var isFlipped: Bool { true }
}
