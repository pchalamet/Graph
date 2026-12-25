//
//  Typography.swift
//  Graph
//
//  One type scale, SF Pro throughout, SF Mono for code. Graph is a dense
//  developer tool, so the scale runs small: most rows are 12.5 pt, metadata
//  drops to 10.5–11.5 pt, and only empty states and the welcome title grow.
//
//  Use `.appFont(.row)` instead of `.font(.system(size:))` so the scale can be
//  tuned here in one place. Weight and design are arguments, not new styles:
//
//      Text(subject).appFont(.row, .medium)
//      Text(sha).appFont(.label, design: .monospaced)
//
//  macOS has no Dynamic Type, so the system text styles (`.caption`,
//  `.callout`, …) map onto this scale:
//      caption / caption2 → micro   subheadline → caption   callout → control
//      body → body                  headline → body, bold   title3 → heading
//

import AppKit
import CoreText
import SwiftUI

enum AppFont: CaseIterable {
    /// 8 — glyphs inside chips (A/B markers on tabs).
    case nano
    /// 9 — check marks and tags on conflict markers.
    case mini
    /// 10 — badge text, counters, remote chips, `FileStatusBadge`.
    case micro
    /// 10.5 — secondary metadata under a row: paths, SHAs, change counts.
    case label
    /// 11 — captions, section labels, toolbar counters.
    case caption
    /// 11.5 — secondary lines in inspectors, dates, commit-detail text.
    case detail
    /// 12 — controls and panel rows.
    case control
    /// 12.5 — primary row text: commit rows, changed files, diff code.
    case row
    /// 13 — body copy, headlines inside panels.
    case body
    /// 14 — panel titles (commit subject, conflict header).
    case subtitle
    /// 15 — section icons, big counters.
    case heading
    /// 17 — page-level headings.
    case title
    /// 34 — the welcome window title. One per app.
    case hero
    /// 40 — a large symbol on an empty state.
    case glyph

    var size: CGFloat {
        switch self {
        case .nano: 8
        case .mini: 9
        case .micro: 10
        case .label: 10.5
        case .caption: 11
        case .detail: 11.5
        case .control: 12
        case .row: 12.5
        case .body: 13
        case .subtitle: 14
        case .heading: 15
        case .title: 17
        case .hero: 34
        case .glyph: 40
        }
    }

    var name: String {
        switch self {
        case .nano: "Nano"
        case .mini: "Mini"
        case .micro: "Micro"
        case .label: "Label"
        case .caption: "Caption"
        case .detail: "Detail"
        case .control: "Control"
        case .row: "Row"
        case .body: "Body"
        case .subtitle: "Subtitle"
        case .heading: "Heading"
        case .title: "Title"
        case .hero: "Hero"
        case .glyph: "Glyph"
        }
    }

    func font(_ weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size, weight: weight, design: design)
    }
}

extension Font {
    /// A step of the scale as a `Font`, for call sites that need a value
    /// (`Text.font`, shared constants) rather than a modifier.
    static func app(_ style: AppFont, _ weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        style.font(weight, design: design)
    }

    /// For glyphs that scale with their container (avatar initials). Prefer
    /// a step of `AppFont` whenever the size is fixed.
    static func appScaled(_ size: CGFloat, _ weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: size, weight: weight, design: design)
    }
}

private struct ScaledAppFontModifier: ViewModifier {
    @Environment(\.appearance) private var appearance
    let style: AppFont
    let weight: Font.Weight
    let design: Font.Design

    func body(content: Content) -> some View {
        content.font(appearance.swiftUIFont(style, weight, design: design))
    }
}

private struct DynamicCodeFontModifier: ViewModifier {
    @Environment(\.appearance) private var appearance
    let isGutter: Bool

    func body(content: Content) -> some View {
        content.font(isGutter ? appearance.swiftUIGutterFont() : appearance.swiftUICodeFont())
    }
}

extension View {
    func appFont(_ style: AppFont, _ weight: Font.Weight = .regular, design: Font.Design = .default) -> some View {
        modifier(ScaledAppFontModifier(style: style, weight: weight, design: design))
    }

    /// Applies the user's configured monospace code font (family, size, weight).
    func codeFont() -> some View {
        modifier(DynamicCodeFontModifier(isGutter: false))
    }

    /// Applies the user's configured code gutter (line number) font.
    func codeGutterFont() -> some View {
        modifier(DynamicCodeFontModifier(isGutter: true))
    }
}

