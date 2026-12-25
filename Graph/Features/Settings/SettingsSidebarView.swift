import AppKit
import SwiftUI

/// Settings sidebar styled after Snapzy / macOS System Settings:
/// search field, app profile header, and grouped dark-squircle icon rows.
struct SettingsSidebarView: View {
    let navigation: SettingsNavigationState

    @State private var query = ""
    @FocusState private var isSearchFocused: Bool

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isSearching: Bool { !trimmedQuery.isEmpty }

    private var filteredPanes: [SettingsPane] {
        SettingsPane.sidebarOrder.filter { $0.matches(trimmedQuery) }
    }

    var body: some View {
        VStack(spacing: 0) {
            searchField
                .padding(.horizontal, Spacing.xl)
                .padding(.top, Spacing.xs)
                .padding(.bottom, Spacing.l)

            ScrollView(.vertical, showsIndicators: false) {
                Group {
                    if isSearching {
                        searchResultList
                    } else {
                        browseContent
                    }
                }
                .padding(.horizontal, Spacing.xl)
                .padding(.bottom, Spacing.xl)
            }
            .focusable()
            .focusEffectDisabled()
            .onMoveCommand(perform: moveSelection)
        }
        .background {
            Button("") { isSearchFocused = true }
                .keyboardShortcut("f", modifiers: .command)
                .hidden()
        }
    }

    // MARK: - Search

    private var searchField: some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: "magnifyingglass")
                .appFont(.control, .medium)
                .foregroundStyle(.secondary)

            TextField("Search", text: $query)
                .textFieldStyle(.plain)
                .appFont(.body)
                .focused($isSearchFocused)
                .onSubmit {
                    if let first = filteredPanes.first {
                        navigation.select(first)
                    }
                }
                .onMoveCommand(perform: moveSelection)
                .onKeyPress(.escape) {
                    guard !query.isEmpty else { return .ignored }
                    query = ""
                    return .handled
                }

            if isSearching {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .appFont(.control)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, Spacing.l)
        .frame(minHeight: 30)
        .background(Capsule().fill(Color.primary.opacity(0.06)))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(isSearchFocused ? 0.12 : 0.04), lineWidth: 1))
    }

    @ViewBuilder
    private var searchResultList: some View {
        if filteredPanes.isEmpty {
            Text("No matching settings")
                .appFont(.control)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
                .padding(.top, 24)
        } else {
            VStack(spacing: Spacing.xxs) {
                ForEach(filteredPanes) { pane in
                    row(for: pane)
                }
            }
        }
    }

    // MARK: - Browse

    private var browseContent: some View {
        VStack(alignment: .leading, spacing: Spacing.xxl) {
            SettingsSidebarProfileHeader(navigation: navigation)

            ForEach(Array(SettingsPane.groups.enumerated()), id: \.offset) { _, group in
                VStack(spacing: Spacing.xxs) {
                    ForEach(group) { pane in
                        row(for: pane)
                    }
                }
            }
        }
    }

    private func row(for pane: SettingsPane) -> some View {
        SettingsSidebarRow(pane: pane, navigation: navigation)
    }

    // MARK: - Keyboard

    private func moveSelection(_ direction: MoveCommandDirection) {
        let step: Int
        switch direction {
        case .up: step = -1
        case .down: step = 1
        default: return
        }

        let order = isSearching ? filteredPanes : SettingsPane.sidebarOrder
        guard !order.isEmpty else { return }
        let current = order.firstIndex(of: navigation.selectedPane)
        let next = current.map { min(max($0 + step, 0), order.count - 1) } ?? (step > 0 ? 0 : order.count - 1)
        navigation.select(order[next])
    }
}

// MARK: - Profile Header

/// Top sidebar card matching Snapzy / System Settings: app icon, name, version and update channel.
/// Clicking opens About; right-clicking checks for updates or switches channel.
private struct SettingsSidebarProfileHeader: View {
    let navigation: SettingsNavigationState

    @AppStorage(UpdateChannel.storageKey) private var channel = UpdateChannel.stable
    @State private var isHovering = false

    private static let iconSize: CGFloat = 40
    private static let height: CGFloat = 52

    private var shortVersion: String {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        return "v\(version)"
    }

