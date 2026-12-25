import AppKit
import XCTest
@testable import Graph

@MainActor
final class AppearancePreferencesTests: XCTestCase {
    private var suiteName: String!
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        suiteName = "com.trongduong.graph.tests.appearance.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)!
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func testDefaultsMatchOriginalGraphMetrics() {
        let snap = AppearanceSettings.load(defaults)
        XCTAssertTrue(snap.isDefault)
        XCTAssertEqual(snap.uiScale, 1.0, accuracy: 0.0001)
        XCTAssertEqual(snap.uiScalePercent, 100)
        XCTAssertEqual(snap.codeFontFamily, "")
        XCTAssertEqual(snap.codeFontDisplayName, "SF Mono")
        XCTAssertEqual(snap.codeFontSize, 12.5, accuracy: 0.0001)
        XCTAssertEqual(snap.codeFontWeight, 400)
        XCTAssertEqual(snap.codeLineHeightPercent, 0)
        XCTAssertEqual(snap.codeTabWidth, 4)
        XCTAssertTrue(snap.codeLigatures)

        let lineMetrics = snap.codeLineMetrics()
        XCTAssertEqual(lineMetrics.wrapLineHeight, 15, accuracy: 0.5)
        XCTAssertEqual(lineMetrics.rowHeight, 18, accuracy: 0.5)
    }

    func testPersistenceRoundTrip() {
        var custom = AppearanceSnapshot()
        custom.uiScale = 1.15
        custom.codeFontFamily = "Menlo"
        custom.codeFontStyle = "Bold"
        custom.codeFontSize = 15.5
        custom.codeFontWeight = 700
        custom.codeLineHeightPercent = 20
        custom.codeLigatures = false
        custom.codeTabWidth = 2
        custom.codeLetterSpacing = 0.4
        custom.syncGutterFontSize = false

        AppearanceSettings.save(custom, defaults: defaults)
        let loaded = AppearanceSettings.load(defaults)
        XCTAssertEqual(loaded, custom)
        XCTAssertEqual(AppearanceSettings.tabWidth(defaults), 2)
    }

    func testSanitizeClampsOutOfRangeValues() {
        var snap = AppearanceSnapshot()
        snap.uiScale = 5.0
        snap.codeFontSize = 4.0
        snap.codeFontWeight = 50
        snap.codeLineHeightPercent = 200
        snap.codeTabWidth = 7
        snap.codeLetterSpacing = -5.0
        snap.codeFontStyle = "   "
        snap.sanitize()

        XCTAssertEqual(snap.uiScale, AppearanceSnapshot.uiScaleRange.upperBound, accuracy: 0.0001)
        XCTAssertEqual(snap.codeFontSize, AppearanceSnapshot.codeFontSizeRange.lowerBound, accuracy: 0.0001)
        XCTAssertEqual(snap.codeFontWeight, 100)
        XCTAssertEqual(snap.codeLineHeightPercent, AppearanceSnapshot.lineHeightPercentRange.upperBound)
        XCTAssertEqual(snap.codeTabWidth, AppearanceSnapshot.defaultTabWidth)
        XCTAssertEqual(snap.codeLetterSpacing, AppearanceSnapshot.letterSpacingRange.lowerBound, accuracy: 0.0001)
        XCTAssertEqual(snap.codeFontStyle, AppearanceSnapshot.defaultCodeFontStyle)
    }

    func testUnknownFontFamilyFallsBackSafelyToSystemMono() {
        var snap = AppearanceSnapshot()
        snap.codeFontFamily = "NonExistentMonoFont_XYZ_999"
        snap.codeFontSize = 14.0
        let font = snap.resolveNSCodeFont()
        XCTAssertEqual(font.pointSize, 14.0, accuracy: 0.01)
    }

    func testUIScaleScalesTokensAndDampsHeroGlyph() {
        var large = AppearanceSnapshot()
        large.uiScale = 1.30
        XCTAssertGreaterThan(large.scaledSize(for: .row), AppFont.row.size)
        XCTAssertEqual(large.scaledSize(for: .row), 16.5, accuracy: 0.01)

        // Hero scales with damping (less than full 1.3x).
        let heroFull = AppFont.hero.size * 1.30
        XCTAssertLessThan(large.scaledSize(for: .hero), heroFull)
        XCTAssertGreaterThan(large.scaledSize(for: .hero), AppFont.hero.size)

        // Minimum floor protects tiny tokens from collapsing below 8 pt.
        var small = AppearanceSnapshot()
        small.uiScale = 0.85
        XCTAssertGreaterThanOrEqual(small.scaledSize(for: .nano), 8.0)
    }