/// Fonts for source code and diffs: monospaced, one size per role so the
/// gutter and the code column stay in step.
enum CodeFont {
    static let size: CGFloat = AppFont.row.size
    static let line = Font.app(.row, design: .monospaced)
    static let gutter = Font.app(.caption, design: .monospaced)
    static let inline = Font.app(.detail, design: .monospaced)
}

// MARK: - AppearanceSnapshot UI & Font Bridging

extension AppearanceSnapshot {
    /// Scaled point size for an `AppFont` token.
    /// Large decorative tokens (`hero`, `glyph`) scale with damping so welcome/empty views remain balanced.
    func scaledSize(for style: AppFont) -> CGFloat {
        let damped = (style == .hero || style == .glyph)
        return CGFloat(scaledPointSize(baseSize: Double(style.size), damped: damped))
    }

    func swiftUIFont(_ style: AppFont, _ weight: Font.Weight = .regular, design: Font.Design = .default) -> Font {
        .system(size: scaledSize(for: style), weight: weight, design: design)
    }

    var nsCodeFontWeight: NSFont.Weight {
        Self.nsWeight(forCSSWeight: codeFontWeight)
    }

    var swiftUICodeFontWeight: Font.Weight {
        Self.swiftUIWeight(forCSSWeight: codeFontWeight)
    }

    var gutterFontSize: CGFloat {
        if syncGutterFontSize {
            let raw = max(9.0, codeFontSize - 1.5)
            return CGFloat((raw * 2.0).rounded() / 2.0)
        }
        return scaledSize(for: .caption)
    }

    /// Resolves the `NSFont` for source code in Diff / Merge views, falling back cleanly to SF Mono.
    func resolveNSCodeFont(size overrideSize: CGFloat? = nil) -> NSFont {
        let pt = overrideSize ?? CGFloat(codeFontSize)
        if codeFontFamily.isEmpty {
            return NSFont.monospacedSystemFont(ofSize: pt, weight: nsCodeFontWeight)
        }
        return CodeFontCatalog.resolveFont(
            family: codeFontFamily,
            styleName: codeFontStyle,
            cssWeight: codeFontWeight,
            size: pt
        ) ?? NSFont.monospacedSystemFont(ofSize: pt, weight: nsCodeFontWeight)
    }

    /// Resolves the gutter (line number) `NSFont` matching the selected code family.
    func resolveNSGutterFont() -> NSFont {
        let pt = gutterFontSize
        if codeFontFamily.isEmpty {
            return NSFont.monospacedSystemFont(ofSize: pt, weight: .regular)
        }
        return CodeFontCatalog.resolveFont(
            family: codeFontFamily,
            styleName: "Regular",
            cssWeight: 400,
            size: pt
        ) ?? NSFont.monospacedSystemFont(ofSize: pt, weight: .regular)
    }

    /// SwiftUI `Font` matching `resolveNSCodeFont` pixel-for-pixel via CoreText bridging.
    func swiftUICodeFont(size overrideSize: CGFloat? = nil) -> Font {
        Font(resolveNSCodeFont(size: overrideSize) as CTFont)
    }

    func swiftUIGutterFont() -> Font {
        Font(resolveNSGutterFont() as CTFont)
    }

    /// Computed line height (wrapped sub-line) and full single-line row height for code views.
    /// At defaults (`12.5 pt` SF Mono, `0%`), yields `wrapLineHeight = 15`, `rowHeight = 18`.
    func codeLineMetrics(for font: NSFont? = nil) -> (wrapLineHeight: CGFloat, rowHeight: CGFloat) {
        let f = font ?? resolveNSCodeFont()
        let natural = ceil(f.ascender - f.descender + f.leading)
        let baseWrap = max(natural, ceil(f.pointSize * 1.2))
        let baseRow = baseWrap + 3
        let extra = (baseWrap * CGFloat(codeLineHeightPercent) / 100.0).rounded()
        let minLine = ceil(f.pointSize * 1.05)
        let wrapHeight = max(minLine, baseWrap + extra)
        let rowHeight = max(wrapHeight + 2, baseRow + extra)
        return (wrapHeight, rowHeight)
    }

    static func nsWeight(forCSSWeight css: Int) -> NSFont.Weight {
        switch css {
        case ..<150: .ultraLight
        case 150..<250: .thin
        case 250..<350: .light
        case 350..<450: .regular
        case 450..<550: .medium
        case 550..<650: .semibold
        case 650..<750: .bold
        case 750..<850: .heavy
        default: .black
        }
    }

    static func swiftUIWeight(forCSSWeight css: Int) -> Font.Weight {
        switch css {
        case ..<150: .ultraLight
        case 150..<250: .thin
        case 250..<350: .light
        case 350..<450: .regular
        case 450..<550: .medium
        case 550..<650: .semibold
        case 650..<750: .bold
        case 750..<850: .heavy
        default: .black
        }
    }
}

