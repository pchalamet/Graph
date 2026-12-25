import AppKit
import SwiftUI

/// Settings › About pane modeled on Snapzy's card-based About tab:
/// centered hero with icon, version and manual update button, followed by
/// Attribution & Open Source and Updates & Support cards.
struct AboutSettingsView: View {
    @AppStorage(UpdateChannel.storageKey) private var channel = UpdateChannel.stable
    @State private var showOpenSourceSheet = false

    private var updater: AppUpdater { AppUpdater.shared }

    private var appVersion: String {
        "Graph \(Bundle.main.versionLabel)"
    }

    private var copyright: String {
        Bundle.main.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String
            ?? "© 2026 Trong Duong"
    }

    var body: some View {
        ScrollView {
            VStack(spacing: Spacing.huge) {
                heroSection
                attributionCard
                updatesAndSupportCard
                footerSection
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Spacing.huge + Spacing.xl)
            .padding(.top, Spacing.xl)
            .padding(.bottom, Spacing.huge + Spacing.xs)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showOpenSourceSheet) {
            OpenSourceLicensesSheet()
        }
    }

    // MARK: - Hero

    private var heroSection: some View {
        VStack(spacing: Spacing.m) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(width: Sizing.aboutIconSize, height: Sizing.aboutIconSize)
                .shadow(color: Color.black.opacity(0.16), radius: 12, x: 0, y: 5)
                .shadow(color: Color.black.opacity(0.06), radius: 3, x: 0, y: 1)
                .accessibilityHidden(true)

            VStack(spacing: Spacing.xxs) {
                Text(verbatim: "Graph")
                    .appFont(.title, .bold, design: .rounded)
                    .foregroundStyle(.primary)

                Text("The native, fast Git client for macOS.")
                    .appFont(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .frame(maxWidth: 420)
            }

            versionStatusLabel
                .padding(.top, 2)

            Button {
                updater.checkForUpdates()
            } label: {
                Label("Check for Updates", systemImage: "arrow.down.to.line")
                    .appFont(.control, .medium)
            }
            .glassButtonStyle(prominent: updater.canCheckForUpdates)
            .controlSize(.regular)
            .disabled(!updater.canCheckForUpdates)
            .pointingHandCursor(updater.canCheckForUpdates)
            .padding(.top, 2)
        }
    }

