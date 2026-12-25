import AppKit

/// Floating Spotlight-style panel for Quick Commit.
/// Uses `[.titled, .fullSizeContentView, .resizable, .nonactivatingPanel]` with transparent backing
/// and hidden standard window buttons so macOS's `NSThemeFrame` provides pixel-accurate native corner
/// masking, rounded shadow, and edge resizing while our unified Liquid Glass toolbar fills from y = 0.
final class QuickCommitPanel: NSPanel {
    var onEscape: (() -> Void)?

    init(contentRect: NSRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.titled, .fullSizeContentView, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        title = "Quick Commit"
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        titlebarSeparatorStyle = .none
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isFloatingPanel = true
        level = .floating
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        // `.canJoinAllSpaces` and `.moveToActiveSpace` are mutually exclusive on NSWindow.
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        minSize = NSSize(width: 720, height: 440)
        setFrameAutosaveName("GraphQuickCommitPanel")

        standardWindowButton(.closeButton)?.isHidden = true
        standardWindowButton(.miniaturizeButton)?.isHidden = true
        standardWindowButton(.zoomButton)?.isHidden = true
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }
}

/// Full-bleed Liquid Glass container hosting SwiftUI content inside `QuickCommitPanel`.
/// Keeps the effect view as a sibling behind the hosting view (matching `GlassBackgroundView`) so
/// offscreen captures and SwiftUI layouts remain crisp while refracting behind-window content.
/// Corner masking and outer shadow are handled natively by `NSThemeFrame`.
final class QuickCommitGlassContainer: NSView {
    private let effectView: NSView
    private let hostedView: NSView

    init(hostedView: NSView) {
        self.hostedView = hostedView

        if #available(macOS 26.0, *) {
            let glass = NSGlassEffectView()
            // Edge-to-edge: let NSThemeFrame clip all 4 corners to the exact native macOS window radius.
            glass.cornerRadius = 0
            effectView = glass
        } else {
            let material = NSVisualEffectView()
            material.material = .popover
            material.blendingMode = .behindWindow
            material.state = .active
            effectView = material
        }

        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor

        hostedView.wantsLayer = true
        hostedView.layer?.backgroundColor = NSColor.clear.cgColor

        addSubview(effectView)
        addSubview(hostedView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        effectView.frame = bounds
        hostedView.frame = bounds
    }
}