// MARK: - Installed Monospace Font Discovery

enum CodeFontCatalog {
    /// Well-known developer monospace fonts highlighted first when installed.
    static let preferredFamilies: [String] = [
        "JetBrains Mono",
        "Geist Mono",
        "Berkeley Mono",
        "Fira Code",
        "Cascadia Code",
        "Hack",
        "IBM Plex Mono",
        "Iosevka",
        "Maple Mono",
        "MesloLGS NF",
        "Menlo",
        "Monaco",
        "Courier New",
    ]

    /// Standard weights available for macOS's built-in `SF Mono`.
    static let systemMonoStyles: [FontStyleOption] = [
        FontStyleOption(styleName: "Light", postScriptName: nil, cssWeight: 300, appKitWeight: 3),
        FontStyleOption(styleName: "Regular", postScriptName: nil, cssWeight: 400, appKitWeight: 5),
        FontStyleOption(styleName: "Medium", postScriptName: nil, cssWeight: 500, appKitWeight: 6),
        FontStyleOption(styleName: "Semibold", postScriptName: nil, cssWeight: 600, appKitWeight: 8),
        FontStyleOption(styleName: "Bold", postScriptName: nil, cssWeight: 700, appKitWeight: 9),
    ]

    private static let cacheLock = NSLock()
    private static var cachedMonospaceFamilies: [String]?
    private static var cachedStylesByFamily: [String: [FontStyleOption]] = [:]
    private static var cachedResolvedFonts: [ResolvedFontKey: NSFont] = [:]

    private struct ResolvedFontKey: Hashable {
        let family: String
        let styleName: String
        let cssWeight: Int
        let sizeTenths: Int
    }

    static func clearCache() {
        cacheLock.lock()
        cachedMonospaceFamilies = nil
        cachedStylesByFamily.removeAll()
        cachedResolvedFonts.removeAll()
        cacheLock.unlock()
    }

    static func installedMonospaceFamilies() -> [String] {
        cacheLock.lock()
        if let cached = cachedMonospaceFamilies {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let manager = NSFontManager.shared
        let allFamilies = manager.availableFontFamilies
        var families = Set<String>()

        for family in allFamilies {
            guard !family.hasPrefix(".") else { continue }
            guard let members = manager.availableMembers(ofFontFamily: family), !members.isEmpty else { continue }
            let isMono = members.contains { member in
                if let traitsRaw = member[3] as? UInt,
                   NSFontTraitMask(rawValue: traitsRaw).contains(.fixedPitchFontMask) {
                    return true
                }
                return false
            }
            if isMono {
                families.insert(family)
            }
        }

        let allFamilySet = Set(allFamilies)
        for preferred in preferredFamilies where !families.contains(preferred) && allFamilySet.contains(preferred) {
            if let members = manager.availableMembers(ofFontFamily: preferred),
               members.contains(where: { ($0[0] as? String).flatMap({ NSFont(name: $0, size: 12) })?.isFixedPitch == true }) {
                families.insert(preferred)
            }
        }

        let sorted = families.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
        cacheLock.lock()
        cachedMonospaceFamilies = sorted
        cacheLock.unlock()
        return sorted
    }

    static func cachedInstalledMonospaceFamilies() -> [String]? {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        return cachedMonospaceFamilies
    }

    static func availableStyles(forFamily family: String) -> [FontStyleOption] {
        guard !family.isEmpty else { return systemMonoStyles }
        cacheLock.lock()
        if let cached = cachedStylesByFamily[family] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        guard let members = NSFontManager.shared.availableMembers(ofFontFamily: family) else {
            return systemMonoStyles
        }

        var regularStyles: [FontStyleOption] = []
        var allStyles: [FontStyleOption] = []
        var seenNames = Set<String>()

        for member in members {
            guard let psName = member[0] as? String,
                  let styleName = member[1] as? String,
                  let weight = member[2] as? Int,
                  let traitsRaw = member[3] as? UInt else { continue }
            let traits = NSFontTraitMask(rawValue: traitsRaw)
            let option = FontStyleOption(
                styleName: styleName,
                postScriptName: psName,
                cssWeight: AppearanceSnapshot.cssWeight(forAppKitWeight: weight),
                appKitWeight: weight
            )
            allStyles.append(option)
            if !traits.contains(.italicFontMask), seenNames.insert(styleName).inserted {
                regularStyles.append(option)
            }
        }

        let result = regularStyles.isEmpty ? allStyles : regularStyles
        let sorted = result.sorted { lhs, rhs in
            if lhs.cssWeight != rhs.cssWeight { return lhs.cssWeight < rhs.cssWeight }
            return lhs.styleName.localizedCaseInsensitiveCompare(rhs.styleName) == .orderedAscending
        }
        let final = sorted.isEmpty ? systemMonoStyles : sorted
        cacheLock.lock()
        cachedStylesByFamily[family] = final
        cacheLock.unlock()
        return final
    }

    static func resolveFont(family: String, styleName: String, cssWeight: Int, size: CGFloat) -> NSFont? {
        let key = ResolvedFontKey(
            family: family,
            styleName: styleName.lowercased(),
            cssWeight: cssWeight,
            sizeTenths: Int((size * 10).rounded())
        )
        cacheLock.lock()
        if let cached = cachedResolvedFonts[key] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()

        let styles = availableStyles(forFamily: family)
        var resolved: NSFont?
        if let exact = styles.first(where: { $0.styleName.caseInsensitiveCompare(styleName) == .orderedSame }),
           let ps = exact.postScriptName,
           let font = NSFont(name: ps, size: size) {
            resolved = font
        } else if let closest = styles.min(by: { abs($0.cssWeight - cssWeight) < abs($1.cssWeight - cssWeight) }),
                  let ps = closest.postScriptName,
                  let font = NSFont(name: ps, size: size) {
            resolved = font
        } else {
            resolved = NSFontManager.shared.font(
                withFamily: family,
                traits: [],
                weight: AppearanceSnapshot.appKitWeight(forCSSWeight: cssWeight),
                size: size
            )
        }
        if let resolved {
            cacheLock.lock()
            cachedResolvedFonts[key] = resolved
            cacheLock.unlock()
        }
        return resolved
    }
}

extension AppearanceStore {
    func selectCodeFontFamily(_ family: String) {
        var next = snapshot
        next.codeFontFamily = family
        let styles = CodeFontCatalog.availableStyles(forFamily: family)
        if let matching = styles.first(where: { $0.styleName.caseInsensitiveCompare(next.codeFontStyle) == .orderedSame })
            ?? styles.first(where: { $0.cssWeight == 400 })
            ?? styles.first {
            next.codeFontStyle = matching.styleName
            next.codeFontWeight = matching.cssWeight
        }
        snapshot = next
    }

