import AppKit

// Drag and drop in the commit graph: what a drag carries, how it looks, and the controller that turns mouse positions
// into drop targets and drops into the menu of `DropActionResolver`. Nothing here writes to the store while a drag
// moves, so SwiftUI doesn't re-render during it.

extension NSPasteboard.PasteboardType {
    /// `GraphDragPayload` as JSON. Only Graph reads it; other apps get the plain-text twin.
    static let graphObject = NSPasteboard.PasteboardType("com.trongduong.graph.gitobject")
}

/// What `GraphTableView` needs to start a drag.
struct GraphDragStart {
    let payload: GraphDragPayload
    let image: NSImage
}

/// Where a drag is over, in row coordinates: the badge's horizontal extent, or the whole row.
struct GraphDropHit: Equatable {
    let target: GraphDropTarget
    var minX: CGFloat?
    var maxX: CGFloat?
    var hint: String
    /// False when the drop isn't possible here: the target is outlined faintly with the reason, and nothing drops.
    var accepted = true
}

// MARK: - Controller

@MainActor
final class GraphDragController {
    weak var table: GraphTableView?

    private var context: GraphDropContext?
    private var currentTarget: GraphDropTarget?
    private var currentItem: GraphDragItem?
    private var facts: [GraphDropTarget: GraphDropFacts] = [:]
    private var factTasks: [GraphDropTarget: Task<GraphDropFacts, Never>] = [:]
    private var menuActions: [Int: () -> Void] = [:]
    private lazy var menuTarget = MenuTarget(owner: self)

    /// What is under the point a drag starts from, or nil when nothing there can be dragged.
    func begin(row: Int, point: CGPoint, rowWidth: CGFloat, snapshot: CommitGraphTableSnapshot,
               actions: CommitGraphTableActions) -> GraphDragStart? {
        guard let context = actions.dropContext() else { return nil }
        guard let commitRow = snapshot.commit(atTableRow: row) else { return nil }
        let commit = commitRow.commit
        let item: GraphDragItem
        switch CommitGraphRowRenderer.badgeHit(at: point, row: commitRow, columns: snapshot.columns, rowWidth: rowWidth) {
        case .badge(let badge):
            switch badge.kind {
            case .local: item = .branch(name: badge.label, sha: commit.id)
            case .remote: item = .remoteBranch(name: badge.label, sha: commit.id)
            case .tag: item = .tag(name: badge.label, sha: commit.id)
            case .head: item = .commit(sha: commit.id, subject: commit.subject)
            }
        case .remote(let remote, let badge):
            item = .remoteBranch(name: "\(remote)/\(badge.label)", sha: commit.id)
        case .overflow:
            return nil
        case nil:
            item = .commit(sha: commit.id, subject: commit.subject)
        }
        self.context = context
        return GraphDragStart(payload: GraphDragPayload(repositoryPath: context.repositoryPath, item: item),
                             image: GraphDragImage.make(for: item))
    }

    /// A drag came into this graph (from itself or another tab): take a fresh look at the repository.
    func enter(actions: CommitGraphTableActions) {
        context = actions.dropContext()
        currentTarget = nil
        currentItem = nil
        facts.removeAll()
        for task in factTasks.values { task.cancel() }
        factTasks.removeAll()
    }

    func exit() {
        currentTarget = nil
    }

    /// The target under a point, if the dragged item can land there. Cheap: called on every mouse move.
    func update(payload: GraphDragPayload, row: Int, point: CGPoint, rowWidth: CGFloat,
                snapshot: CommitGraphTableSnapshot, actions: CommitGraphTableActions) -> GraphDropHit? {
        guard let context, payload.repositoryPath == context.repositoryPath,
              let commitRow = snapshot.commit(atTableRow: row) else { return nil }
        let sha = commitRow.commit.id
        var hit: GraphDropHit
        switch CommitGraphRowRenderer.badgeHitSpan(at: point, row: commitRow, columns: snapshot.columns, rowWidth: rowWidth) {
        case let (.badge(badge), minX, maxX)?:
            let target: GraphDropTarget
            switch badge.kind {
            case .local: target = .branch(name: badge.label, sha: sha)
            case .remote: target = .remoteBranch(name: badge.label, sha: sha)
            case .head: target = .detachedHead(sha: sha)
            case .tag: return nil
            }
            hit = GraphDropHit(target: target, minX: minX, maxX: maxX, hint: "")
        case let (.remote(remote, of: badge), minX, maxX)?:
            hit = GraphDropHit(target: .remoteBranch(name: "\(remote)/\(badge.label)", sha: sha), minX: minX, maxX: maxX, hint: "")
        case (.overflow, _, _)?:
            return nil
        case nil:
            hit = GraphDropHit(target: .commit(sha: sha), hint: "")
        }
        guard DropActionResolver.accepts(payload.item, on: hit.target, context: context) else {
            // Say why when there is a reason (busy, operation in progress, another worktree); otherwise stay quiet.
            let actions = DropActionResolver.actions(for: payload.item, on: hit.target, context: context, facts: .unknown)
            guard let note = actions.first(where: { $0.kind == .note }) else { return nil }
            hit.hint = note.title
            hit.accepted = false
            return hit
        }
        if hit.target != currentTarget || payload.item != currentItem {
            currentTarget = hit.target
            currentItem = payload.item
            loadFacts(for: payload.item, on: hit.target, actions: actions)
        }
        hit.hint = hint(for: payload.item, on: hit.target)
        return hit
    }

