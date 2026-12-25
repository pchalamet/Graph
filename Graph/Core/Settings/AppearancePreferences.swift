import Foundation
import Observation

// MARK: - Font Style Descriptor

/// One selectable style/weight inside a font family (e.g. "Regular · 400", "Medium · 500").
struct FontStyleOption: Identifiable, Hashable, Sendable {
    let styleName: String
    let postScriptName: String?
    let cssWeight: Int
    let appKitWeight: Int

    var id: String { "\(styleName)-\(cssWeight)" }
}

// MARK: - Snapshot

/// Immutable value snapshot of Graph's visual & typography preferences.
/// Lives in `Core/` with zero UI imports; SwiftUI / AppKit / CoreText font resolution lives in `DesignSystem/Typography.swift`.
struct AppearanceSnapshot: Equatable, Hashable, Codable, Sendable {
    // Bounds & defaults
    static let uiScaleRange: ClosedRange<Double> = 0.85...1.35
    static let uiScaleStep: Double = 0.05
    static let defaultUIScale: Double = 1.0

    static let codeFontSizeRange: ClosedRange<Double> = 9.0...24.0
    static let codeFontSizeStep: Double = 0.5
    static let codeFontZoomStep: Double = 1.0
    static let defaultCodeFontSize: Double = 12.5

    static let defaultCodeFontFamily: String = ""
    static let defaultCodeFontStyle: String = "Regular"
    static let defaultCodeFontWeight: Int = 400

    static let lineHeightPercentRange: ClosedRange<Int> = -10...60
    static let lineHeightPercentStep: Int = 5
    static let defaultLineHeightPercent: Int = 0

    static let tabWidthOptions: [Int] = [2, 4, 8]
    static let defaultTabWidth: Int = 4

    static let letterSpacingRange: ClosedRange<Double> = -0.5...1.5
    static let letterSpacingStep: Double = 0.1
    static let defaultLetterSpacing: Double = 0.0

    static let defaultCodeLigatures: Bool = true
    static let defaultSyncGutterFontSize: Bool = true

    static let `default` = AppearanceSnapshot()

    /// Interface content scale multiplier (`0.85` to `1.35`, `1.0` = default).
    var uiScale: Double = defaultUIScale
    /// Monospace font family name for code/diffs; empty string means System Monospace (`SF Mono`).
    var codeFontFamily: String = defaultCodeFontFamily
    /// Selected style name within `codeFontFamily` (e.g. `"Regular"`, `"Medium"`).
    var codeFontStyle: String = defaultCodeFontStyle
    /// Code font size in points (`9.0` to `24.0`, default `12.5`).
    var codeFontSize: Double = defaultCodeFontSize
    /// Numeric CSS-style font weight (`100` to `900`, default `400`).
    var codeFontWeight: Int = defaultCodeFontWeight
    /// Line-height adjustment in percent relative to natural font height (`-10%` to `+60%`).
    var codeLineHeightPercent: Int = defaultLineHeightPercent
    /// Enables programming ligatures (`->`, `!=`, `===`) for fonts that support them.
    var codeLigatures: Bool = defaultCodeLigatures
    /// Number of spaces used to expand tab characters in diffs and merge views.
    var codeTabWidth: Int = defaultTabWidth
    /// Additional horizontal character tracking in points (`-0.5` to `1.5`).
    var codeLetterSpacing: Double = defaultLetterSpacing
    /// When true, line numbers in diff gutters scale with `codeFontSize`.
    var syncGutterFontSize: Bool = defaultSyncGutterFontSize

    var uiScalePercent: Int {
        Int((uiScale * 100).rounded())
    }

    var codeFontDisplayName: String {
        codeFontFamily.isEmpty ? "SF Mono" : codeFontFamily
    }

    var isDefault: Bool {
        self == .default
    }

