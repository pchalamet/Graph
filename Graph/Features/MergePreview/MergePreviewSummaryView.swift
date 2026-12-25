import SwiftUI

struct MergePreviewSummaryView: View {
    let snapshot: MergePreviewSnapshot

    var body: some View {
        HStack(spacing: Spacing.xl) {
            branchBlock(
                label: "CURRENT",
                name: snapshot.identity.targetBranch ?? "Detached HEAD",
                sha: snapshot.identity.target.short,
                color: Palette.mergeOurs
            )
            MergeTopologyView(topology: snapshot.topology)
            branchBlock(
                label: "INCOMING",
                name: shortRef(snapshot.identity.sourceRef),
                sha: snapshot.identity.source.short,
                color: Palette.mergeTheirs
            )
            Spacer(minLength: Spacing.xl)
            VStack(alignment: .trailing, spacing: Spacing.xs) {
                let isConflict = snapshot.result.hasConflicts
                let statusColor = isConflict ? Palette.conflict : Palette.positive
                Label(isConflict ? "Conflicts detected" : "Clean merge",
                      systemImage: isConflict ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(statusColor)
                    .appFont(.control, .semibold)
                    .padding(.horizontal, Spacing.m)
                    .padding(.vertical, Spacing.xs)
                    .background(statusColor.opacity(0.12), in: Capsule())
                    .overlay(Capsule().strokeBorder(statusColor.opacity(0.24), lineWidth: 0.5))
                HStack(spacing: Spacing.xs) {
                    Text(snapshot.topology.title)
                    Text("·").foregroundStyle(.quaternary)
                    Text("\(snapshot.files.count) \(snapshot.files.count == 1 ? "changed file" : "changed files")")
                }
                .appFont(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, Spacing.huge)
        .padding(.vertical, Spacing.l)
        .background(Color.primary.opacity(0.02))
        .accessibilityElement(children: .combine)
    }

    private func branchBlock(label: String, name: String, sha: String, color: Color) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xxs) {
            HStack(spacing: Spacing.xs) {
                Circle().fill(color).frame(width: 6, height: 6)
                Text(label).appFont(.micro, .semibold).foregroundStyle(.secondary)
            }
            Text(name)
                .appFont(.body, .semibold)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(sha)
                .appFont(.micro, design: .monospaced)
                .foregroundStyle(.secondary)
                .padding(.horizontal, Spacing.xs)
                .padding(.vertical, 1)
                .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: Radius.badge, style: .continuous))
        }
        .frame(minWidth: 0)
    }

    private func shortRef(_ ref: String) -> String {
        for prefix in ["refs/heads/", "refs/remotes/", "refs/tags/"] where ref.hasPrefix(prefix) {
            return String(ref.dropFirst(prefix.count))
        }
        return ref
    }
}
