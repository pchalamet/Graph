# Graph Design System

Graph is a dense, native Git client for macOS 14+ (Liquid Glass on macOS 26). The system is
modelled on LensForMac's: tokens in one folder, one entry point per kind of surface, a living
catalogue, and feature code that never names a raw size or colour.

It differs from Lens where the product differs. Lens is a calm 14 pt settings window on a black
plate. Graph is a developer tool: rows are 12.5 pt, metadata is 10.5–11.5 pt, code is monospaced,
and surfaces are transparent so the window's wallpaper-tinted background reads as one continuous
sheet. Every token value is one the app already used, so adopting the system changed almost no pixels. Two deliberate deviations: the `BASE` badge in the merge view went from 9.5 to 9 pt (`mini`), and the chip in the commit inspector from radius 7 to 6 (`chip`). They are too small to earn tokens of their own.

All tokens live in `Graph/DesignSystem/`. The live catalogue is the **Design System** window
(Debug builds only): Window › Design System (⌥⌘D), or launch with `GRAPH_OPEN_DESIGN_SYSTEM=1`.

## Principles

1. **One continuous sheet.** Content has no opaque plate. Panes, headers and the commit graph sit
   directly on the window background. Colour comes from meaning, not from surfaces.
2. **Glass is for things that float or act.** Toasts, inline cards, capsules and buttons use glass
   (`glassCard`, `glassCapsule`, `glassButtonStyle`). Lists and code never do.
3. **Colour means something in Git.** Lanes identify branches; green/red/blue/yellow mean
   added/deleted/modified/conflicted; system status hues say how something went. Nothing else
   is coloured.
4. **Hierarchy from weight and colour.** Text uses the system hierarchical styles
   (`.primary`, `.secondary`, `.tertiary`); size steps are few and fixed.
5. **Tokens, not literals.** Views call `.appFont(.row)`, `Radius.card`, `Palette.critical`. If a
   value is missing, add a token; don't inline a number.

## Typography: `AppFont`

Use `.appFont(_ style, _ weight, design:)` for views and `Font.app(...)` for values. Weight and
design are arguments, not extra styles.

| Style | pt | Use |
|-------|---:|-----|
| nano | 8 | glyphs inside chips |
| mini | 9 | check marks, conflict tags |
| micro | 10 | badge text, counters, remote chips |
| label | 10.5 | secondary metadata: paths, SHAs, change counts |
| caption | 11 | captions, section labels, toolbar counters |
| detail | 11.5 | inspector secondary lines, dates |
| control | 12 | controls and panel rows |
| row | 12.5 | primary row text: commits, files, diff code |
| body | 13 | body copy, headlines inside panels |
| subtitle | 14 | panel titles |
| heading | 15 | section icons, big counters |
| title | 17 | page-level headings |
| hero | 34 | welcome title (one per app) |
| glyph | 40 | large symbol on an empty state |

System text styles map onto it: `caption`/`caption2` → micro, `subheadline` → caption,
`callout` → control, `body` → body, `headline` → body bold, `title3` → heading, `title2` → title.

`CodeFont` is the monospaced tier: `line` (12.5, diff and merge code), `gutter` (11, line numbers),
`inline` (11.5, SHAs and paths in prose).

## Colour: `Palette`

| Group | Tokens |
|-------|--------|
| Lanes | `lanes`, `lane(i)` (wraps) |
| Change | `addition`, `deletion`, `modification`, `conflict`, `mergeOurs`, `mergeTheirs`, `rebaseFixup`, `accent` |
| Change tints | `additionBG`, `deletionBG`, `modificationBG`, `conflictBG`, `conflictBGStrong`, `mergeOursBG`, `mergeTheirsBG`, `mergeOursHeaderBG`, `mergeTheirsHeaderBG`, `resolvedBG`, `tagTint`, `tagBorder` (adaptive: restrained in dark) |
| Syntax | `syntaxNSColor(_ token:)` (shared adaptive roles for every language; variables, operators, punctuation and plain text use the system label colour) |
| Status | `info`, `positive`, `warning`, `critical` |
| Drawn cells | `additionNS`, `deletionNS`, `modificationNS`, `conflictNS`, `findMatchNS`, `findCurrentMatchNS`, `nsColor(for: FileStatusCode)`: the same colours for CoreGraphics code |
| Other | `onFill` (text on a solid fill), `surface` (clear), `glassRim` / `glassRimNS` (adaptive macOS 14–15 fallback border), `color(for: FileStatusCode)` |

`accent` is the system accent colour (`Color.accentColor`); the app's AccentColor asset is empty on purpose, so never hard-code a brand hue.

Text colour is never a token: use `.primary`, `.secondary`, `.tertiary`, `.quaternary`.

## Shape: `Radius`

Roughly concentric: **sheet 22** → **panel 14** → **card 12** → **row 10** → **control 8** →
**chip 6** → **badge 4**. `appIcon` (26) is the drawn app mark. Buttons, pills and toasts are capsules.

## Spacing and layout: `Spacing`, `Sizing`

