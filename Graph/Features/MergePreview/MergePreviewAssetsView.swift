import SwiftUI

struct MergePreviewAssetsView: View {
    let file: MergePreviewFile

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            side(file.ours)
            Divider()
            side(file.result)
            Divider()
            side(file.theirs)
        }
    }

    private func side(_ side: SnapshotFileSide) -> some View {
        VStack(alignment: .leading, spacing: Spacing.xl) {
            Text(side.label).appFont(.control, .semibold)
            Image(systemName: side.mode == "160000" ? "shippingbox" : "doc")
                .appFont(.glyph).foregroundStyle(.tertiary)
            Text(description(side)).appFont(.body)
            if let oid = side.object {
                Text(oid.value).appFont(.caption, design: .monospaced).foregroundStyle(.secondary).textSelection(.enabled)
            }
            Text("Mode \(side.mode)").appFont(.caption, design: .monospaced).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(Spacing.huge)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func description(_ side: SnapshotFileSide) -> String {
        if !side.payload.exists { return "Not present in this snapshot" }
        if side.mode == "160000" { return "Submodule revision" }
        if side.mode == "040000" { return "Directory" }
        if side.payload.isTooLargeForPreview { return "File exceeds the preview limit · \(side.payload.formattedSize)" }
        return "Binary or non-UTF-8 file · \(side.payload.formattedSize)"
    }
}