    /// Shows the drop menu at `point` (table coordinates). Waits for the ancestry facts first: they decide the default.
    func perform(payload: GraphDragPayload, target: GraphDropTarget, at point: CGPoint,
                 actions: CommitGraphTableActions) {
        guard let context else { return }
        let task = factTasks[target]
        Task { @MainActor [weak self] in
            let known: GraphDropFacts
            if let cached = self?.facts[target] { known = cached }
            else if let task { known = await task.value }
            else { known = await actions.dropFacts(payload.item, target) }
            guard let self, let table = self.table else { return }
            let list = DropActionResolver.actions(for: payload.item, on: target, context: context, facts: known)
            guard !list.isEmpty else { return }
            self.showMenu(list, at: point, in: table, actions: actions)
        }
    }

    // MARK: Hint and facts

    private func hint(for item: GraphDragItem, on target: GraphDropTarget) -> String {
        guard let context else { return "" }
        guard let known = facts[target] else { return target.label }
        let list = DropActionResolver.actions(for: item, on: target, context: context, facts: known)
        return (list.first { $0.isEnabled } ?? list.first)?.title ?? ""
    }

    private func loadFacts(for item: GraphDragItem, on target: GraphDropTarget, actions: CommitGraphTableActions) {
        guard facts[target] == nil, factTasks[target] == nil else { return }
        let task = Task { @MainActor in await actions.dropFacts(item, target) }
        factTasks[target] = task
        Task { @MainActor [weak self] in
            let value = await task.value
            guard let self, !task.isCancelled else { return }
            self.facts[target] = value
            if self.currentTarget == target, self.currentItem == item {
                self.table?.setDropHint(self.hint(for: item, on: target))
            }
        }
    }

    // MARK: Menu