Spacing is a 2 pt grid, because a dense tool needs 6 and 10: xxs 2 · xs 4 · s 6 · m 8 · l 10 ·
xl 12 · xxl 14 · huge 16. `Sizing` holds window minimums, sidebar and list column widths, tab strip
dimensions, the toast and badge maximums, and the Settings pane sizes (`settingsSize`, `licenseSheetSize`, `aboutIconSize`, `choiceTileHeight`).

Settings panes are grouped forms built with `Features/Settings/SettingsKit.swift`: `SettingLabel` (title plus one plain
sentence), `ChoiceTiles` (a choice made by picture), `RestoreDefaultsSection` and `.settingsPane()`.

Tab strip: `tabBarHeight` 44 holds a `tabHeight` 32 capsule (above the toolbar's 28 pt controls, because tabs are
primary navigation) in `.body` text. Tabs share the strip equally between `tabMinWidth` 128 and `tabMaxWidth` 220.
The leading glyph and the close button each keep a fixed `tabSlot` (16 pt) and only fade, so selecting, hovering or
a background refresh never changes a tab's size. Selection animates only the glass capsule (`.animation(value:)` on
the strip, never `withAnimation` around the state change); the repository content swaps in a single frame.
Dragging a tab lifts it (slight scale, material and shadow) and it follows the pointer within its pinned or unpinned
group while the tabs it passes slide aside; the order is committed on drop. Reduce Motion drops the scale and slides.
(`Layout` is taken by SwiftUI's protocol.)

Pinned tabs hide their close button and ignore ⌘W; File → Close Tab is disabled for the active pin.
Close Other Tabs and Close Tabs to the Right skip pins. The context menu offers Unpin and Close Tab for
explicit removal; reopening that tab restores it unpinned. Closing the window keeps pins in the saved session.
Tabs for removed worktrees or submodules are still cleaned up even when pinned.

Row actions: Changes rows reserve a leading `Sizing.rowButton` (24 pt) slot for a native staging
checkbox. Its checkmark reflects the Git index. Keep the checkbox accessible and the file name,
status badge, and counts aligned in both sections. The glass square remains available for icon
actions that use `glassSquare`.

## Surfaces: `Surface.swift`

| API | Use |
|-----|-----|
| `.glassCard(cornerRadius:tint:interactive:)` | inline cards, inspectors, composers; `tint` carries meaning (conflict) |
| `.glassCapsule(tint:interactive:)` | toasts, status chips |
| `.glassButtonStyle(prominent:)` | `.glass` / `.glassProminent` on macOS 26, bordered before; enforces `.buttonBorderShape(.capsule)` |
| `.fillsWidth()` | pop-up and segmented pickers in forms, so they line up with text fields |
| `.glassSquare(cornerRadius:)` | square icon buttons on list rows; no shadow in the fallback |
| `GlassMenuLabel` | capsule glass label for `Menu` controls (pair with `.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)`) |
| `GlassGroup` | wraps neighbouring glass so it blends on macOS 26 |

macOS 26 uses the native `glassEffect`; macOS 14–15 fall back to `.regularMaterial` with a rim and
shadow. Call these, never `.glassEffect` directly, so the look can change in one place.

## Sheets: `Features/Repository/SheetKit.swift`

Every form sheet is built from these, at `Sizing.sheetWidth`. Don't lay out a header, error line or footer by hand.

| API | Use |
|-----|-----|
| `SheetScaffold` | title (and monospaced subtitle), content, footer: accessory left, Cancel + prominent primary right |
| `SheetField(_:hint:)` | captioned control; `hint` says what it affects |
| `SheetFolderField`, `SheetPathPreview` | choosing a parent folder, showing the resulting path |
| `SheetNotice(kind:message:command:actions:)` | neutral glass card for errors, warnings and notes (status icon carries the hue), with the buttons that deal with them |
| `SheetProgress` | spinner or bar with a label |

Buttons in sheets, notices and toast cards are `glassButtonStyle` capsules, never link-styled text.

Two control sizes only: regular for form and footer controls, small for buttons inside a notice or a toast
card. Notices and toast cards share `Radius.card` and `Spacing.xl` padding. Fields, pickers and toggles stay
native; the sheet itself adds no background, so the system's glass shows through. Check real glass in the
catalogue: offscreen renders can't draw it.

## Shared components: `Components/`

`AvatarView` (author picture, falling back to initials coloured from the name), `FileStatusBadge` (M/A/D/R/U),
`SideMarker` (A/B diff sides), `CanvasText` (CoreText helpers for drawn table cells),
`GlassBackgroundView` and `RowControlButton` (AppKit glass and buttons for controls inside table rows, where
SwiftUI would re-render on every scroll frame). A view goes in `Components/` only when two or more features use
it; until then it stays private to its feature (`RefBadgeView`, `ToastView`).

## Adding a token

1. Add it to the right file in `DesignSystem/` with a doc comment saying what it is for.
2. Show it in `Features/DesignSystem/DesignSystemWindow.swift`.
3. Add it to the table above.
4. Use it. If you reach for a literal in feature code, stop and add the token instead.

Do not prefix names with "Graph". That word already means the commit graph.
