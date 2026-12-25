import AppKit
import CoreText
import SwiftUI

struct AppearanceSettingsView: View {
    @AppStorage(AppTheme.storageKey) private var theme = AppTheme.system
    @State private var store = AppearanceStore.shared
    @State private var showFontPicker = false
    @State private var showAdvancedFont = false
    @State private var installedFonts: [String] = CodeFontCatalog.cachedInstalledMonospaceFamilies() ?? []
    @State private var fontPanelController = FontPanelController()

    private var snap: AppearanceSnapshot { store.snapshot }

    var body: some View {
        Form {
            Section("Theme") {
                ChoiceTiles(
                    title: "Theme",
                    choices: AppTheme.allCases.map { Choice(value: $0, title: $0.title, symbol: $0.symbol) },
                    selection: $theme
                )
            }

            interfaceSizeSection

            codeTypographySection

            RestoreDefaultsSection(isDefault: isDefault) {
                theme = .system
                store.restoreDefaults()
            }
        }
        .settingsPane()
        .onChange(of: theme) { _, value in value.apply() }
        .task {
            guard installedFonts.isEmpty else { return }
            let fonts = await Task.detached(priority: .utility) {
                CodeFontCatalog.installedMonospaceFamilies()
            }.value
            installedFonts = fonts
        }
    }

    private var isDefault: Bool {
        theme == .system && snap.isDefault
    }

    // MARK: - Interface Size

