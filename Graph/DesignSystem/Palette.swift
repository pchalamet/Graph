//
//  Palette.swift
//  Graph
//
//  Colour tokens. Graph has no palette of greys of its own: surfaces are
//  transparent so the window's wallpaper-tinted background shows through as
//  one continuous sheet, and text uses the system's hierarchical styles
//  (`.primary`, `.secondary`, `.tertiary`), which already adapt to
//  appearance and vibrancy.
//
//  What Graph does own is meaning: the colour of a branch lane, of an added,
//  deleted, modified or conflicted line, and of a status. Those live here,
//  and views never name `.red` or `.green` directly.
//
//    lanes            one colour per commit-graph lane
//    change colours   addition / deletion / modification / conflict (+ tints)
//    status           info / positive / warning / critical
//    accent           the user's system accent colour (renames, active controls)
//

import SwiftUI

enum Palette {
    // MARK: Lanes

    /// Commit-graph lane colours; a lane index wraps around the list.
    private static let laneComponents: [(r: CGFloat, g: CGFloat, b: CGFloat)] = [
        (0.12, 0.53, 0.95),   // blue
        (0.20, 0.80, 0.30),   // green
        (0.96, 0.60, 0.10),   // orange
        (0.70, 0.25, 0.90),   // purple
        (0.95, 0.25, 0.55),   // pink
        (0.10, 0.75, 0.80),   // teal
        (0.95, 0.80, 0.15),   // yellow
        (0.90, 0.30, 0.25),   // red
    ]

    static let lanes: [Color] = laneComponents.map { Color(red: $0.r, green: $0.g, blue: $0.b) }

    static let laneNSColors: [NSColor] = laneComponents.map {
        NSColor(srgbRed: $0.r, green: $0.g, blue: $0.b, alpha: 1)
    }

    static func lane(_ i: Int) -> Color { lanes[((i % lanes.count) + lanes.count) % lanes.count] }
    static func laneNSColor(_ i: Int) -> NSColor { laneNSColors[((i % laneNSColors.count) + laneNSColors.count) % laneNSColors.count] }

    // MARK: Change colours

    /// The `NS` variants are for rows drawn with CoreGraphics (virtualized tables).
    static let additionNS = NSColor(srgbRed: 0.20, green: 0.70, blue: 0.35, alpha: 1)
    static let deletionNS = NSColor(srgbRed: 0.90, green: 0.30, blue: 0.30, alpha: 1)
    static let modificationNS = NSColor(srgbRed: 0.25, green: 0.50, blue: 0.95, alpha: 1)
    static let conflictNS = NSColor(srgbRed: 0.95, green: 0.75, blue: 0.15, alpha: 1)
    static let addition = Color(nsColor: additionNS)
    static let deletion = Color(nsColor: deletionNS)
    static let modification = Color(nsColor: modificationNS)
    static let conflict = Color(nsColor: conflictNS)
    /// Three-way merge sides: A (ours/current) is blue, B (theirs/incoming) is purple.
    static let mergeOurs = modification
    static let mergeTheirs = Color(red: 0.66, green: 0.34, blue: 0.94)
    /// Interactive rebase `fixup` action badge (distinct from `squash` addition green and `reword` modification blue).
    static let rebaseFixup = Color(red: 0.10, green: 0.72, blue: 0.76)
    /// The user's system accent colour (System Settings › Appearance): selection, active controls,
    /// the A/B markers. The asset catalog's AccentColor is intentionally empty so this follows the system.
    static let accent = Color.accentColor

    // MARK: Change tints

    /// Content surface: transparent, so panes, headers and the graph sit directly on the
    /// window's own (wallpaper-tinted on macOS 26) background: one continuous sheet,
    /// no separate opaque "editor" layer.
    static let surface = Color.clear

    /// A subtle contrast with the history table in either appearance.
    static let commitDetailBackground = NSColor(name: nil) { _ in
        let base = NSColor.textBackgroundColor
        return base.blended(withFraction: 0.035, of: .labelColor)?.withAlphaComponent(1) ?? base
    }

    // Tints are adaptive: stronger in light mode, restrained in dark mode so a warm
    // colour like yellow never turns into a muddy brown block over the dark window.
    static let additionBG = adaptive(addition, light: 0.16, dark: 0.13)
    static let deletionBG = adaptive(deletion, light: 0.14, dark: 0.12)
    static let modificationBG = adaptive(modification, light: 0.12, dark: 0.12)
    static let conflictBG = adaptive(conflict, light: 0.10, dark: 0.08)
    static let conflictBGStrong = adaptive(conflict, light: 0.38, dark: 0.22)
    static let mergeOursBG = adaptive(mergeOurs, light: 0.12, dark: 0.13)
    static let mergeTheirsBG = adaptive(mergeTheirs, light: 0.12, dark: 0.14)
    static let mergeOursHeaderBG = adaptive(mergeOurs, light: 0.22, dark: 0.24)
    static let mergeTheirsHeaderBG = adaptive(mergeTheirs, light: 0.22, dark: 0.24)
    static let resolvedBG = adaptive(addition, light: 0.14, dark: 0.12)
    /// Tag badge fill and rim tints (adaptive so warm gold never turns muddy on dark surfaces).
    static let tagTint = adaptive(conflict, light: 0.18, dark: 0.15)
    static let tagBorder = adaptive(conflict, light: 0.45, dark: 0.35)

    // MARK: Glass fallback & search highlights

    /// Adaptive 1 pt rim for macOS 14–15 material fallbacks: subtle dark rim in Light Mode, specular white rim in Dark Mode.
    static let glassRimNS = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return isDark ? NSColor.white.withAlphaComponent(0.12) : NSColor.black.withAlphaComponent(0.10)
    }
    static let glassRim = Color(nsColor: glassRimNS)

    /// In-diff find match highlights for CoreGraphics row rendering.
    static let findMatchNS = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return conflictNS.withAlphaComponent(isDark ? 0.30 : 0.36)
    }
    static let findCurrentMatchNS = NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return NSColor.systemOrange.withAlphaComponent(isDark ? 0.62 : 0.55)
    }

    // MARK: Status

    /// Neutral information (toasts, hints).
    static let info = Color.blue
    /// Something finished or succeeded (toasts, "copied" marks).
    static let positive = Color.green
    /// Needs a look but isn't an error (commit-subject length, editing state).
    static let warning = Color.orange
    /// Failure or destructive (errors, destructive buttons).
    static let critical = Color.red

    /// Foreground on a solid colour fill (badges, selected chips).
    static let onFill = Color.white

    // MARK: Helpers

    static func adaptive(_ color: Color, light: CGFloat, dark: CGFloat) -> Color {
        let base = NSColor(color)
        return Color(nsColor: NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return base.withAlphaComponent(isDark ? dark : light)
        })
    }

    static func color(for status: FileStatusCode) -> Color {
        switch status {
        case .added, .untracked: addition
        case .deleted: deletion
        case .unmerged: conflict
        case .renamed, .copied: accent
        default: modification
        }
    }

    static func nsColor(for status: FileStatusCode) -> NSColor {
        switch status {
        case .added, .untracked: additionNS
        case .deleted: deletionNS
        case .unmerged: conflictNS
        case .renamed, .copied: .controlAccentColor
        default: modificationNS
        }
    }
}
