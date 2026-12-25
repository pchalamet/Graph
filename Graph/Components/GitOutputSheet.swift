import SwiftUI

struct GitOutputSheet: View {
    let title: String
    let text: String
    @Environment(\.dismiss) private var dismiss
    @State private var document: InspectionDocument?
    @State private var wrap = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).appFont(.heading, .semibold)
                Spacer()
                Toggle("Wrap", isOn: $wrap).toggleStyle(.checkbox).controlSize(.small)
            }.padding(Spacing.xl)
            Divider()
            if let document {
                SnapshotCodeView(document: document, wrap: wrap)
                if let notice = document.notice {
                    Text(notice).appFont(.caption).foregroundStyle(.secondary).padding(Spacing.m)
                }
            } else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            Divider()
            HStack {
                Button("Copy Complete Output") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                Spacer()
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .glassButtonStyle()
            .padding(Spacing.xl)
        }
        .frame(width: Sizing.inspectionSize.width - Sizing.inspectionSidebar, height: Sizing.inspectionMin.height)
        .background(Palette.surface)
        .task(id: text) {
            let value = text
            let worker = Task.detached(priority: .userInitiated) { InspectionDocument.patch(value, title: title) }
            let result = await withTaskCancellationHandler { await worker.value } onCancel: { worker.cancel() }
            guard !Task.isCancelled else { return }
            document = result
        }
    }
}
