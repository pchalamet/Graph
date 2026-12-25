import AppKit

// AppKit controls for recycled table rows (diff hunk actions, fold pills, the stage button on a file row).
//
// A SwiftUI hosting view inside scrolling content re-runs its view graph on every scroll frame, because its position
// in the window changed; with glass on it that alone took a whole 120 Hz frame. These are plain views and layers that
// the window server moves for free.

/// AppKit twin of `glassCapsule` / `glassSquare`: `NSGlassEffectView` on macOS 26, a material with a rim before.
final class GlassBackgroundView: NSView {
    /// `nil` makes a capsule (half the height).
    var cornerRadius: CGFloat? { didSet { needsLayout = true } }
    /// Put the controls here; it is flipped, fills the glass and sits above it. (Not the glass view's own
    /// `contentView`, which does not draw when the window is captured offscreen, as tests and snapshots do.)
    let contentView: NSView = FlippedView()
    private let effect: NSView

    init(cornerRadius: CGFloat? = nil) {
        self.cornerRadius = cornerRadius
        if #available(macOS 26.0, *) {
            effect = NSGlassEffectView()
        } else {
            let material = NSVisualEffectView()
            material.material = .popover
            material.blendingMode = .withinWindow
            material.state = .active
            material.wantsLayer = true
            material.layer?.masksToBounds = true
            material.layer?.borderWidth = 1
            effect = material
        }
        super.init(frame: .zero)
        addSubview(effect)
        addSubview(contentView)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        effect.frame = bounds
        contentView.frame = bounds
        let radius = min(cornerRadius ?? bounds.height / 2, bounds.height / 2)
        if #available(macOS 26.0, *), let glass = effect as? NSGlassEffectView {
            glass.cornerRadius = radius
        } else {
            effect.layer?.cornerRadius = radius
            effect.layer?.cornerCurve = .continuous
            updateFallbackBorderColor()
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        if #unavailable(macOS 26.0) {
            updateFallbackBorderColor()
        }
    }

    private func updateFallbackBorderColor() {
        var resolved: CGColor = Palette.glassRimNS.cgColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            resolved = Palette.glassRimNS.cgColor
        }
        effect.layer?.borderColor = resolved
    }
}

/// A borderless symbol-and-title button with a pointing-hand cursor and an optional hover colour.
final class RowControlButton: NSButton {
    var color: NSColor { didSet { updateColors() } }
    /// Colour while the pointer is over the button; `nil` keeps `color`.
    var hoverColor: NSColor? { didSet { updateColors() } }
    private let titleFont: NSFont
    private let text: String
    private var explicitAccessibilityLabel: String?
    private var hovering = false
    private var hoverArea: NSTrackingArea?

    init(title: String, symbol: String?, font: NSFont, symbolWeight: NSFont.Weight = .medium, color: NSColor) {
        self.titleFont = font
        self.text = title
        self.color = color
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
        if let symbol {
            image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: font.pointSize, weight: symbolWeight))
            imagePosition = title.isEmpty ? .imageOnly : .imageLeading
            imageHugsTitle = true
        }
        if title.isEmpty { self.title = "" }
        updateColors()
        sizeToFit()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func setAccessibilityLabel(_ accessibilityLabel: String?) {
        explicitAccessibilityLabel = accessibilityLabel
        super.setAccessibilityLabel(accessibilityLabel)
    }

    override func accessibilityLabel() -> String? {
        if let explicit = explicitAccessibilityLabel, !explicit.isEmpty {
            return explicit
        }
        if !text.isEmpty { return text }
        if let tip = toolTip, !tip.isEmpty {
            return tip
        }
        return super.accessibilityLabel()
    }

    /// Forgets the hover state, for a button that moved to another row under a still pointer.
    func resetHover() {
        guard hovering else { return }
        hovering = false
        updateColors()
    }

    private func updateColors() {
        let current = hovering ? (hoverColor ?? color) : color
        contentTintColor = current
        guard !text.isEmpty else { return }
        attributedTitle = NSAttributedString(string: text, attributes: [.font: titleFont, .foregroundColor: current])
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard hoverColor != nil else { return }
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        updateColors()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        updateColors()
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}
