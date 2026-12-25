import SwiftUI

/// Display model for a branch/tag label attached to a commit.
struct RefBadge: Identifiable, Hashable, Sendable {
    enum Kind { case local, remote, tag, head }
    let id: String
    let label: String
    let kind: Kind
    var isCurrent = false
    /// Remotes that point at the same commit as this local branch (shown as a small secondary tag, e.g. "origin").
    var remotes: [String] = []

    /// Builds badges for the refs of one commit: current branch first, then locals, remotes, tags.
    static func make(from refs: [GitRef], isHead: Bool) -> [RefBadge] {
        guard !refs.isEmpty || isHead else { return [] }
        let localNames = Set(refs.lazy.filter { $0.kind == .localBranch }.map(\.name))
        var paired: [String: [String]] = [:]
        var remotes: [GitRef] = []
        for ref in refs where ref.kind == .remoteBranch {
            if !localNames.isEmpty, let remote = ref.remoteName {
                let short = String(ref.name.dropFirst(remote.count + 1))
                if localNames.contains(short) {
                    paired[short, default: []].append(remote)
                    continue
                }
            }
            remotes.append(ref)
        }
        var locals: [RefBadge] = []
        for ref in refs where ref.kind == .localBranch {
            let remoteNames = paired.removeValue(forKey: ref.name) ?? []
            locals.append(RefBadge(id: ref.id, label: ref.name, kind: .local, isCurrent: ref.isCurrent, remotes: remoteNames))
        }
        locals.sort { $0.isCurrent && !$1.isCurrent }
        var result = locals
        if isHead && !locals.contains(where: \.isCurrent) {
            result.insert(RefBadge(id: "HEAD", label: "HEAD", kind: .head, isCurrent: true), at: 0)
        }
        result += remotes.map { RefBadge(id: $0.id, label: $0.name, kind: .remote) }
        result += refs.filter { $0.kind == .tag }.map { RefBadge(id: $0.id, label: $0.name, kind: .tag) }
        return result
    }
}

/// Colored capsule badge with an icon. Local branches are filled with the lane color,
/// remotes use a softer lane color with lighter text, tags are neutral.
struct RefBadgeView: View {
    let badge: RefBadge
    let color: Color

    var body: some View {
        HStack(spacing: 4) {
            capsule
            ForEach(badge.remotes, id: \.self) { remote in
                Text(remote)
                    .appFont(.micro, .medium)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5).padding(.vertical, 1.5)
                    .background(Color.secondary.opacity(0.14), in: Capsule())
                    .help("Also on remote “\(remote)”")
            }
        }
        .fixedSize()
    }

    private var capsule: some View {
        HStack(spacing: 4) {
            Image(systemName: icon).appFont(.mini, .bold)
            Text(badge.label)
                .appFont(.caption, badge.isCurrent ? .bold : .semibold)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: Sizing.refBadgeMaxWidth, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 7).padding(.vertical, 2.5)
        .foregroundStyle(foreground)
        .background(background, in: Capsule())
        .overlay(Capsule().strokeBorder(stroke, lineWidth: 0.75))
    }

    private var icon: String {
        switch badge.kind {
        case .local: badge.isCurrent ? "checkmark" : "arrow.triangle.branch"
        case .remote: "cloud.fill"
        case .tag: "tag.fill"
        case .head: "location.fill"
        }
    }
    private var foreground: Color {
        switch badge.kind {
        case .local, .head: .white
        case .remote: .white.opacity(0.92)
        case .tag: .primary.opacity(0.85)
        }
    }
    private var background: Color {
        switch badge.kind {
        case .local: color
        case .head: color
        case .remote: color.opacity(0.62)
        case .tag: Palette.tagTint
        }
    }
    private var stroke: Color {
        switch badge.kind {
        case .local, .head: .white.opacity(0.18)
        case .remote: color.opacity(0.9)
        case .tag: Palette.tagBorder
        }
    }
}