    private var versionStatusLabel: some View {
        HStack(spacing: 6) {
            Text(appVersion)
                .appFont(.caption)
                .foregroundStyle(.secondary)

            if let detail = updateStatusDetail {
                Text("•")
                    .appFont(.micro)
                    .foregroundStyle(.secondary.opacity(0.5))

                Text(detail)
                    .appFont(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// Static formatted status string so offscreen mounting never runs a SwiftUI relative-date timer.
    private var updateStatusDetail: String? {
        guard updater.isAvailable else { return "Updates unavailable in this build" }
        guard let lastCheck = updater.lastUpdateCheckDate else { return nil }
        return "Checked \(lastCheck.formatted(date: .abbreviated, time: .shortened))"
    }

    // MARK: - Card 1: Attribution & Open Source

    private var attributionCard: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center) {
                Text("Made by")
                    .appFont(.body)
                    .foregroundStyle(.primary)

                Spacer(minLength: Spacing.xl)

                AboutExternalLink(
                    title: "Trong Duong",
                    url: "https://github.com/duongductrong",
                    tint: .primary
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            cardDivider

            HStack(alignment: .center, spacing: Spacing.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Open Source")
                        .appFont(.body)
                        .foregroundStyle(.primary)

                    Text("Graph is open source under BSD 3-Clause. Built with \(ThirdPartyComponent.all.count) open-source libraries including Tree-sitter and Sparkle.")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: Spacing.m)

                Button("View Licenses…") {
                    showOpenSourceSheet = true
                }
                .glassButtonStyle()
                .controlSize(.small)
                .pointingHandCursor()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .aboutCardContainer()
    }

    // MARK: - Card 2: Updates & Support

    private var updatesAndSupportCard: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: Spacing.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Check automatically")
                        .appFont(.body)
                        .foregroundStyle(.primary)
                    Text("Looks for a new version once a day.")
                        .appFont(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: Spacing.m)

                Toggle("", isOn: Binding(
                    get: { updater.automaticallyChecksForUpdates },
                    set: { updater.setAutomaticallyChecksForUpdates($0) }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .disabled(!updater.isAvailable)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            cardDivider

            HStack(alignment: .center) {
                Text("Update channel")
                    .appFont(.body)
                    .foregroundStyle(.primary)

                Spacer(minLength: Spacing.m)

                Picker("", selection: $channel) {
                    ForEach(UpdateChannel.allCases) { item in
                        Text(item.title).tag(item)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .fixedSize()
                .disabled(!updater.isAvailable)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)

            if channel == .beta {
                HStack(alignment: .top, spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .appFont(.caption)
                        .foregroundStyle(Palette.warning)
                    Text("Beta offers early versions as well as stable ones. Switching back never installs an older version.")
                        .appFont(.caption)
                        .foregroundStyle(Palette.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.bottom, 10)
            }

            cardDivider

            HStack(alignment: .top) {
                Text("Links")
                    .appFont(.body)
                    .foregroundStyle(.primary)

                Spacer(minLength: 20)

                VStack(alignment: .trailing, spacing: 6) {
                    AboutExternalLink(title: "Website", url: "https://atcharm.com/graph")
                    AboutExternalLink(title: "Changelog", url: "https://atcharm.com/graph/changelog")
                    AboutExternalLink(title: "GitHub", url: "https://github.com/duongductrong/Graph")
                    AboutExternalLink(title: "Report a Bug", url: "https://github.com/duongductrong/Graph/issues")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .aboutCardContainer()
    }

    // MARK: - Footer

    private var footerSection: some View {
        HStack(spacing: Spacing.s) {
            Text(copyright)
                .appFont(.caption)
                .foregroundStyle(.tertiary)

            Text("·")
                .appFont(.caption)
                .foregroundStyle(.quaternary)

            Link("Terms", destination: URL(string: "https://atcharm.com/terms")!)
                .appFont(.caption)
                .foregroundStyle(.secondary)
                .pointingHandCursor()

            Text("·")
                .appFont(.caption)
                .foregroundStyle(.quaternary)

            Link("Privacy", destination: URL(string: "https://atcharm.com/graph/docs/privacy")!)
                .appFont(.caption)
                .foregroundStyle(.secondary)
                .pointingHandCursor()
        }
        .padding(.top, 2)
    }

    // MARK: - Helpers

    private var cardDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.08))
            .frame(height: 0.5)
            .padding(.horizontal, 12)
    }
}

// MARK: - External Link

private struct AboutExternalLink: View {
    let title: String
    let url: String
    var tint: Color = Palette.accent

    @State private var isHovered = false

    var body: some View {
        Link(destination: URL(string: url)!) {
            HStack(spacing: 4) {
                Text(title)
                    .appFont(.body, .medium)
                    .underline(isHovered)
                    .foregroundStyle(tint)

                Image(systemName: "arrow.up.right")
                    .appFont(.micro, .semibold)
                    .foregroundStyle(tint.opacity(0.75))
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointingHandCursor()
    }
}

private extension View {
    func aboutCardContainer(maxWidth: CGFloat = 480) -> some View {
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
        return self
            .background(shape.fill(Color.primary.opacity(0.04)))
            .overlay(shape.strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5))
            .clipShape(shape)
            .frame(maxWidth: maxWidth)
    }
}

// MARK: - Open Source Licenses Sheet

private extension ThirdPartyComponent.Purpose {
    var title: String {
        switch self {
        case .git: "Local Git Reads"
        case .syntaxHighlighting: "Syntax Highlighting"
        case .diagrams: "Markdown Diagrams"
        case .updates: "Updates"
        }
    }
}

private extension ThirdPartyComponent {
    var facts: String {
        [version.map { "Version \($0)" }, license].compactMap { $0 }.joined(separator: " · ")
    }
}

/// Single-sheet open-source acknowledgments viewer with inline drill-down to full license text.
private struct OpenSourceLicensesSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selected: ThirdPartyComponent?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            if let component = selected {
                licenseDetail(component)
            } else {
                componentList
            }
        }
        .padding(Spacing.huge + Spacing.xs)
        .frame(width: Sizing.licenseSheetSize.width, height: Sizing.licenseSheetSize.height)
        .onExitCommand {
            if selected != nil {
                selected = nil
            } else {
                dismiss()
            }
        }
    }

    private var componentList: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text("Open Source Licenses")
                    .appFont(.title, .semibold)
                Text("Thank you to everyone who writes, maintains, and shares these projects. Each component belongs to its authors and is used under its own license.")
                    .appFont(.control)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Form {
                ForEach(ThirdPartyComponent.Purpose.allCases, id: \.self) { purpose in
                    Section(purpose.title) {
                        ForEach(ThirdPartyComponent.all.filter { $0.purpose == purpose }) { component in
                            HStack(spacing: Spacing.m) {
                                SettingLabel(component.name, detail: "\(component.summary)\n\(component.facts)")
                                Spacer(minLength: Spacing.m)
                                Button("View License") { selected = component }
                                    .glassButtonStyle()
                                    .controlSize(.small)
                                    .pointingHandCursor()
                                    .accessibilityLabel("View license of \(component.name)")
                            }
                        }
                    }
                }

                Section("Not Included") {
                    Text("Graph also runs tools already installed on your Mac, such as git, SSH, the GitHub tool gh, and the AI tool you choose. They are not part of Graph and come with their own licenses.")
                        .appFont(.control)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .padding(.horizontal, -Spacing.xl)

            HStack {
                Spacer(minLength: 0)
                Button("Done") { dismiss() }
                    .glassButtonStyle(prominent: true)
                    .keyboardShortcut(.defaultAction)
                    .pointingHandCursor()
            }
        }
    }

    private func licenseDetail(_ component: ThirdPartyComponent) -> some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            HStack(spacing: Spacing.m) {
                Button {
                    selected = nil
                } label: {
                    Label("Back", systemImage: "chevron.left")
                        .appFont(.control, .medium)
                }
                .glassButtonStyle()
                .controlSize(.small)
                .pointingHandCursor()

                VStack(alignment: .leading, spacing: 2) {
                    Text(component.name)
                        .appFont(.subtitle, .semibold)
                    Text(component.facts)
                        .appFont(.detail)
                        .foregroundStyle(.secondary)
                }

                Spacer(minLength: 0)
            }

            ScrollView {
                Text(component.licenseText)
                    .appFont(.label, design: .monospaced)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Spacing.m)
            }
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))

            HStack {
                Link("Project Website", destination: component.url)
                    .glassButtonStyle()
                    .pointingHandCursor()
                Spacer(minLength: Spacing.m)
                Button("Done") { dismiss() }
                    .glassButtonStyle(prominent: true)
                    .keyboardShortcut(.defaultAction)
                    .pointingHandCursor()
            }
        }
    }
}
