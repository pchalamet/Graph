//
//  Metrics.swift
//  Graph
//
//  Spacing, radius and layout tokens. Spacing steps are the paddings the app
//  already used (a 2 pt grid, since a dense tool needs 6 and 10); radii are
//  chosen so nested shapes stay roughly concentric:
//  window → sheet 22 → panel 14 → card 12 → row 10 → control 8 → chip 6 → badge 4.
//

import SwiftUI

enum Spacing {
    static let xxs: CGFloat = 2
    static let xs: CGFloat = 4
    static let s: CGFloat = 6
    static let m: CGFloat = 8
    static let l: CGFloat = 10
    static let xl: CGFloat = 12
    static let xxl: CGFloat = 14
    static let huge: CGFloat = 16
}

enum Radius {
    /// Status letters, side markers, tiny swatches.
    static let badge: CGFloat = 4
    /// Chips, SHA pills, small inline backgrounds.
    static let chip: CGFloat = 6
    /// Buttons, fields, keycaps.
    static let control: CGFloat = 8
    /// List rows and hover washes.
    static let row: CGFloat = 10
    /// Cards and banners (`glassCard` default for inline cards).
    static let card: CGFloat = 12
    /// Inspector and popover panels.
    static let panel: CGFloat = 14
    /// Welcome window card.
    static let sheet: CGFloat = 22
    /// The drawn app mark.
    static let appIcon: CGFloat = 26
}

enum Sizing {
    // Windows
    /// Detail column minimum (the inspector lives inside it). Window minimum = sidebar + this.
    /// Below ~1000pt with the inspector open AppKit's split view leaves a dead strip beside the inspector, and
    /// forcing it narrower crashed intermittently (SIGSEGV in `_layoutSubtreeWithOldSize`), so do not lower it.
    static let repositoryMin = CGSize(width: 780, height: 480)
    static let repositoryLoading = CGSize(width: 600, height: 400)
    static let diffWindowMin = CGSize(width: 640, height: 420)
    static let inspectionSize = CGSize(width: 1180, height: 720)
    static let inspectionMin = CGSize(width: 820, height: 500)
    static let inspectionColumnMin: CGFloat = 160
    static let inspectionGutter: CGFloat = 46
    static let inspectionSidebar: CGFloat = 250
    static let inspectionFindWidth: CGFloat = 190
    static let inspectionFileRowHeight: CGFloat = 36
    static let inspectionHeaderHeight: CGFloat = 28
    static let mergeTopologySize = CGSize(width: 180, height: 52)

    // Sidebar
    static let sidebarWidth = (min: CGFloat(220), ideal: CGFloat(250), max: CGFloat(340))

    // Inspector
    /// Default width frames the trailing floating toolbar cleanly; `min`/`max` preserve user resizing.
    static let commitInspectorWidth = (min: CGFloat(270), ideal: CGFloat(380), max: CGFloat(520))

    // Changes and Stashes: file list | diff
    static let changesListWidth = (min: CGFloat(280), ideal: CGFloat(330), max: CGFloat(480))
    static let commitIdentityInlineWidth: CGFloat = 410
    static let stashListWidth = (min: CGFloat(240), ideal: CGFloat(300), max: CGFloat(440))
    static let fileDiffMinWidth: CGFloat = 300

    /// Width of a list row's control slot, including the staging checkbox.
    static let rowButton: CGFloat = 24

    // Responsive thresholds (window width)
    static let compactToolbarBelow: CGFloat = 1100

    // Floating
    static let refSearchSize = CGSize(width: 320, height: 300)
    static let toastMaxWidth: CGFloat = 520
    /// The determinate bar in a sheet footer.
    static let progressBarWidth: CGFloat = 110
    /// Every form sheet has the same width.
    static let sheetWidth: CGFloat = 460
    /// Settings window default size: wide enough for the fixed sidebar and grouped form cards.
    static let settingsSize = CGSize(width: 800, height: 620)
    /// Minimum Settings window size to prevent label truncation.
    static let settingsMinSize = CGSize(width: 700, height: 520)
    /// Fixed sidebar width in Settings (matches Snapzy / System Settings).
    static let settingsSidebarWidth: CGFloat = 220
    /// The reader for a full licence text; sized for 80-column text at the label size.
    static let licenseSheetSize = CGSize(width: 600, height: 500)
    /// The app icon where Graph introduces itself in Settings.
    static let aboutIconSize: CGFloat = 72
    /// Minimum height of a picture choice tile in Settings.
    static let choiceTileHeight: CGFloat = 72
    static let refBadgeMaxWidth: CGFloat = 170

    // Repository tabs
    /// Strip height; the tab capsule (`tabHeight`) sits centered with `Spacing.m` above and below.
    static let tabBarHeight: CGFloat = 44
    /// Above the toolbar's 28 pt controls, because tabs are primary navigation.
    static let tabHeight: CGFloat = 32
    /// Tabs share the strip equally between these bounds, so activating one never resizes it or its neighbours.
    static let tabMinWidth: CGFloat = 128
    static let tabMaxWidth: CGFloat = 220
    /// Fixed box for the leading glyph and the close button; both stay in layout so nothing shifts on hover.
    static let tabSlot: CGFloat = 16
}