    /// Clamps every numeric field into valid ranges and normalizes discrete choices.
    mutating func sanitize() {
        uiScale = Self.snap(uiScale, step: Self.uiScaleStep, range: Self.uiScaleRange)
        codeFontSize = Self.snap(codeFontSize, step: Self.codeFontSizeStep, range: Self.codeFontSizeRange)
        codeFontWeight = max(100, min(900, (codeFontWeight / 100) * 100))
        if codeFontWeight == 0 { codeFontWeight = Self.defaultCodeFontWeight }
        codeLineHeightPercent = max(Self.lineHeightPercentRange.lowerBound,
                                    min(Self.lineHeightPercentRange.upperBound, codeLineHeightPercent))
        if !Self.tabWidthOptions.contains(codeTabWidth) {
            codeTabWidth = Self.defaultTabWidth
        }
        codeLetterSpacing = Self.snap(codeLetterSpacing, step: Self.letterSpacingStep, range: Self.letterSpacingRange)
        if codeFontStyle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            codeFontStyle = Self.defaultCodeFontStyle
        }
    }

    static func snap(_ value: Double, step: Double, range: ClosedRange<Double>) -> Double {
        let clamped = min(range.upperBound, max(range.lowerBound, value))
        let snapped = (clamped / step).rounded() * step
        // Avoid floating-point artifacts like 1.1500000000000001
        return (snapped * 1000).rounded() / 1000
    }

    /// Pure numeric scale calculation for a base point size (`damped == true` for decorative hero/glyph sizes).
    func scaledPointSize(baseSize: Double, damped: Bool = false) -> Double {
        guard abs(uiScale - 1.0) > 0.001 else { return baseSize }
        let factor = damped ? (1.0 + (uiScale - 1.0) * 0.45) : uiScale
        let raw = baseSize * factor
        let snapped = (raw * 2.0).rounded() / 2.0
        return max(8.0, snapped)
    }

    /// Expands tab characters using the user's configured `codeTabWidth`.
    func expandTabs(_ text: String) -> String {
        guard text.contains("\t") else { return text }
        return text.replacingOccurrences(of: "\t", with: String(repeating: " ", count: codeTabWidth))
    }

    // MARK: - Numeric Weight Mapping

    static func cssWeight(forAppKitWeight w: Int) -> Int {
        switch w {
        case ..<2: 100
        case 2: 200
        case 3...4: 300
        case 5: 400
        case 6...7: 500
        case 8: 600
        case 9: 700
        case 10: 800
        default: 900
        }
    }

    static func appKitWeight(forCSSWeight css: Int) -> Int {
        switch css {
        case ..<150: 1
        case 150..<250: 2
        case 250..<350: 3
        case 350..<450: 5
        case 450..<550: 6
        case 550..<650: 8
        case 650..<750: 9
        case 750..<850: 10
        default: 11
        }
    }
}

// MARK: - Persistence Keys & Store

enum AppearanceSettings {
    static let uiScaleKey = "graph.appearance.uiScale"
    static let codeFontFamilyKey = "graph.appearance.codeFontFamily"
    static let codeFontStyleKey = "graph.appearance.codeFontStyle"
    static let codeFontSizeKey = "graph.appearance.codeFontSize"
    static let codeFontWeightKey = "graph.appearance.codeFontWeight"
    static let codeLineHeightPercentKey = "graph.appearance.codeLineHeightPercent"
    static let codeLigaturesKey = "graph.appearance.codeLigatures"
    static let codeTabWidthKey = "graph.appearance.codeTabWidth"
    static let codeLetterSpacingKey = "graph.appearance.codeLetterSpacing"
    static let syncGutterFontSizeKey = "graph.appearance.syncGutterFontSize"

    static func load(_ defaults: UserDefaults = .standard) -> AppearanceSnapshot {
        var s = AppearanceSnapshot()
        if let v = defaults.object(forKey: uiScaleKey) as? Double { s.uiScale = v }
        if let v = defaults.string(forKey: codeFontFamilyKey) { s.codeFontFamily = v }
        if let v = defaults.string(forKey: codeFontStyleKey) { s.codeFontStyle = v }
        if let v = defaults.object(forKey: codeFontSizeKey) as? Double { s.codeFontSize = v }
        if let v = defaults.object(forKey: codeFontWeightKey) as? Int { s.codeFontWeight = v }
        if let v = defaults.object(forKey: codeLineHeightPercentKey) as? Int { s.codeLineHeightPercent = v }
        if let v = defaults.object(forKey: codeLigaturesKey) as? Bool { s.codeLigatures = v }
        if let v = defaults.object(forKey: codeTabWidthKey) as? Int { s.codeTabWidth = v }
        if let v = defaults.object(forKey: codeLetterSpacingKey) as? Double { s.codeLetterSpacing = v }
        if let v = defaults.object(forKey: syncGutterFontSizeKey) as? Bool { s.syncGutterFontSize = v }
        s.sanitize()
        return s
    }

