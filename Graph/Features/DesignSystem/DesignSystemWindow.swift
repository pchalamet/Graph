//
//  DesignSystemWindow.swift
//  Graph
//
//  A living catalogue of the tokens and shared components. Debug builds only:
//  open it from Window › Design System (⌥⌘D) or launch with
//  `GRAPH_OPEN_DESIGN_SYSTEM=1`. Change a token in DesignSystem/ and check it here.
//

import SwiftUI

#if DEBUG

enum DesignSystemWindow {
    static let id = "design-system"
    static let launchVariable = "GRAPH_OPEN_DESIGN_SYSTEM"
}

struct DesignSystemView: View {
    var onClose: (() -> Void)? = nil
    @Environment(\.appearance) private var appearance
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    typography
                    changeColours
                    lanes
                    status
                    shape
                    spacing
                    surfaces
                    components.id("components")
                    sheets.id("sheets")
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .task {
                if let target = ProcessInfo.processInfo.environment[DesignSystemWindow.launchVariable],
                   ["components", "sheets", "toasts"].contains(target) {
                    proxy.scrollTo(target, anchor: .top)
                }
            }
        }
        .frame(minWidth: 720, minHeight: 560)
        .background(Palette.surface)
        .escapeToClose { (onClose ?? { dismiss() })() }
    }

    // MARK: Tokens

    private var typography: some View {
        CatalogSection("Typography", note: "AppFont · SF Pro, SF Mono for code. Weight and design are arguments, not extra styles.") {
            ForEach(AppFont.allCases, id: \.self) { style in
                HStack(alignment: .firstTextBaseline) {
                    if style == .glyph {
                        Image(systemName: "point.3.connected.trianglepath.dotted").appFont(.glyph)
                    } else {
                        Text(sample(style)).appFont(style, style == .hero ? .bold : .regular)
                    }
                    Spacer(minLength: Spacing.huge)
                    Text("\(style.name) · \(appearance.scaledSize(for: style).formatted()) pt")
                        .appFont(.label, design: .monospaced).foregroundStyle(.tertiary)
                }
            }
            Divider()
            HStack(spacing: Spacing.huge) {
                Text("CodeFont.line  let sha = \"2282cca\"").font(appearance.swiftUICodeFont())
                Text("CodeFont.gutter 128").font(appearance.swiftUIGutterFont()).foregroundStyle(.tertiary)
            }
        }
    }

    private func sample(_ style: AppFont) -> String {
        switch style {
        case .hero: "Graph"
        case .nano, .mini, .micro: "MAIN  ORIGIN  +12 −3"
        default: "feat: Add View History action"
        }
    }

    private var changeColours: some View {
        CatalogSection("Change colours", note: "What a colour means in Git. Tints are adaptive: restrained in dark so warm hues never turn muddy.") {
            HStack(spacing: Spacing.xl) {
                swatch("Addition", Palette.addition, Palette.additionBG)
                swatch("Deletion", Palette.deletion, Palette.deletionBG)
                swatch("Modification", Palette.modification, Palette.modificationBG)
                swatch("Conflict", Palette.conflict, Palette.conflictBG)
                swatch("Conflict strong", Palette.conflict, Palette.conflictBGStrong)
                swatch("Merge A (Ours)", Palette.mergeOurs, Palette.mergeOursBG)
                swatch("Merge B (Theirs)", Palette.mergeTheirs, Palette.mergeTheirsBG)
                swatch("Rebase Fixup", Palette.rebaseFixup, nil)
                swatch("Tag", Palette.conflict, Palette.tagTint)
                swatch("Glass Rim", Palette.glassRim, nil)
                swatch("Accent", Palette.accent, nil)
            }
        }
    }

    private func swatch(_ name: String, _ color: Color, _ tint: Color?) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(color).frame(height: 36)
            if let tint {
                RoundedRectangle(cornerRadius: Radius.control, style: .continuous).fill(tint).frame(height: 20)
                    .overlay(RoundedRectangle(cornerRadius: Radius.control, style: .continuous).strokeBorder(.quaternary))
            }
            Text(name).appFont(.label).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    private var lanes: some View {
        CatalogSection("Lanes", note: "Palette.lane(i) wraps around, so any lane index has a colour.") {
            HStack(spacing: Spacing.m) {
                ForEach(Array(Palette.lanes.enumerated()), id: \.offset) { index, color in
                    VStack(spacing: Spacing.s) {
                        Circle().fill(color).frame(width: 22, height: 22)
                        Text("\(index)").appFont(.label, design: .monospaced).foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private var status: some View {
        CatalogSection("Status", note: "System hues, used only to say how something went. Never name .red or .green in a view.") {
            HStack(spacing: Spacing.xl) {
                ForEach([("Info", Palette.info), ("Positive", Palette.positive), ("Warning", Palette.warning), ("Critical", Palette.critical)], id: \.0) { name, color in
                    HStack(spacing: Spacing.m) {
                        Circle().fill(color).frame(width: 10, height: 10)
                        Text(name).appFont(.control)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private var shape: some View {
        CatalogSection("Corner radius", note: "Roughly concentric: sheet → panel → card → row → control → chip → badge.") {
            HStack(alignment: .bottom, spacing: Spacing.xxl) {
                radius("Sheet", Radius.sheet, 72)
                radius("Panel", Radius.panel, 64)
                radius("Card", Radius.card, 56)
                radius("Row", Radius.row, 48)
                radius("Control", Radius.control, 40)
                radius("Chip", Radius.chip, 32)
                radius("Badge", Radius.badge, 20)
            }
        }
    }

    private func radius(_ name: String, _ value: CGFloat, _ size: CGFloat) -> some View {
        VStack(spacing: Spacing.s) {
            RoundedRectangle(cornerRadius: value, style: .continuous).fill(.quaternary).frame(width: size, height: size)
            Text("\(name) \(Int(value))").appFont(.label).foregroundStyle(.secondary)
        }
    }

    private var spacing: some View {
        CatalogSection("Spacing", note: "The paddings the app already used: a 2 pt grid, since a dense tool needs 6 and 10.") {
            HStack(alignment: .bottom, spacing: Spacing.huge) {
                ForEach([("xxs", Spacing.xxs), ("xs", Spacing.xs), ("s", Spacing.s), ("m", Spacing.m), ("l", Spacing.l), ("xl", Spacing.xl), ("xxl", Spacing.xxl), ("huge", Spacing.huge)], id: \.0) { name, value in
                    VStack(spacing: Spacing.s) {
                        RoundedRectangle(cornerRadius: 2, style: .continuous).fill(Palette.accent.opacity(0.7)).frame(width: value, height: value)
                        Text("\(name) \(Int(value))").appFont(.label).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    // MARK: Surfaces

    private var surfaces: some View {
        CatalogSection("Glass", note: "Liquid Glass on macOS 26, material fallback on 14–15. One entry point per shape.") {
            GlassGroup(spacing: Spacing.xl) {
                HStack(spacing: Spacing.xxl) {
                    Text("glassCard").appFont(.control).padding(Spacing.xxl).glassCard(cornerRadius: Radius.panel)
                    Text("tinted").appFont(.control).padding(Spacing.xxl)
                        .glassCard(cornerRadius: Radius.panel, tint: Palette.conflict)
                    Text("glassCapsule").appFont(.control).padding(.horizontal, Spacing.xxl).padding(.vertical, Spacing.m).glassCapsule()
                    Button("Secondary") {}.glassButtonStyle()
                    Button("Prominent") {}.glassButtonStyle(prominent: true)
                    ForEach(["plus", "minus"], id: \.self) { symbol in
                        Button {} label: {
                            Image(systemName: symbol)
                                .appFont(.body, .bold)
                                .frame(width: Sizing.rowButton, height: Sizing.rowButton)
                                .contentShape(RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                                .glassSquare()
                        }
                        .buttonStyle(.plain)
                    }
                    Menu {
                        Button("Action 1") {}
                        Button("Action 2") {}
                    } label: {
                        GlassMenuLabel { Text("Menu").appFont(.control) }
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }
            }
            .padding(Spacing.xl)
        }
    }

    // MARK: Components

    private static let samplePrompts = [
        AskpassPrompt(text: "Username for 'https://example.com/team/repo.git': "),
        AskpassPrompt(text: "The authenticity of host 'example.com (192.0.2.1)' can't be established.\nED25519 key fingerprint is SHA256:0000000000000000000000000000000000000000000.\nAre you sure you want to continue connecting (yes/no/[fingerprint])? "),
        AskpassPrompt(text: "Enter passphrase for key '~/.ssh/id_ed25519': "),
    ]

    private var sheets: some View {
        CatalogSection("Sheets and notices", note: "SheetKit. Regular controls in forms and footers, small ones inside notices and toast cards.") {
            SheetScaffold(title: "Sheet title", subtitle: "git@host:owner/repository.git", confirmTitle: "Save",
                          canConfirm: true, onCancel: {}, onConfirm: {}) {
                SheetField("Field", hint: "A hint says what the field affects.") {
                    TextField("Placeholder", text: .constant("")).textFieldStyle(.roundedBorder).appFont(.control)
                }
                SheetField("Folder") {
                    SheetFolderField(url: FileManager.default.homeDirectoryForCurrentUser) {}
                }
                SheetNotice(kind: .info, message: "Token saved by your git credential helper.")
                SheetNotice(kind: .warning, message: "This URL contains a token.") {
                    Button("Move Token") {}.glassButtonStyle()
                }
                SheetNotice(kind: .error, message: "SSH key rejected.", command: "ssh -T git@host") {
                    Button("Copy Command") {}.glassButtonStyle()
                    Button("Check Again") {}.glassButtonStyle()
                }
            } accessory: {
                TestConnectionButton {}
            }
            ForEach(Self.samplePrompts, id: \.text) { prompt in
                AskpassSheet(prompt: prompt, label: "repository · Fetching…", onAnswer: { _ in }, onCancel: {})
                    .glassCard(cornerRadius: Radius.sheet)
            }
            ToastView(toast: Toast(kind: .success, message: "Deleted feat/security-phase-0",
                                   actions: [.undoAction(UUID())]))
                .id("toasts")
            ToastView(toast: Toast(kind: .error, message: "SSH key rejected. Choose a key that has access to this repository.",
                                   actions: [.chooseSSHKey, .retry, .copyDetails]))
        }
    }

    private var components: some View {
        CatalogSection("Components", note: "Views shared by two or more features live in Components/.") {
            VStack(alignment: .leading, spacing: Spacing.xxl) {
                row("AvatarView") {
                    AvatarView(name: "Trong Duong", size: 28)
                    AvatarView(name: "Ada Lovelace", size: 28)
                    AvatarView(name: "Linus", size: 20)
                }
                row("GitHubAccountRow, CopyButton") {
                    GitHubAccountRow(account: GitHubAccount(host: "github.com", login: "ada", isActive: true)) { EmptyView() }
                        .frame(width: Sizing.sheetWidth / 2)
                    CopyButton(title: "Copy Command", text: "gh auth login")
                }
                row("FileStatusBadge") {
                    ForEach([FileStatusCode.modified, .added, .deleted, .renamed, .untracked, .unmerged], id: \.rawValue) {
                        FileStatusBadge(status: $0)
                    }
                }
                row("SideMarker") {
                    SideMarker(label: "A")
                    SideMarker(label: "B", color: Palette.accent)
                    SideMarker(label: "A", active: false)
                }
                row("RefBadgeView") {
                    RefBadgeView(badge: RefBadge(id: "1", label: "main", kind: .local, isCurrent: true, remotes: ["origin"]), color: Palette.lane(0))
                    RefBadgeView(badge: RefBadge(id: "2", label: "feature/x", kind: .local), color: Palette.lane(3))
                    RefBadgeView(badge: RefBadge(id: "3", label: "origin/main", kind: .remote), color: Palette.lane(0))
                    RefBadgeView(badge: RefBadge(id: "4", label: "v1.0", kind: .tag), color: Palette.lane(2))
                }
                row("ToastView") {
                    ToastView(toast: Toast(kind: .info, message: "Fetching…"))
                    ToastView(toast: Toast(kind: .success, message: "Pushed"))
                    ToastView(toast: Toast(kind: .error, message: "Push rejected"))
                }
            }
        }
    }

    private func row<Content: View>(_ name: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: Spacing.xxl) {
            Text(name).appFont(.label, design: .monospaced).foregroundStyle(.tertiary).frame(width: 120, alignment: .leading)
            content()
            Spacer(minLength: 0)
        }
    }
}

/// A titled block in the catalogue.
private struct CatalogSection<Content: View>: View {
    let title: String
    let note: String
    @ViewBuilder var content: Content

    init(_ title: String, note: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.note = note
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text(title).appFont(.title, .semibold)
            Text(note).appFont(.control).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: Spacing.l) { content }
                .padding(Spacing.xxl)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: Radius.panel, style: .continuous))
        }
    }
}

/// Opens the catalogue once per launch when `GRAPH_OPEN_DESIGN_SYSTEM` is set.
/// Attached to the first windows that can appear (Welcome, or a restored
/// repository window), so it works whichever comes up first.
private struct OpenDesignSystemOnLaunch: ViewModifier {
    @Environment(\.openWindow) private var openWindow
    @MainActor private static var handled = false

    func body(content: Content) -> some View {
        content.onAppear {
            guard !Self.handled,
                  ProcessInfo.processInfo.environment[DesignSystemWindow.launchVariable] != nil else { return }
            Self.handled = true
            openWindow(id: DesignSystemWindow.id)
        }
    }
}

extension View {
    func openDesignSystemOnLaunch() -> some View { modifier(OpenDesignSystemOnLaunch()) }
}

struct DesignSystemCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(after: .windowArrangement) {
            Button("Design System") { openWindow(id: DesignSystemWindow.id) }
                .keyboardShortcut("d", modifiers: [.command, .option])
        }
    }
}

#else

extension View {
    func openDesignSystemOnLaunch() -> some View { self }
}

#endif