    private var interfaceSizeSection: some View {
        Section {
            VStack(alignment: .leading, spacing: Spacing.l) {
                HStack(alignment: .firstTextBaseline) {
                    SettingLabel(
                        "Content size",
                        detail: "Scales text across sidebars, commit details, inspectors, and dialogs."
                    )
                    Spacer(minLength: Spacing.m)
                    Text("\(snap.uiScalePercent)%")
                        .appFont(.control, .semibold, design: .monospaced)
                        .monospacedDigit()
                        .foregroundStyle(snap.uiScale == AppearanceSnapshot.defaultUIScale ? Color.secondary : Palette.accent)
                        .frame(minWidth: 44, alignment: .trailing)
                }

                HStack(spacing: Spacing.m) {
                    Text("A")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    Slider(
                        value: Binding(
                            get: { snap.uiScale },
                            set: { store.snapshot.uiScale = $0 }
                        ),
                        in: AppearanceSnapshot.uiScaleRange,
                        step: AppearanceSnapshot.uiScaleStep
                    )
                    .accessibilityLabel("Content size")
                    Text("A")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }

                HStack(spacing: Spacing.s) {
                    ForEach(InterfaceScalePreset.allCases) { preset in
                        let selected = abs(snap.uiScale - preset.scale) < 0.005
                        Button {
                            store.snapshot.uiScale = preset.scale
                        } label: {
                            HStack(spacing: Spacing.xs) {
                                Text(preset.title)
                                Text("\(Int((preset.scale * 100).rounded()))%")
                                    .foregroundStyle(selected ? Palette.accent : .secondary)
                                    .monospacedDigit()
                            }
                            .appFont(.detail, selected ? .semibold : .regular)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(
                                selected ? Palette.accent.opacity(0.14) : Color.primary.opacity(0.04),
                                in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                                    .strokeBorder(selected ? Palette.accent.opacity(0.75) : Color.primary.opacity(0.08), lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                        .pointingHandCursor()
                    }
                }

                interfaceLivePreview
            }
        } header: {
            Text("Interface")
        } footer: {
            Text("Press ⌥⌘+ / ⌥⌘− to resize interface text, or ⌘+ / ⌘− to zoom diff and merge code.")
        }
    }

    private var interfaceLivePreview: some View {
        HStack(spacing: Spacing.m) {
            Circle()
                .fill(Palette.lane(0))
                .frame(width: 8, height: 8)
            Text("main")
                .appFont(.micro, .semibold)
                .padding(.horizontal, Spacing.s)
                .padding(.vertical, 2)
                .background(Palette.lane(0).opacity(0.16), in: Capsule())
                .foregroundStyle(Palette.lane(0))
            Text("feat: personalize typography and diff scale")
                .appFont(.row, .medium)
                .lineLimit(1)
            Spacer(minLength: Spacing.s)
            Text("2m ago")
                .appFont(.label)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.horizontal, Spacing.l)
        .padding(.vertical, Spacing.m)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    // MARK: - Code Typography (Reference Card)

    private var codeTypographySection: some View {
        Section("Typography") {
            VStack(alignment: .leading, spacing: Spacing.l) {
                // Header: Code font + active family name + Choose…
                HStack(spacing: Spacing.m) {
                    Text("Code font")
                        .appFont(.body, .medium)
                    Spacer(minLength: Spacing.m)
                    Text(snap.codeFontDisplayName)
                        .font(snap.swiftUICodeFont(size: 13))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    Button("Choose…") {
                        if installedFonts.isEmpty {
                            installedFonts = CodeFontCatalog.installedMonospaceFamilies()
                        }
                        showFontPicker = true
                    }
                    .glassButtonStyle()
                    .controlSize(.small)
                    .pointingHandCursor()
                    .popover(isPresented: $showFontPicker, arrowEdge: .bottom) {
                        CodeFontPickerPopover(
                            selectedFamily: snap.codeFontFamily,
                            installedFamilies: installedFonts,
                            onSelectFamily: { family in
                                store.selectCodeFontFamily(family)
                                showFontPicker = false
                            },
                            onOpenSystemFontPanel: {
                                showFontPicker = false
                                fontPanelController.open(currentFont: snap.resolveNSCodeFont()) { picked in
                                    store.applyNSFont(picked)
                                }
                            }
                        )
                    }
                    .dismissesOnEscape($showFontPicker)
                }

                Divider()

                // 4-column inline control grid: Font style | Font size | Weight | Line height
                HStack(alignment: .bottom, spacing: 0) {
                    fontStyleColumn
                        .frame(maxWidth: .infinity, alignment: .leading)

                    columnDivider

                    fontSizeColumn
                        .frame(maxWidth: .infinity, alignment: .leading)

                    columnDivider

                    fontWeightColumn
                        .frame(width: 96, alignment: .leading)

                    columnDivider

                    lineHeightColumn
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                // Live diff preview rendered with CoreText
                LiveCodePreviewCanvas(snapshot: snap)
                    .frame(height: previewHeight)
                    .background(
                        Color.primary.opacity(0.035),
                        in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.10), lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            }
            .padding(.vertical, Spacing.xs)

            // Expandable "Advanced font settings >" row
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showAdvancedFont.toggle()
                    }
                } label: {
                    HStack {
                        Text("Advanced font settings")
                            .appFont(.body)
                        Spacer()
                        Image(systemName: "chevron.right")
                            .appFont(.caption, .semibold)
                            .foregroundStyle(.secondary)
                            .rotationEffect(.degrees(showAdvancedFont ? 90 : 0))
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointingHandCursor()

                if showAdvancedFont {
                    VStack(alignment: .leading, spacing: Spacing.l) {
                        Divider()
                            .padding(.top, Spacing.m)

                        Toggle(isOn: Binding(
                            get: { snap.codeLigatures },
                            set: { store.snapshot.codeLigatures = $0 }
                        )) {
                            SettingLabel(
                                "Programming ligatures",
                                detail: "Combines multi-character operators such as ->, !=, and === when supported by the font."
                            )
                        }

                        HStack {
                            SettingLabel(
                                "Tab width",
                                detail: "Number of spaces used to display tab indentation in diffs and conflict resolution."
                            )
                            Spacer(minLength: Spacing.m)
                            Picker("Tab width", selection: Binding(
                                get: { snap.codeTabWidth },
                                set: { store.snapshot.codeTabWidth = $0 }
                            )) {
                                ForEach(AppearanceSnapshot.tabWidthOptions, id: \.self) { width in
                                    Text("\(width) spaces").tag(width)
                                }
                            }
                            .labelsHidden()
                            .pickerStyle(.segmented)
                            .fixedSize()
                        }

                        HStack {
                            SettingLabel(
                                "Letter spacing",
                                detail: "Adjusts horizontal tracking between code characters."
                            )
                            Spacer(minLength: Spacing.m)
                            HStack(spacing: Spacing.s) {
                                Text(formattedLetterSpacing(snap.codeLetterSpacing))
                                    .appFont(.control, design: .monospaced)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(minWidth: 50, alignment: .trailing)
                                Stepper(
                                    "",
                                    value: Binding(
                                        get: { snap.codeLetterSpacing },
                                        set: { store.snapshot.codeLetterSpacing = $0 }
                                    ),
                                    in: AppearanceSnapshot.letterSpacingRange,
                                    step: AppearanceSnapshot.letterSpacingStep
                                )
                                .labelsHidden()
                                .controlSize(.small)
                            }
                        }

                        Toggle(isOn: Binding(
                            get: { snap.syncGutterFontSize },
                            set: { store.snapshot.syncGutterFontSize = $0 }
                        )) {
                            SettingLabel(
                                "Scale line numbers with code",
                                detail: "Keeps diff gutter numbers proportional when changing code font size."
                            )
                        }
                    }
                    .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
    }

    private var previewHeight: CGFloat {
        let rowHeight = snap.codeLineMetrics().rowHeight
        return max(88, rowHeight * 4 + 16)
    }

    private var columnDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.10))
            .frame(width: 1, height: 42)
            .padding(.horizontal, Spacing.m)
    }

    private var fontStyleColumn: some View {
        let styles = CodeFontCatalog.availableStyles(forFamily: snap.codeFontFamily)
        return VStack(alignment: .leading, spacing: Spacing.s) {
            Text("Font style")
                .appFont(.detail)
                .foregroundStyle(.secondary)
            Menu {
                ForEach(styles) { option in
                    Button {
                        store.selectCodeFontStyle(option)
                    } label: {
                        HStack {
                            Text(option.styleName)
                            if option.styleName.caseInsensitiveCompare(snap.codeFontStyle) == .orderedSame {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                HStack(spacing: Spacing.xs) {
                    Text(snap.codeFontStyle)
                        .appFont(.control)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .appFont(.micro, .semibold)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, Spacing.m)
                .frame(minHeight: 26)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .pointingHandCursor()
        }
    }

    private var fontSizeColumn: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text("Font size")
                .appFont(.detail)
                .foregroundStyle(.secondary)
            HStack(spacing: Spacing.xs) {
                HStack(spacing: 4) {
                    Text("AA")
                        .appFont(.micro, .medium)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    Text(AppearanceStore.formatPoints(snap.codeFontSize))
                        .appFont(.control, .medium)
                        .monospacedDigit()
                        .frame(minWidth: 28, alignment: .trailing)
                    Stepper(
                        "",
                        value: Binding(
                            get: { snap.codeFontSize },
                            set: { store.snapshot.codeFontSize = $0 }
                        ),
                        in: AppearanceSnapshot.codeFontSizeRange,
                        step: AppearanceSnapshot.codeFontSizeStep
                    )
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityLabel("Code font size")
                }
                .padding(.leading, Spacing.s)
                .padding(.trailing, 3)
                .frame(minHeight: 26)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                )
                Text("pt")
                    .appFont(.detail)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var fontWeightColumn: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text("Weight")
                .appFont(.detail)
                .foregroundStyle(.secondary)
            HStack(spacing: Spacing.s) {
                Image(systemName: "text.alignleft")
                    .appFont(.label)
                    .foregroundStyle(.tertiary)
                Text("\(snap.codeFontWeight)")
                    .appFont(.control)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Spacing.m)
            .frame(minHeight: 26)
            .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
            )
        }
    }

    private var lineHeightColumn: some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text("Line height")
                .appFont(.detail)
                .foregroundStyle(.secondary)
            HStack(spacing: Spacing.xs) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.up.and.down.text.horizontal")
                        .appFont(.micro)
                        .foregroundStyle(.tertiary)
                    Text(snap.codeLineHeightPercent > 0 ? "+\(snap.codeLineHeightPercent)" : "\(snap.codeLineHeightPercent)")
                        .appFont(.control, .medium)
                        .monospacedDigit()
                        .frame(minWidth: 26, alignment: .trailing)
                    Stepper(
                        "",
                        value: Binding(
                            get: { snap.codeLineHeightPercent },
                            set: { store.snapshot.codeLineHeightPercent = $0 }
                        ),
                        in: AppearanceSnapshot.lineHeightPercentRange,
                        step: AppearanceSnapshot.lineHeightPercentStep
                    )
                    .labelsHidden()
                    .controlSize(.small)
                    .accessibilityLabel("Code line height")
                }
                .padding(.leading, Spacing.s)
                .padding(.trailing, 3)
                .frame(minHeight: 26)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
                )
                Text("%")
                    .appFont(.detail)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func formattedLetterSpacing(_ value: Double) -> String {
        if abs(value) < 0.001 { return "0.0 pt" }
        return String(format: "%+.1f pt", value)
    }
}

// MARK: - Interface Scale Presets

private enum InterfaceScalePreset: String, CaseIterable, Identifiable {
    case compact, standard, large, extraLarge

    var id: String { rawValue }

    var title: String {
        switch self {
        case .compact: "Compact"
        case .standard: "Default"
        case .large: "Large"
        case .extraLarge: "XL"
        }
    }

    var scale: Double {
        switch self {
        case .compact: 0.90
        case .standard: 1.00
        case .large: 1.15
        case .extraLarge: 1.30
        }
    }
}

// MARK: - Monospace Font Picker Popover

private struct CodeFontPickerPopover: View {
    let selectedFamily: String
    let installedFamilies: [String]
    let onSelectFamily: (String) -> Void
    let onOpenSystemFontPanel: () -> Void

    @State private var query = ""

    private var recommendedInstalled: [String] {
        let installedSet = Set(installedFamilies)
        return CodeFontCatalog.preferredFamilies.filter { installedSet.contains($0) && matches($0) }
    }

    private var otherInstalled: [String] {
        let preferred = Set(CodeFontCatalog.preferredFamilies)
        return installedFamilies.filter { !preferred.contains($0) && matches($0) }
    }

    private func matches(_ family: String) -> Bool {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return q.isEmpty || family.localizedCaseInsensitiveContains(q)
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Spacing.s) {
                Image(systemName: "magnifyingglass")
                    .appFont(.detail)
                    .foregroundStyle(.secondary)
                TextField("Filter monospace fonts…", text: $query)
                    .textFieldStyle(.plain)
                    .appFont(.row)
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .appFont(.detail)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear font filter")
                }
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)

            Divider()

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if matches("SF Mono") || matches("System") {
                        fontRow(title: "SF Mono (System)", family: "")
                    }

                    if !recommendedInstalled.isEmpty {
                        sectionHeader("Recommended")
                        ForEach(recommendedInstalled, id: \.self) { family in
                            fontRow(title: family, family: family)
                        }
                    }

                    if !otherInstalled.isEmpty {
                        sectionHeader("All Monospace Fonts")
                        ForEach(otherInstalled, id: \.self) { family in
                            fontRow(title: family, family: family)
                        }
                    }

                    if !matches("SF Mono") && recommendedInstalled.isEmpty && otherInstalled.isEmpty {
                        Text("No matching monospace fonts installed.")
                            .appFont(.control)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, Spacing.huge)
                    }
                }
                .padding(Spacing.s)
            }
            .frame(height: 250)