    var body: some View {
        let isSelected = navigation.selectedPane == .about
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
        Button {
            navigation.select(.about)
        } label: {
            HStack(spacing: Spacing.l) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: Self.iconSize, height: Self.iconSize)
                    .shadow(color: Color.black.opacity(0.15), radius: 3, y: 1)

                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: "Graph")
                        .appFont(.subtitle, .bold, design: .rounded)
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        Circle()
                            .fill(channel == .beta ? Palette.warning : Palette.positive)
                            .frame(width: 6, height: 6)

                        Text(verbatim: "\(shortVersion) · \(channel.title)")
                            .appFont(.detail)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, Spacing.s)
            .padding(.vertical, Spacing.xs)
            .frame(minHeight: Self.height)
            .background(shape.fill(Color.primary.opacity(isSelected ? 0.10 : (isHovering ? 0.05 : 0))))
            .overlay(
                shape
                    .strokeBorder(Color.primary, lineWidth: 0.5)
                    .opacity(isSelected ? 0.08 : 0)
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .onHover { isHovering = $0 }
        .help("About Graph")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .contextMenu {
            Button("Check for Updates…") {
                AppUpdater.shared.checkForUpdates()
            }
            .disabled(!AppUpdater.shared.canCheckForUpdates)

            Divider()

            ForEach(UpdateChannel.allCases) { item in
                Button {
                    channel = item
                } label: {
                    HStack {
                        Text(item.title)
                        if channel == item {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Sidebar Row

private struct SettingsSidebarRow: View {
    let pane: SettingsPane
    let navigation: SettingsNavigationState

    @State private var isHovering = false

    private static let height: CGFloat = 32

    var body: some View {
        let isSelected = navigation.selectedPane == pane
        let shape = RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
        Button {
            navigation.select(pane)
        } label: {
            HStack(spacing: 9) {
                SettingsSidebarIcon(pane: pane)
                    .equatable()
                // Keep both weights pre-resolved so toggling selection only changes opacity
                // and never invalidates Text/ScrollView layout across the sidebar.
                ZStack(alignment: .leading) {
                    Text(pane.title)
                        .appFont(.body)
                        .opacity(isSelected ? 0 : 1)
                        .accessibilityHidden(isSelected)
                    Text(pane.title)
                        .appFont(.body, .medium)
                        .opacity(isSelected ? 1 : 0)
                        .accessibilityHidden(!isSelected)
                }
                .foregroundStyle(.primary)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, Spacing.xxs)
            .frame(maxWidth: .infinity)
            .frame(minHeight: Self.height)
            .background(
                shape
                    .fill(Color.primary)
                    .opacity(isSelected ? 0.12 : (isHovering ? 0.045 : 0))
            )
            .overlay(
                shape
                    .strokeBorder(Color.primary, lineWidth: 0.5)
                    .opacity(isSelected ? 0.08 : 0)
            )
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .pointingHandCursor()
        .onHover { isHovering = $0 }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

// MARK: - Squircle Icon Tile

/// Pastel glyph tint on the near-black glossy settings tile, matching Snapzy's dark-icon sidebar family.
struct SettingsIconTint: Equatable {
    var hue: Double
    var saturation: Double = 0.6

    static let graphite = SettingsIconTint(hue: 225, saturation: 0.07)

    var gradient: LinearGradient {
        LinearGradient(
            colors: [
                Color(hue: wrapped(hue - 3), saturation: saturation * 0.55, brightness: 1),
                Color(hue: wrapped(hue + 3), saturation: saturation, brightness: 0.86),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private func wrapped(_ degrees: Double) -> Double {
        (degrees.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360) / 360
    }
}

private struct SettingsSidebarIcon: View, Equatable {
    let pane: SettingsPane
    var size: CGFloat = 22

    private static let tileFill = LinearGradient(
        colors: [Color(white: 0.18), Color(white: 0.05)],
        startPoint: .top,
        endPoint: .bottom
    )

    private static let tileBorder = LinearGradient(
        colors: [Color.white.opacity(0.24), Color.white.opacity(0.04)],
        startPoint: .top,
        endPoint: .bottom
    )

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Radius.chip, style: .continuous)
        Image(systemName: pane.symbol)
            .symbolRenderingMode(.monochrome)
            .font(.system(size: size * 0.52, weight: .semibold, design: .rounded))
            .foregroundStyle(pane.iconTint.gradient)
            .frame(width: size, height: size)
            .background {
                shape.fill(Self.tileFill)
            }
            .overlay {
                shape.strokeBorder(Self.tileBorder, lineWidth: 0.5)
            }
            .accessibilityHidden(true)
    }
}