    func testDiffMetricsRespondToFontSizeAndLineHeight() {
        let doc = DiffDocument.build(
            old: ["let a = 1", "let b = 2"],
            new: ["let a = 1", "let b = 3"],
            ops: [.equal(0, 0), .delete(1), .insert(1)],
            wordDiff: true
        )

        let base = DiffMetrics(document: doc, appearance: .default)

        var bigger = AppearanceSnapshot()
        bigger.codeFontSize = 18.0
        bigger.codeLineHeightPercent = 25
        let scaled = DiffMetrics(document: doc, appearance: bigger)

        XCTAssertGreaterThan(scaled.rowHeight, base.rowHeight)
        XCTAssertGreaterThan(scaled.wrapLineHeight, base.wrapLineHeight)
        XCTAssertGreaterThan(scaled.charWidth, base.charWidth)
        XCTAssertGreaterThan(scaled.gutterWidth, base.gutterWidth)

        let baseStyle = DiffRowStyle(mode: .unified, wrap: true, metrics: base)
        let scaledStyle = DiffRowStyle(mode: .unified, wrap: true, metrics: scaled)
        XCTAssertLessThan(scaledStyle.wrapColumns(width: 800), baseStyle.wrapColumns(width: 800))
    }

    func testSplitLinesRespectsConfiguredTabWidth() {
        let sample = "\tlet x = 1\n\t\tlet y = 2\n"
        XCTAssertEqual(DiffDocument.splitLines(sample, tabWidth: 2), ["  let x = 1", "    let y = 2"])
        XCTAssertEqual(DiffDocument.splitLines(sample, tabWidth: 4), ["    let x = 1", "        let y = 2"])
        XCTAssertEqual(DiffDocument.splitLines(sample, tabWidth: 8), ["        let x = 1", "                let y = 2"])
    }

    func testStoreZoomActionsAndRestoreDefaults() {
        let store = AppearanceStore(defaults: defaults)
        XCTAssertEqual(store.snapshot.codeFontSize, 12.5, accuracy: 0.001)

        store.zoomCodeIn()
        XCTAssertEqual(store.snapshot.codeFontSize, 13.5, accuracy: 0.001)
        XCTAssertEqual(store.zoomHUDMessage, "Code Size · 13.5 pt")

        store.zoomCodeOut()
        XCTAssertEqual(store.snapshot.codeFontSize, 12.5, accuracy: 0.001)

        store.zoomInterfaceIn()
        XCTAssertEqual(store.snapshot.uiScalePercent, 105)
        XCTAssertEqual(store.zoomHUDMessage, "Interface Size · 105%")

        store.zoomInterfaceOut()
        XCTAssertEqual(store.snapshot.uiScalePercent, 100)

        store.zoomCodeIn()
        store.zoomInterfaceIn()
        store.restoreDefaults()
        XCTAssertTrue(store.snapshot.isDefault)
        XCTAssertEqual(AppearanceSettings.load(defaults), .default)
    }

    func testCachedDateFormatsAndCompactRelativeDates() {
        let ref = Date(timeIntervalSince1970: 1_758_639_300)
        XCTAssertFalse(ref.shortGraphDate.isEmpty)
        XCTAssertFalse(ref.graphDateTime.isEmpty)
        XCTAssertTrue(ref.longGraphDate.contains("at"))

        XCTAssertEqual(ref.compactRelativeDate(relativeTo: ref.addingTimeInterval(15)), "now")
        XCTAssertEqual(ref.compactRelativeDate(relativeTo: ref.addingTimeInterval(5 * 60)), "5m")
        XCTAssertEqual(ref.compactRelativeDate(relativeTo: ref.addingTimeInterval(3 * 3600)), "3h")
        XCTAssertEqual(ref.compactRelativeDate(relativeTo: ref.addingTimeInterval(4 * 86_400)), "4d")
        XCTAssertEqual(ref.compactRelativeDate(relativeTo: ref.addingTimeInterval(21 * 86_400)), "3w")
        XCTAssertEqual(ref.compactRelativeDate(relativeTo: ref.addingTimeInterval(95 * 86_400)), "3mo")
        XCTAssertEqual(ref.compactRelativeDate(relativeTo: ref.addingTimeInterval(400 * 86_400)), "1y")
    }
}