            Divider()

            HStack {
                Button("System Font Panel…") {
                    onOpenSystemFontPanel()
                }
                .glassButtonStyle()
                .controlSize(.small)
                .pointingHandCursor()
                Spacer()
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, Spacing.m)
        }
        .frame(width: 280)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .appFont(.label, .semibold)
            .foregroundStyle(.secondary)
            .padding(.horizontal, Spacing.m)
            .padding(.top, Spacing.m)
            .padding(.bottom, 2)
    }

    private func fontRow(title: String, family: String) -> some View {
        let isSelected = selectedFamily == family
        let previewFont: Font = family.isEmpty
            ? .system(size: 12.5, design: .monospaced)
            : Font((CodeFontCatalog.resolveFont(family: family, styleName: "Regular", cssWeight: 400, size: 12.5)
                    ?? NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)) as CTFont)

        return Button {
            onSelectFamily(family)
        } label: {
            HStack(spacing: Spacing.m) {
                Text(title)
                    .font(previewFont)
                    .lineLimit(1)
                Spacer(minLength: Spacing.s)
                if isSelected {
                    Image(systemName: "checkmark")
                        .appFont(.caption, .semibold)
                        .foregroundStyle(Palette.accent)
                }
            }
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, 5)
            .background(
                isSelected ? Palette.accent.opacity(0.14) : Color.clear,
                in: RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
    }
}