    private func showMenu(_ list: [GraphDropAction], at point: CGPoint, in table: GraphTableView,
                          actions: CommitGraphTableActions) {
        menuActions.removeAll()
        let menu = NSMenu()
        menu.autoenablesItems = false
        var defaultItem: NSMenuItem?
        for (index, action) in list.enumerated() {
            if action.kind == .note, index > 0 { menu.addItem(.separator()) }
            let item = NSMenuItem(title: action.title, action: #selector(MenuTarget.run(_:)), keyEquivalent: "")
            item.target = menuTarget
            item.tag = index + 1
            item.isEnabled = action.isEnabled
            item.image = NSImage(systemSymbolName: Self.symbol(for: action.kind), accessibilityDescription: nil)
            if action.isEnabled {
                menuActions[item.tag] = { actions.onDropAction(action) }
                if defaultItem == nil { defaultItem = item }
            }
            menu.addItem(item)
        }
        // The default action sits under the pointer, as in a pop-up button.
        menu.popUp(positioning: defaultItem, at: point, in: table)
    }

    fileprivate func runMenuAction(tag: Int) {
        let action = menuActions[tag]
        menuActions.removeAll()
        action?()
    }

    private static func symbol(for kind: GraphDropAction.Kind) -> String {
        switch kind {
        case .merge: "arrow.triangle.merge"
        case .fastForwardCurrent, .fastForwardBranch: "forward"
        case .rebase: "arrow.up.arrow.down"
        case .moveBranch: "arrow.right.to.line"
        case .resetCurrent: "arrow.counterclockwise"
        case .cherryPick: "arrow.right.doc.on.clipboard"
        case .revert: "arrow.uturn.backward"
        case .push: "arrow.up"
        case .compare: "rectangle.split.2x1"
        case .note: "info.circle"
        }
    }

    private final class MenuTarget: NSObject {
        weak var owner: GraphDragController?
        init(owner: GraphDragController) { self.owner = owner }
        @MainActor @objc func run(_ sender: NSMenuItem) { owner?.runMenuAction(tag: sender.tag) }
    }
}

// MARK: - Drag image

enum GraphDragImage {
    /// A badge-like pill: branch icon and name, or short SHA and subject.
    static func make(for item: GraphDragItem) -> NSImage {
        let symbol: String
        var text: String
        switch item {
        case .branch(let name, _): symbol = "arrow.triangle.branch"; text = name
        case .remoteBranch(let name, _): symbol = "cloud"; text = name
        case .tag(let name, _): symbol = "tag"; text = name
        case .commit(let sha, let subject):
            symbol = "smallcircle.filled.circle"
            text = "\(sha.prefix(7))  \(subject)"
        }
        let font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.labelColor]
        let maxText: CGFloat = 260
        var textSize = (text as NSString).size(withAttributes: attrs)
        if textSize.width > maxText {
            while text.count > 4 && (text + "…" as NSString).size(withAttributes: attrs).width > maxText { text.removeLast() }
            text += "…"
            textSize = (text as NSString).size(withAttributes: attrs)
        }
        let icon = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [.controlAccentColor])))
        let iconW = icon?.size.width ?? 0
        let height: CGFloat = 24
        let size = NSSize(width: ceil(10 + iconW + 6 + textSize.width + 12), height: height)
        return NSImage(size: size, flipped: false) { rect in
            let pill = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: height / 2, yRadius: height / 2)
            NSColor.windowBackgroundColor.withAlphaComponent(0.95).setFill()
            pill.fill()
            NSColor.controlAccentColor.withAlphaComponent(0.8).setStroke()
            pill.lineWidth = 1
            pill.stroke()
            icon?.draw(in: NSRect(x: 10, y: (height - (icon?.size.height ?? 0)) / 2,
                                  width: iconW, height: icon?.size.height ?? 0))
            (text as NSString).draw(at: NSPoint(x: 10 + iconW + 6, y: (height - textSize.height) / 2), withAttributes: attrs)
            return true
        }
    }
}

// MARK: - Drop highlight

/// Drawn over one row while a drag is over it: an accent outline around the badge or row, and the default action.
final class GraphDropHighlightView: NSView {
    var highlightMinX: CGFloat?
    var highlightMaxX: CGFloat?
    var hint = "" { didSet { if hint != oldValue { needsDisplay = true } } }
    var accepted = true { didSet { if accepted != oldValue { needsDisplay = true } } }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { false }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private static let hintFont = NSFont.systemFont(ofSize: 11, weight: .semibold)

    override func draw(_ dirtyRect: NSRect) {
        let outline: NSRect
        if let minX = highlightMinX, let maxX = highlightMaxX {
            outline = NSRect(x: minX - 2, y: 3, width: maxX - minX + 4, height: bounds.height - 6)
        } else {
            outline = bounds.insetBy(dx: 4, dy: 1)
        }
        let path = NSBezierPath(roundedRect: outline, xRadius: Radius.chip, yRadius: Radius.chip)
        let tint = accepted ? NSColor.controlAccentColor : NSColor.secondaryLabelColor
        tint.withAlphaComponent(accepted ? 0.14 : 0.06).setFill()
        path.fill()
        tint.setStroke()
        path.lineWidth = accepted ? 1.5 : 1
        if !accepted { path.setLineDash([3, 3], count: 2, phase: 0) }
        path.stroke()

        guard !hint.isEmpty else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: Self.hintFont, .foregroundColor: NSColor.white]
        let size = (hint as NSString).size(withAttributes: attrs)
        let pillW = ceil(size.width) + 16, pillH = min(bounds.height - 4, 18)
        // After the badge when there is room, else at the row's trailing edge.
        var x = (highlightMaxX ?? bounds.maxX - pillW - 12) + 8
        if x + pillW > bounds.maxX - 8 { x = max(8, bounds.maxX - pillW - 8) }
        let pill = NSRect(x: x, y: (bounds.height - pillH) / 2, width: pillW, height: pillH)
        let pillPath = NSBezierPath(roundedRect: pill, xRadius: pillH / 2, yRadius: pillH / 2)
        tint.setFill()
        pillPath.fill()
        (hint as NSString).draw(at: NSPoint(x: pill.minX + 8, y: pill.minY + (pillH - size.height) / 2), withAttributes: attrs)
    }
}