    func applyNSFont(_ font: NSFont) {
        let family = font.familyName ?? ""
        let pt = AppearanceSnapshot.snap(Double(font.pointSize),
                                         step: AppearanceSnapshot.codeFontSizeStep,
                                         range: AppearanceSnapshot.codeFontSizeRange)
        let manager = NSFontManager.shared
        let appKitWeight = manager.weight(of: font)
        let cssWeight = AppearanceSnapshot.cssWeight(forAppKitWeight: appKitWeight)

        var next = snapshot
        if family.hasPrefix(".") || family == "SF Mono" {
            next.codeFontFamily = ""
        } else {
            next.codeFontFamily = family
        }
        next.codeFontSize = pt
        let styles = CodeFontCatalog.availableStyles(forFamily: next.codeFontFamily)
        if let byPS = styles.first(where: { $0.postScriptName == font.fontName })
            ?? styles.min(by: { abs($0.cssWeight - cssWeight) < abs($1.cssWeight - cssWeight) }) {
            next.codeFontStyle = byPS.styleName
            next.codeFontWeight = byPS.cssWeight
        } else {
            next.codeFontStyle = AppearanceSnapshot.defaultCodeFontStyle
            next.codeFontWeight = cssWeight
        }
        snapshot = next
    }
}

// MARK: - SwiftUI Environment & Zoom HUD

private struct AppearanceSnapshotKey: EnvironmentKey {
    static let defaultValue = AppearanceSnapshot.default
}

extension EnvironmentValues {
    var appearance: AppearanceSnapshot {
        get { self[AppearanceSnapshotKey.self] }
        set { self[AppearanceSnapshotKey.self] = newValue }
    }
}

/// Floating pill displayed briefly at the bottom of a window when the user adjusts zoom via shortcuts.
struct ZoomHUDOverlay: View {
    let message: String?

    var body: some View {
        if let message {
            Label(message, systemImage: "textformat.size")
                .appFont(.control, .medium)
                .monospacedDigit()
                .padding(.horizontal, Spacing.xl)
                .padding(.vertical, Spacing.s)
                .glassCapsule()
                .padding(.bottom, Spacing.huge)
                .allowsHitTesting(false)
                .transition(.opacity.combined(with: .scale(scale: 0.94)))
        }
    }
}