// MARK: - Native NSFontPanel Bridge

@MainActor
private final class FontPanelController: NSObject, NSFontChanging {
    private var onChange: ((NSFont) -> Void)?
    private var selectedFont: NSFont = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)

    func open(currentFont: NSFont, onChange: @escaping (NSFont) -> Void) {
        self.selectedFont = currentFont
        self.onChange = onChange
        let manager = NSFontManager.shared
        manager.target = self
        manager.action = #selector(changeFont(_:))
        manager.setSelectedFont(currentFont, isMultiple: false)
        let panel = NSFontPanel.shared
        panel.orderFront(nil)
    }

    @objc func changeFont(_ sender: NSFontManager?) {
        guard let sender else { return }
        let updated = sender.convert(selectedFont)
        selectedFont = updated
        onChange?(updated)
    }
}

// MARK: - CoreText Live Code & Diff Preview

/// Renders a real multi-line Swift diff sample with CoreText so font family, weight, size,
/// line height, ligatures, tab width, letter spacing, and gutter scaling preview 1:1 with DiffTableView.
private struct LiveCodePreviewCanvas: NSViewRepresentable {
    let snapshot: AppearanceSnapshot

    func makeNSView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.snapshot = snapshot
        return view
    }

    func updateNSView(_ nsView: PreviewView, context: Context) {
        if nsView.snapshot != snapshot {
            nsView.snapshot = snapshot
            nsView.needsDisplay = true
        }
    }

    final class PreviewView: NSView {
        var snapshot: AppearanceSnapshot = .default

        override var isFlipped: Bool { true }
        override var isOpaque: Bool { false }

        private struct SampleLine {
            enum Kind { case unchanged, deleted, added }
            let number: Int
            let kind: Kind
            let segments: [(String, SyntaxToken?)]
        }

        private static let samples: [SampleLine] = [
            SampleLine(number: 14, kind: .unchanged, segments: [
                ("func", .keyword), (" ", nil), ("apply", .function), ("(", nil),
                ("scale", .property), (": ", nil), ("Double", .type), (") -> ", nil),
                ("CGFloat", .type), (" {", nil),
            ]),
            SampleLine(number: 15, kind: .deleted, segments: [
                ("\t", nil), ("let", .keyword), (" size = base ", nil), ("!= ", nil),
                ("0", .number), (" ? base : ", nil), ("12.5", .number),
            ]),
            SampleLine(number: 16, kind: .added, segments: [
                ("\t", nil), ("let", .keyword), (" size = (base * scale).rounded() ", nil),
                ("// -> != ===", .comment),
            ]),
            SampleLine(number: 17, kind: .unchanged, segments: [
                ("\t", nil), ("return", .keyword), (" max(", nil), ("8.0", .number),
                (", size)", nil),
            ]),
        ]

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            needsDisplay = true
        }

        override func draw(_ dirtyRect: NSRect) {
            guard let ctx = NSGraphicsContext.current?.cgContext else { return }
            let codeFont = snapshot.resolveNSCodeFont()
            let gutterFont = snapshot.resolveNSGutterFont()
            let (_, rowHeight) = snapshot.codeLineMetrics(for: codeFont)
            let ligatureValue = snapshot.codeLigatures ? 1 : 0
            let kernValue = CGFloat(snapshot.codeLetterSpacing)
            let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua

            let digitWidth = ("8" as NSString).size(withAttributes: [.font: gutterFont]).width
            let gutterTrailing: CGFloat = 10 + digitWidth * 2.4
            let markerX = gutterTrailing + 4
            let markerWidth: CGFloat = max(14, ceil(gutterFont.pointSize * 1.25))
            let codeX = markerX + markerWidth + 2
            let topInset: CGFloat = 8

            for (index, line) in Self.samples.enumerated() {
                let y = topInset + CGFloat(index) * rowHeight
                let rowRect = CGRect(x: 0, y: y, width: bounds.width, height: rowHeight)

                switch line.kind {
                case .added:
                    ctx.setFillColor(Palette.additionNS.withAlphaComponent(isDark ? 0.16 : 0.14).cgColor)
                    ctx.fill(rowRect)
                case .deleted:
                    ctx.setFillColor(Palette.deletionNS.withAlphaComponent(isDark ? 0.16 : 0.14).cgColor)
                    ctx.fill(rowRect)
                case .unchanged:
                    break
                }

                // Gutter line number
                let numColor: NSColor = switch line.kind {
                case .added: Palette.additionNS
                case .deleted: Palette.deletionNS
                case .unchanged: .tertiaryLabelColor
                }
                let numLine = CanvasText.line(String(line.number), font: gutterFont, color: numColor)
                CanvasText.draw(
                    numLine,
                    x: gutterTrailing - CanvasText.width(numLine),
                    baseline: CanvasText.baseline(gutterFont, top: y, height: rowHeight),
                    in: ctx
                )

                // +/- marker
                let markerText: String = switch line.kind {
                case .added: "+"
                case .deleted: "−"
                case .unchanged: ""
                }
                if !markerText.isEmpty {
                    let markerFont = NSFont.monospacedSystemFont(ofSize: gutterFont.pointSize, weight: .bold)
                    let mLine = CanvasText.line(markerText, font: markerFont, color: numColor)
                    CanvasText.draw(
                        mLine,
                        x: markerX + (markerWidth - CanvasText.width(mLine)) / 2,
                        baseline: CanvasText.baseline(markerFont, top: y, height: rowHeight),
                        in: ctx
                    )
                }

                // Syntax-highlighted code line with ligatures, tracking, and tab width
                let attributed = NSMutableAttributedString()
                for (raw, token) in line.segments {
                    let text = snapshot.expandTabs(raw)
                    let color = token.flatMap { Palette.syntaxNSColor($0) } ?? NSColor.labelColor
                    var attrs: [NSAttributedString.Key: Any] = [
                        .font: codeFont,
                        .foregroundColor: color,
                        .ligature: ligatureValue,
                    ]
                    if abs(kernValue) > 0.001 {
                        attrs[.kern] = kernValue
                    }
                    attributed.append(NSAttributedString(string: text, attributes: attrs))
                }
                let ctLine = CTLineCreateWithAttributedString(attributed)
                CanvasText.draw(
                    ctLine,
                    x: codeX,
                    baseline: CanvasText.baseline(codeFont, top: y, height: rowHeight),
                    in: ctx
                )
            }
        }
    }
}
