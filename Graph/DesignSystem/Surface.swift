import SwiftUI

// Liquid Glass helpers. On macOS 26 these use the native glass APIs; on 14–15 they fall back to materials.

extension View {
    /// Glass background in a shape (rounded rect by default).
    @ViewBuilder
    func glassCard(cornerRadius: CGFloat = Radius.panel, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            let glass: Glass = tint.map { Glass.regular.tint($0.opacity(0.35)) } ?? .regular
            self.glassEffect(interactive ? glass.interactive() : glass, in: .rect(cornerRadius: cornerRadius))
        } else {
            self.background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(Palette.glassRim))
                .shadow(color: .black.opacity(0.12), radius: 12, y: 4)
        }
    }

    /// Capsule glass, for pills/toasts/status chips.
    @ViewBuilder
    func glassCapsule(tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            let glass: Glass = tint.map { Glass.regular.tint($0.opacity(0.35)) } ?? .regular
            self.glassEffect(interactive ? glass.interactive() : glass, in: .capsule)
        } else {
            self.background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Palette.glassRim))
        }
    }

    /// Rounded-square glass behind a row's icon button. Unlike `glassCard`, the fallback casts no shadow,
    /// which would smudge at this size.
    @ViewBuilder
    func glassSquare(cornerRadius: CGFloat = Radius.control) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular.interactive(), in: .rect(cornerRadius: cornerRadius))
        } else {
            self.background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(Palette.glassRim))
        }
    }

    /// Capsule glass button style on macOS 26, capsule bordered elsewhere.
    /// Prominent buttons use `GlassProminentButtonStyle` so their label stays white.
    @ViewBuilder
    func glassButtonStyle(prominent: Bool = false) -> some View {
        if #available(macOS 26.0, *) {
            Group {
                if prominent { self.buttonStyle(GlassProminentButtonStyle()) } else { self.buttonStyle(.glass) }
            }
            .buttonBorderShape(.capsule)
        } else {
            Group {
                if prominent { self.buttonStyle(.borderedProminent) } else { self.buttonStyle(.bordered) }
            }
            .buttonBorderShape(.capsule)
        }
    }

    /// Tab capsule: glass on the view itself (so its content stays above the glass) when `isActive`, and an
    /// identity glass otherwise, so activating a tab changes no view identity and the glass morphs between tabs.
    @ViewBuilder
    func tabGlass<ID: Hashable & Sendable>(isActive: Bool, id: ID, in namespace: Namespace.ID) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(isActive ? Glass.regular.interactive() : Glass.identity, in: .capsule)
                .glassEffectID(id, in: namespace)
        } else if isActive {
            self.background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Palette.glassRim))
        } else {
            self
        }
    }

    /// Applies `.glassEffectID(_:in:)` on macOS 26+ and no-ops on earlier macOS versions.
    @ViewBuilder
    func glassEffectIDIfAvailable<ID: Hashable & Sendable>(_ id: ID, in namespace: Namespace.ID) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffectID(id, in: namespace)
        } else {
            self
        }
    }

    /// Stretches a pop-up or segmented picker across the space offered, as text fields do.
    @ViewBuilder
    func fillsWidth() -> some View {
        if #available(macOS 26.0, *) {
            self.buttonSizing(.flexible).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            self.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// Shows a pointing-hand cursor on hover when `enabled` is true.
    @ViewBuilder
    func pointingHandCursor(_ enabled: Bool = true) -> some View {
        if #available(macOS 15.0, *) {
            self.pointerStyle(enabled ? .link : .default)
        } else {
            self.modifier(NSCursorHoverModifier(cursor: .pointingHand, enabled: enabled))
        }
    }

    /// Shows a horizontal column-resize cursor on hover when `enabled` is true.
    @ViewBuilder
    func columnResizeCursor(_ enabled: Bool = true) -> some View {
        if #available(macOS 15.0, *) {
            self.pointerStyle(enabled ? .columnResize : .default)
        } else {
            self.modifier(NSCursorHoverModifier(cursor: .resizeLeftRight, enabled: enabled))
        }
    }

    /// Shows an open-hand (or closed-hand while `active`) cursor on hover when `enabled` is true.
    @ViewBuilder
    func grabCursor(enabled: Bool = true, active: Bool = false) -> some View {
        if #available(macOS 15.0, *) {
            self.pointerStyle(enabled ? (active ? .grabActive : .grabIdle) : .default)
        } else {
            self.modifier(NSCursorHoverModifier(cursor: active ? .closedHand : .openHand, enabled: enabled))
        }
    }
}

private struct NSCursorHoverModifier: ViewModifier {
    let cursor: NSCursor
    let enabled: Bool
    @State private var hovering = false
    @State private var pushedCursor: NSCursor?

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                hovering = inside
                syncCursor()
            }
            .onChange(of: enabled) { _, _ in
                syncCursor()
            }
            .onChange(of: cursor) { _, _ in
                syncCursor()
            }
            .onDisappear {
                if pushedCursor != nil {
                    NSCursor.pop()
                    pushedCursor = nil
                }
            }
    }

    private func syncCursor() {
        let wanted: NSCursor? = (enabled && hovering) ? cursor : nil
        guard wanted !== pushedCursor else { return }
        if pushedCursor != nil {
            NSCursor.pop()
            pushedCursor = nil
        }
        if let wanted {
            wanted.push()
            pushedCursor = wanted
        }
    }
}