    static func save(_ snapshot: AppearanceSnapshot, defaults: UserDefaults = .standard) {
        defaults.set(snapshot.uiScale, forKey: uiScaleKey)
        defaults.set(snapshot.codeFontFamily, forKey: codeFontFamilyKey)
        defaults.set(snapshot.codeFontStyle, forKey: codeFontStyleKey)
        defaults.set(snapshot.codeFontSize, forKey: codeFontSizeKey)
        defaults.set(snapshot.codeFontWeight, forKey: codeFontWeightKey)
        defaults.set(snapshot.codeLineHeightPercent, forKey: codeLineHeightPercentKey)
        defaults.set(snapshot.codeLigatures, forKey: codeLigaturesKey)
        defaults.set(snapshot.codeTabWidth, forKey: codeTabWidthKey)
        defaults.set(snapshot.codeLetterSpacing, forKey: codeLetterSpacingKey)
        defaults.set(snapshot.syncGutterFontSize, forKey: syncGutterFontSizeKey)
    }

    static func tabWidth(_ defaults: UserDefaults = .standard) -> Int {
        guard let v = defaults.object(forKey: codeTabWidthKey) as? Int,
              AppearanceSnapshot.tabWidthOptions.contains(v) else {
            return AppearanceSnapshot.defaultTabWidth
        }
        return v
    }
}

/// Live observable store driving real-time appearance & typography updates across all windows.
@Observable @MainActor
final class AppearanceStore {
    static let shared = AppearanceStore()

    private let defaults: UserDefaults
    private var hudDismissTask: Task<Void, Never>?

    var snapshot: AppearanceSnapshot {
        didSet {
            var sanitized = snapshot
            sanitized.sanitize()
            if sanitized != snapshot {
                snapshot = sanitized
                return
            }
            guard sanitized != oldValue else { return }
            AppearanceSettings.save(sanitized, defaults: defaults)
        }
    }

    /// Brief floating HUD text shown when the user zooms via keyboard shortcuts (e.g. "Code Size · 14.0 pt").
    private(set) var zoomHUDMessage: String?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.snapshot = AppearanceSettings.load(defaults)
    }

    func selectCodeFontStyle(_ option: FontStyleOption) {
        var next = snapshot
        next.codeFontStyle = option.styleName
        next.codeFontWeight = option.cssWeight
        snapshot = next
    }

    // MARK: - Keyboard Zoom Shortcuts

    func zoomCodeIn() {
        var next = snapshot
        next.codeFontSize = AppearanceSnapshot.snap(
            next.codeFontSize + AppearanceSnapshot.codeFontZoomStep,
            step: AppearanceSnapshot.codeFontSizeStep,
            range: AppearanceSnapshot.codeFontSizeRange
        )
        snapshot = next
        showHUD("Code Size · \(Self.formatPoints(snapshot.codeFontSize)) pt")
    }

    func zoomCodeOut() {
        var next = snapshot
        next.codeFontSize = AppearanceSnapshot.snap(
            next.codeFontSize - AppearanceSnapshot.codeFontZoomStep,
            step: AppearanceSnapshot.codeFontSizeStep,
            range: AppearanceSnapshot.codeFontSizeRange
        )
        snapshot = next
        showHUD("Code Size · \(Self.formatPoints(snapshot.codeFontSize)) pt")
    }

    func resetCodeSize() {
        var next = snapshot
        next.codeFontSize = AppearanceSnapshot.defaultCodeFontSize
        snapshot = next
        showHUD("Code Size · \(Self.formatPoints(snapshot.codeFontSize)) pt")
    }

    func zoomInterfaceIn() {
        var next = snapshot
        next.uiScale = AppearanceSnapshot.snap(
            next.uiScale + AppearanceSnapshot.uiScaleStep,
            step: AppearanceSnapshot.uiScaleStep,
            range: AppearanceSnapshot.uiScaleRange
        )
        snapshot = next
        showHUD("Interface Size · \(snapshot.uiScalePercent)%")
    }

    func zoomInterfaceOut() {
        var next = snapshot
        next.uiScale = AppearanceSnapshot.snap(
            next.uiScale - AppearanceSnapshot.uiScaleStep,
            step: AppearanceSnapshot.uiScaleStep,
            range: AppearanceSnapshot.uiScaleRange
        )
        snapshot = next
        showHUD("Interface Size · \(snapshot.uiScalePercent)%")
    }

    func resetInterfaceScale() {
        var next = snapshot
        next.uiScale = AppearanceSnapshot.defaultUIScale
        snapshot = next
        showHUD("Interface Size · \(snapshot.uiScalePercent)%")
    }

    func restoreDefaults() {
        snapshot = .default
    }

    private func showHUD(_ message: String) {
        zoomHUDMessage = message
        hudDismissTask?.cancel()
        hudDismissTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(1100))
            guard !Task.isCancelled else { return }
            self?.zoomHUDMessage = nil
        }
    }

    static func formatPoints(_ value: Double) -> String {
        value.truncatingRemainder(dividingBy: 1) == 0
            ? String(format: "%.0f", value)
            : String(format: "%.1f", value)
    }
}