/// Groups glass shapes so they blend/morph together on macOS 26.
/// `.glassProminent` with a white label. On macOS 26 the system style draws its
/// label in a vibrant light cyan over the accent fill, and a `foregroundStyle`
/// set on the button never reaches it: only one set on the label itself does.
/// This wraps the system style and pins the label, keeping its metrics, glass
/// and role intact.
@available(macOS 26.0, *)
struct GlassProminentButtonStyle: PrimitiveButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) {
            configuration.label.foregroundStyle(.white.opacity(isEnabled ? 1 : 0.45))
        }
        .buttonStyle(.glassProminent)
    }
}

struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 8
    @ViewBuilder var content: Content

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// Capsule glass label for `Menu` controls.
/// Pair with `.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)` on `Menu`
/// so AppKit's pull-down bezel doesn't override Liquid Glass.
struct GlassMenuLabel<Content: View>: View {
    var showIndicator: Bool = true
    var horizontalPadding: CGFloat = Spacing.l
    @ViewBuilder var content: () -> Content
    @Environment(\.controlSize) private var controlSize

    private var indicatorSpacing: CGFloat {
        switch controlSize {
        case .mini, .small: Spacing.xs
        default: Spacing.s
        }
    }

    private var verticalPadding: CGFloat {
        switch controlSize {
        case .mini, .small: Spacing.xxs
        default: Spacing.xs
        }
    }

    private var minHeight: CGFloat {
        switch controlSize {
        case .mini: 16
        case .small: 20
        case .large, .extraLarge: 28
        default: 24
        }
    }

    var body: some View {
        HStack(spacing: indicatorSpacing) {
            content()
            if showIndicator {
                Image(systemName: "chevron.down")
                    .appFont(.nano, .semibold)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
        .frame(minHeight: minHeight)
        .glassCapsule(interactive: true)
        .contentShape(Capsule())
    }
}

/// Keep the leading content mounted when the inspector closes. Only persist
/// completed resizes, so dragging shut preserves the previous open width.
struct FixedTrailingSplit<Leading: View, Trailing: View>: View {
    let width: (min: CGFloat, ideal: CGFloat, max: CGFloat)
    let isPresented: Bool
    @AppStorage private var stored: Double
    @State private var translation: CGFloat = 0
    private let onClose: (() -> Void)?
    private let leading: Leading
    private let trailing: Trailing

    init(width: (min: CGFloat, ideal: CGFloat, max: CGFloat), storageKey: String,
         isPresented: Bool = true, onClose: (() -> Void)? = nil,
         @ViewBuilder leading: () -> Leading, @ViewBuilder trailing: () -> Trailing) {
        self.width = width
        self.isPresented = isPresented
        self.onClose = onClose
        _stored = AppStorage(wrappedValue: Double(width.ideal), storageKey)
        self.leading = leading()
        self.trailing = trailing()
    }

    private func resizedWidth(_ translation: CGFloat) -> CGFloat {
        let saved = stored > 0 ? CGFloat(stored) : width.ideal
        let proposed = min(width.max, max(width.min, saved)) - translation
        // Snap shut past the midpoint so the pointer needn't leave a full-screen window.
        if onClose != nil && proposed < width.min / 2 { return 0 }
        return min(width.max, max(width.min, proposed))
    }

    var body: some View {
        HStack(spacing: 0) {
            leading
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            if isPresented {
                handle.zIndex(1)
                trailing
                    .frame(width: resizedWidth(translation))
                    .frame(maxHeight: .infinity)
                    .clipped()
            }
        }
        .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
    }

    private var handle: some View {
        InspectorDivider { delta in
            translation = delta
        } ended: { delta in
            translation = 0
            let next = resizedWidth(delta)
            if next == 0 {
                onClose?()
            } else {
                stored = Double(next)
            }
        }
        .frame(width: 9)
        .padding(.horizontal, -4)
        .frame(maxHeight: .infinity)
    }
}

/// A one-point rule with a wider hit target above the adjacent AppKit tables.
struct InspectorDivider: NSViewRepresentable {
    var axis: Axis = .horizontal
    let changed: (CGFloat) -> Void
    let ended: (CGFloat) -> Void

    func makeNSView(context: Context) -> Handle { Handle() }

    func updateNSView(_ view: Handle, context: Context) {
        view.actions = self
    }

    final class Handle: NSView {
        var actions: InspectorDivider?
        private var start: CGFloat?

        override func draw(_ dirtyRect: NSRect) {
            NSColor.separatorColor.setFill()
            if actions?.axis == .vertical {
                NSRect(x: 0, y: bounds.midY - 0.5, width: bounds.width, height: 1).fill()
            } else {
                NSRect(x: bounds.midX - 0.5, y: 0, width: 1, height: bounds.height).fill()
            }
        }

        private func coordinate(_ event: NSEvent) -> CGFloat {
            actions?.axis == .vertical ? -event.locationInWindow.y : event.locationInWindow.x
        }

        override func resetCursorRects() {
            addCursorRect(bounds, cursor: actions?.axis == .vertical ? .resizeUpDown : .resizeLeftRight)
        }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) { start = coordinate(event) }

        override func mouseDragged(with event: NSEvent) {
            guard let start else { return }
            actions?.changed(coordinate(event) - start)
        }

        override func mouseUp(with event: NSEvent) {
            guard let start else { return }
            self.start = nil
            actions?.ended(coordinate(event) - start)
        }
    }
}
